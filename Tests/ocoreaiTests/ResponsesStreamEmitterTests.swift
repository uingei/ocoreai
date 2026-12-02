// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ResponsesStreamEmitterTests.swift. The `response.*` sequence, asserted as values.
///
/// The stream's contract is an ordered sequence, and every failure mode of a sequence is
/// observable without a model: an item opened without its own `.done` pair, a hole in
/// `sequence_number`, a `reasoning` delta missing the spec-required `content_index`, a
/// finished `function_call` that lost its `call_id`. Each test names one of those, because
/// the defect that shipped a stream is always one edge case of accumulation, never the
/// common case.

import Foundation
import Testing

@testable import ocoreai

private func types(_ events: [ResponsesStreamEvent]) -> [ResponsesStreamEventType] {
    events.map(\.type)
}

/// `sequence_number` is how a client detects a hole, so contiguity from 0 is asserted whole,
/// not sampled.
private func assertContiguous(_ events: [ResponsesStreamEvent], from start: Int = 0) {
    #expect(events.map(\.sequenceNumber) == Array(start ..< start + events.count))
}

private let response = ResponseObject(
    id: "resp_t", object: "response", createdAt: 1, status: .completed, error: nil,
    incompleteDetails: nil, instructions: nil, model: "m", output: [], outputText: "",
    previousResponseId: nil, store: false, tools: [],
    usage: ResponsesUsage(inputTokens: 2, outputTokens: 3, totalTokens: 5))

@Suite("Responses stream emitter: the exact event sequence")
struct ResponsesStreamEmitterTests {

    @Test("the stream opens with created then in_progress, carrying the empty response")
    func openPair() {
        var emitter = ResponsesStreamEmitter()
        let events = emitter.openResponse(response)
        #expect(types(events) == [.created, .inProgress])
        assertContiguous(events)
        #expect(events[0].response?.output.isEmpty == true)
        #expect(events[1].response?.status == .completed)
    }

    /// The whole protocol in one feed: three items, each with its own added/done pair at its
    /// own `output_index`, the `message` item's content part pair at its `content_index`, and
    /// the terminal event over exactly the accumulated items.
    @Test("reasoning → message → function_call, event by event")
    func fullTurn() throws {
        var emitter = ResponsesStreamEmitter()
        var events = emitter.openResponse(response)

        events += emitter.openReasoning(id: "rs_1")
        events += emitter.feedReasoning("a")
        events += emitter.feedReasoning("b")
        events += emitter.openMessage(id: "msg_1")
        events += emitter.feedText("hi")
        events += emitter.openFunctionCall(id: "fc_1", callId: "call_9", name: "read_file")
        events += emitter.feedArguments(#"{"path":"x"}"#)
        // The terminal object is built after close (the handler does the same): its `output`
        // must carry the item that was still open when the turn ended. finish's own close is
        // then a no-op.
        events += emitter.close()
        let completed = ResponseObject(
            id: response.id, object: "response", createdAt: 1, status: .completed, error: nil,
            incompleteDetails: nil, instructions: nil, model: "m", output: emitter.items,
            outputText: "hi", previousResponseId: nil, store: false, tools: [], usage: nil)
        events += emitter.finish(.completed, response: completed)

        #expect(
            types(events) == [
                .created, .inProgress,
                .outputItemAdded, .reasoningTextDelta, .reasoningTextDelta,
                .reasoningTextDone, .outputItemDone,
                .outputItemAdded, .contentPartAdded, .outputTextDelta,
                .outputTextDone, .contentPartDone, .outputItemDone,
                .outputItemAdded, .functionCallArgumentsDelta,
                .functionCallArgumentsDone, .outputItemDone,
                .completed,
            ])
        assertContiguous(events)

        // Item numbering: one index per item, in order.
        let added = events.filter { $0.type == .outputItemAdded }
        #expect(added.map(\.outputIndex) == [0, 1, 2])
        #expect(added.map(\.item?.type) == ["reasoning", "message", "function_call"])
        // A second item added while the first is open means a lost `.done` — the emitter's
        // one-open-item invariant says each `.added` follows a close, so `.done` sits between.
        let done = events.filter { $0.type == .outputItemDone }
        #expect(done.map(\.outputIndex) == [0, 1, 2])

        // Spec-required `content_index` on both reasoning events (openapi.yaml:74688, :74735).
        let rDelta = try #require(events.first { $0.type == .reasoningTextDelta })
        #expect(rDelta.contentIndex == 0)
        #expect(rDelta.itemId == "rs_1")
        #expect(rDelta.delta == "a")
        let rDone = try #require(events.first { $0.type == .reasoningTextDone })
        #expect(rDone.contentIndex == 0)
        // The `.done` payload is the whole string, so a client can tell truncation from a
        // completion: an empty `done` under a streamed pair would be a claim nobody read.
        #expect(rDone.text == "ab")

        let tDelta = try #require(events.first { $0.type == .outputTextDelta })
        #expect(tDelta.outputIndex == 1)
        #expect(tDelta.contentIndex == 0)
        #expect(tDelta.itemId == "msg_1")
        #expect(tDelta.delta == "hi")

        // The finished call item keeps `call_id`/`name` — without them the client cannot
        // report its result against the call.
        let callDone = done[2]
        #expect(callDone.item?.type == "function_call")
        #expect(callDone.item?.callId == "call_9")
        #expect(callDone.item?.name == "read_file")
        #expect(callDone.item?.arguments == #"{"path":"x"}"#)

        // The terminal event's `output` is exactly the list the client accumulated.
        let last = try #require(events.last)
        #expect(last.type == .completed)
        #expect(last.response?.output.count == 3)

        #expect(emitter.items.map(\.type) == ["reasoning", "message", "function_call"])
        #expect(emitter.items[1].content?.first?.text == "hi")
    }

    @Test("a delta with no open item of its kind is dropped, not smuggled into another item")
    func deltasGuardTheirItem() {
        var emitter = ResponsesStreamEmitter()
        #expect(emitter.feedText("orphan").isEmpty)
        #expect(emitter.feedReasoning("orphan").isEmpty)
        #expect(emitter.feedArguments("orphan").isEmpty)
        _ = emitter.openMessage(id: "msg_1")
        // A reasoning delta while a message is open must not land on the message item.
        #expect(emitter.feedReasoning("misplaced").isEmpty)
    }

    @Test("two calls in one turn each get their own pair and id")
    func parallelCalls() throws {
        var emitter = ResponsesStreamEmitter()
        _ = emitter.openResponse(response)
        var events = emitter.openFunctionCall(id: "fc_1", callId: "call_a", name: "f")
        events += emitter.feedArguments("{}")
        events += emitter.openFunctionCall(id: "fc_2", callId: "call_b", name: "g")
        events += emitter.feedArguments(#"{"n":1}"#)
        events += emitter.finish(.completed, response: response)

        let done = events.filter { $0.type == .outputItemDone }
        #expect(done.count == 2)
        #expect(done[0].item?.callId == "call_a")
        #expect(done[1].item?.callId == "call_b")
        #expect(done[1].item?.arguments == #"{"n":1}"#)
        #expect(done[1].outputIndex == 1)
    }

    @Test("a failed turn closes its open item and the terminal event carries the error")
    func failedTerminal() throws {
        var emitter = ResponsesStreamEmitter()
        _ = emitter.openResponse(response)
        _ = emitter.openMessage(id: "msg_1")
        _ = emitter.feedText("partial")
        let error = ResponsesError(code: "server_error", message: "engine error: boom")
        let failed = ResponseObject(
            id: response.id, object: "response", createdAt: 1, status: .failed, error: error,
            incompleteDetails: nil, instructions: nil, model: "m", output: emitter.items,
            outputText: "partial", previousResponseId: nil, store: false, tools: [],
            usage: nil)
        let events = emitter.finish(.failed, response: failed, error: error)
        #expect(types(events) == [.outputTextDone, .contentPartDone, .outputItemDone, .failed])
        #expect(events.last?.error?.message == "engine error: boom")
        // The streamed text is reported as the (complete-looking) item under a `failed`
        // status — the status is the verdict, the items are what was delivered.
        #expect(emitter.items.first?.content?.first?.text == "partial")
    }

    @Test("a turn that emitted nothing ends with one terminal event and no items")
    func emptyTurn() throws {
        var emitter = ResponsesStreamEmitter()
        let events = emitter.finish(.completed, response: response)
        #expect(types(events) == [.completed])
        #expect(emitter.items.isEmpty)
    }

    @Test("wire keys are snake_case and absent fields are absent, not null")
    func encodingShape() throws {
        var emitter = ResponsesStreamEmitter()
        let events = emitter.openResponse(response)
        let first = try #require(events.first)
        let body = try #require(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(first)) as? [String: Any])
        #expect(body["type"] as? String == "response.created")
        #expect(body["sequence_number"] as? Int == 0)
        #expect(body["response"] != nil)
        // A client that branches on `item: null` would read an item event where there is none.
        #expect(body["item"] as? AnyHashable == nil)
        #expect(body["delta"] as? AnyHashable == nil)
        #expect(body["output_index"] as? AnyHashable == nil)
    }
}
