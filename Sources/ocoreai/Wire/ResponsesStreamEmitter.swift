// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
//  ResponsesStreamEmitter.swift. The `response.*` event sequence for one streamed turn.
//
//  ### Why this is a separate value type
//  The stream's contract is a *sequence*: which item is open, at which `output_index`, with
//  which `content_index`, and what closes it. That is exact-value behaviour with no dependency on
//  an engine, a socket or a model, so it is decided here as a pure feed/drain and can be tested
//  at k=1 without weights — the same reason `AnthropicStreamEmitter` is a struct.
//
//  ### The two protocol facts that shape it
//  **Items are numbered, not deltas.** Every item needs its own `output_item.added` /
//  `.done` pair at its own `output_index`, and a `message` item additionally needs its
//  `content_part.added` / `.done` pair at its `content_index`; two items without their own pair
//  cannot be told apart by a client accumulating them. **Every event carries a
//  `sequence_number`**, assigned here in emission order, so a client can detect a hole.
//
//  ### Protocol check (done 12-01 — this was the file's open question)
//  The two reasoning literals are the vendor's own: `response.reasoning_text.delta` at
//  `~/references/openai-openapi/openapi.yaml:74666` and `.done` at `:74716`, and each `required`
//  list names `content_index` — so the reasoning events carry it (the summary-shaped events the
//  old warning feared are a different family, `reasoning_summary_text.*`, which this face does
//  not emit). SSE framing is decided in `ResponsesHandler`, not here: this type owns the
//  sequence, the handler owns the bytes.
//
//  ### What this face deliberately does not do
//  It never holds answer text back. The Anthropic face buffers prose that begins with `[`/`{`
//  because *its* calls-only grammar makes the model write a JSON blob, and shipping that live
//  would show the client a payload and then, or instead, the structured block. This face gets
//  calls from the engine as `.toolCall` events, so prose is prose and is released as it arrives;
//  a call recognized at stream end is emitted as a `function_call` item in addition to the text
//  the client already saw, because retracting streamed text is worse than reporting the same
//  call in the shape the client can act on.

import Foundation

struct ResponsesStreamEmitter {
    private var sequence = 0
    private var outputIndex = 0
    /// The open item's kind, or nil between items. One item is open at a time: the contract
    /// allows an item to be added while another is still open, but our turn produces them in
    /// the order the engine emits them, so a second open item would mean a lost `.done`.
    private var openKind: String? = nil
    private var openItemId: String? = nil
    /// Which kind of item is open (`"reasoning"`, `"message"`, `"function_call"`), nil between
    /// items. The handler reads this to decide open-vs-feed for each engine event.
    var streamingKind: String? { openKind }

    /// The stream's first two events: `response.created` then `response.in_progress`, both
    /// carrying the turn's `response` object with no output yet. The vendor example sends them
    /// at sequence numbers 0 and 1 (`openapi.yaml:22621,22624`), and a client that watches for
    /// the terminal event keys its accumulator's start on these.
    mutating func openResponse(_ response: ResponseObject) -> [ResponsesStreamEvent] {
        [
            event(.created, response: response),
            event(.inProgress, response: response),
        ]
    }

    /// Text of the open `message` item, so `output_text.done` carries the whole string and a
    /// mid-stream failure can be told a truncation from a completion. Reasoning accumulates the
    /// same way: a `.done` with an empty payload would be a claim about a segment nobody read.
    private var openText = ""
    private var openReasoningText = ""
    /// Argument text streamed for the open `function_call`, for `function_call_arguments.done`.
    private var openArguments = ""
    /// `call_id`/`name` of the open `function_call`: the finished item must carry them or the
    /// client cannot report its result against the call, and the terminal `output` would list a
    /// call nobody can answer.
    private var openCallId: String? = nil
    private var openName: String? = nil
    /// Every item this turn emitted, assembled as it closed. The terminal event must carry the
    /// same list the client accumulated, or the turn has two answers.
    private(set) var items: [ResponsesOutputItem] = []

    mutating func nextSequence() -> Int {
        defer { sequence += 1 }
        return sequence
    }

    private mutating func event(
        _ type: ResponsesStreamEventType,
        outputIndex: Int? = nil,
        item: ResponsesOutputItem? = nil,
        itemId: String? = nil,
        contentIndex: Int? = nil,
        part: ResponsesContentPart? = nil,
        delta: String? = nil,
        text: String? = nil,
        arguments: String? = nil,
        response: ResponseObject? = nil,
        error: ResponsesError? = nil
    ) -> ResponsesStreamEvent {
        ResponsesStreamEvent(
            type: type,
            sequenceNumber: nextSequence(),
            response: response,
            outputIndex: outputIndex,
            item: item,
            itemId: itemId,
            contentIndex: contentIndex,
            part: part,
            delta: delta,
            text: text,
            arguments: arguments,
            summary: nil,
            error: error)
    }

    // MARK: - Items

    /// Opens a `reasoning` item. Emitted the first time reasoning arrives, never per chunk.
    mutating func openReasoning(id: String) -> [ResponsesStreamEvent] {
        openItem(
            kind: "reasoning",
            item: ResponsesOutputItem(
                type: "reasoning", id: id, status: "in_progress", role: nil, content: nil,
                callId: nil, name: nil, arguments: nil, summary: [], encryptedContent: nil))
    }

    mutating func openMessage(id: String) -> [ResponsesStreamEvent] {
        var events = openItem(
            kind: "message",
            item: ResponsesOutputItem(
                type: "message", id: id, status: "in_progress", role: "assistant",
                content: [], callId: nil, name: nil, arguments: nil, summary: nil,
                encryptedContent: nil))
        let part = ResponsesContentPart(
            type: "output_text", text: "", refusal: nil, imageUrl: nil, fileUrl: nil, fileId: nil,
            detail: nil)
        events.append(
            event(
                .contentPartAdded, outputIndex: outputIndex - 1, itemId: id, contentIndex: 0,
                part: part))
        return events
    }

    mutating func openFunctionCall(id: String, callId: String, name: String)
        -> [ResponsesStreamEvent]
    {
        openArguments = ""
        let events = openItem(
            kind: "function_call",
            item: ResponsesOutputItem(
                type: "function_call", id: id, status: "in_progress", role: nil, content: nil,
                callId: callId, name: name, arguments: "", summary: nil, encryptedContent: nil))
        // After `openItem`, not before: closing a previous item resets these fields, and the
        // `added` payload above is already built with them.
        openCallId = callId
        openName = name
        return events
    }

    private mutating func openItem(
        kind: String, item: ResponsesOutputItem
    ) -> [ResponsesStreamEvent] {
        var events: [ResponsesStreamEvent] = []
        if openKind != nil { events.append(contentsOf: close()) }
        openKind = kind
        openItemId = item.id
        openText = ""
        openReasoningText = ""
        defer { outputIndex += 1 }
        return events + [
            event(.outputItemAdded, outputIndex: outputIndex, item: item, itemId: item.id)
        ]
    }

    // MARK: - Deltas

    mutating func feedReasoning(_ delta: String) -> [ResponsesStreamEvent] {
        guard openKind == "reasoning", !delta.isEmpty else { return [] }
        openReasoningText += delta
        return [
            event(
                .reasoningTextDelta, outputIndex: outputIndex - 1, itemId: openItemId,
                contentIndex: 0, delta: delta)
        ]
    }

    mutating func feedText(_ delta: String) -> [ResponsesStreamEvent] {
        guard openKind == "message", !delta.isEmpty else { return [] }
        openText += delta
        return [
            event(
                .outputTextDelta, outputIndex: outputIndex - 1, itemId: openItemId,
                contentIndex: 0, delta: delta)
        ]
    }

    mutating func feedArguments(_ delta: String) -> [ResponsesStreamEvent] {
        guard openKind == "function_call", !delta.isEmpty else { return [] }
        openArguments += delta
        return [
            event(
                .functionCallArgumentsDelta, outputIndex: outputIndex - 1, itemId: openItemId,
                delta: delta)
        ]
    }

    /// Closes the open item: the `.done` for its payload, then `output_item.done` carrying the
    /// finished item, which is what a client merges into its list.
    mutating func close() -> [ResponsesStreamEvent] {
        guard let kind = openKind, let id = openItemId else { return [] }
        let index = outputIndex - 1
        var events: [ResponsesStreamEvent] = []
        let finished: ResponsesOutputItem
        switch kind {
        case "reasoning":
            events.append(
                event(
                    .reasoningTextDone, outputIndex: index, itemId: id, contentIndex: 0,
                    text: openReasoningText))
            finished = ResponsesOutputItem.reasoning(id: id, text: openReasoningText)
        case "message":
            events.append(
                event(
                    .outputTextDone, outputIndex: index, itemId: id, contentIndex: 0,
                    text: openText))
            events.append(
                event(
                    .contentPartDone, outputIndex: index, itemId: id, contentIndex: 0,
                    part: ResponsesContentPart(
                        type: "output_text", text: openText, refusal: nil, imageUrl: nil,
                        fileUrl: nil, fileId: nil, detail: nil)))
            finished = ResponsesOutputItem.message(id: id, text: openText)
        default:
            events.append(
                event(
                    .functionCallArgumentsDone, outputIndex: index, itemId: id,
                    arguments: openArguments))
            finished = ResponsesOutputItem.functionCall(
                id: id, callId: openCallId ?? "", name: openName ?? "",
                arguments: openArguments)
        }
        items.append(finished)
        events.append(event(.outputItemDone, outputIndex: index, item: finished, itemId: id))
        openKind = nil
        openItemId = nil
        openText = ""
        openReasoningText = ""
        openArguments = ""
        openCallId = nil
        openName = nil
        return events
    }

    // MARK: - Terminal

    /// The turn's last event. `response` is the object the client ends with: its `output` is
    /// exactly the list this emitter streamed, and its `status` is the engine's verdict — an
    /// `incomplete`/`failed` terminal event over a `completed`-looking item list is the point.
    mutating func finish(
        _ type: ResponsesStreamEventType, response: ResponseObject, error: ResponsesError? = nil
    ) -> [ResponsesStreamEvent] {
        var events = close()
        events.append(event(type, response: response, error: error))
        return events
    }
}
