// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ResponsesWireTests.swift. The `/v1/responses` boundary, asserted as values.
///
/// Three ways this face could lie, one section each:
///
/// 1. **Optionality.** A Responses client sends `{"model","input"}` and nothing else. One
///    non-Optional field turns that legal body into a 400 — the defect
///    `WireDTOOptionalityTests` was written for, on a face that file cannot see.
/// 2. **The replay loop.** `function_call` and `function_call_output` are the caller's executed
///    tools coming back. If they do not land as `toolCalls` and a `role:"tool"` row carrying the
///    same `call_id`, the model is asked a question with its own tool call deleted, and the
///    answer still arrives 200.
/// 3. **Named refusals.** Every feature this build does not serve is refused with the caller's
///    own field name in `error.param`. A silently ignored `store:true` is invariant 2: a wire
///    field claiming server state that does not exist.

import Foundation
import Testing

@testable import ocoreai

private func request(_ json: String) throws -> ResponsesRequest {
    try JSONDecoder().decode(ResponsesRequest.self, from: Data(json.utf8))
}

/// `error.param` — the field a client is told to fix. Asserted as a value, because "mentions
/// the field somewhere in prose" is not the contract.
private func errorParam(_ error: any Error) -> String? {
    if case AppError.invalidParameter(let param, _, _) = error { return param }
    return nil
}

private func refusalParam(_ request: ResponsesRequest) -> String? {
    guard let error = ResponsesWire.unsupportedFeatureError(request) else { return nil }
    return errorParam(error)
}

private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
    try #require(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(value)) as? [String: Any])
}

/// The text a mapped message carries, in the reader's terms. `ContentPolymorphic` is not
/// `Equatable` (it is a wire union), so text is compared through the same reader the input
/// guard uses rather than by an ad-hoc pattern here.
private func text(_ message: Message) -> String {
    ResponsesWire.inputText([message])
}

// MARK: - Optionality: the two-key body

@Suite("Responses request: only `model` and `input` are required")
struct ResponsesRequestDecodingTests {

    @Test("the minimum legal body decodes with every other field absent")
    func minimumBody() throws {
        let r = try request(#"{"model":"LFM3","input":"hi"}"#)
        #expect(r.model == "LFM3")
        #expect(r.instructions == nil)
        #expect(r.previousResponseId == nil)
        #expect(r.store == nil)
        #expect(r.background == nil)
        #expect(r.stream == nil)
        #expect(r.include == nil)
        #expect(r.tools == nil)
        #expect(r.toolChoice == nil)
        #expect(r.maxOutputTokens == nil)
        #expect(r.temperature == nil)
        #expect(r.topP == nil)
        #expect(r.reasoning == nil)
        #expect(r.text == nil)
        #expect(r.metadata == nil)
        #expect(r.user == nil)
        #expect(r.prompt == nil)
        // A bare string is one user turn, not an error.
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 1)
        #expect(messages[0].role == "user")
        #expect(text(messages[0]) == "hi")
    }

    @Test("an item with no `type` is a message, the way the contract defaults it")
    func bareItemIsAMessage() throws {
        let r = try request(
            #"{"model":"LFM3","input":[{"role":"user","content":[{"type":"input_text","text":"a"},{"type":"input_text","text":"b"}]}]}"#
        )
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 1)
        #expect(messages[0].role == "user")
        // Adjacent text parts fold into one string: the template renders text either way, and
        // two turns for one item would be a different conversation.
        #expect(text(messages[0]) == "ab")
    }

    @Test("an `encrypted_content` trace decodes, so the refusal can name it")
    func encryptedContentDecodes() throws {
        let r = try request(
            #"{"model":"LFM3","input":[{"type":"reasoning","id":"rs_1","encrypted_content":"gAAAA"}]}"#
        )
        #expect(
            refusalParam(r) == "input[].encrypted_content",
            "the trace is refused by name, never dropped as if it were nothing")
    }
}

// MARK: - Mapping: the replay loop

@Suite("Responses request → chat face: exact mapping")
struct ResponsesMappingTests {

    @Test("`instructions` enters as the head system message and the `system` field")
    func instructionsLandOnce() throws {
        let r = try request(#"{"model":"LFM3","instructions":"BE terse","input":"hi"}"#)
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 2)
        #expect(messages[0].role == "system")
        #expect(text(messages[0]) == "BE terse")
        #expect(ResponsesWire.chatRequest(from: r).system == "BE terse")
    }

    @Test("a replayed `function_call` becomes an assistant `tool_calls` row, id intact")
    func functionCallRoundTrip() throws {
        let r = try request(
            #"{"model":"LFM3","input":[{"type":"function_call","call_id":"call_7","name":"read_file","arguments":"{\"path\":\"a.txt\"}"}]}"#
        )
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 1)
        #expect(messages[0].role == "assistant")
        let call = try #require(messages[0].toolCalls?.first)
        #expect(call.id == "call_7")
        #expect(call.function.name == "read_file")
        #expect(call.function.arguments == #"{"path":"a.txt"}"#)
    }

    @Test("`function_call_output` becomes a tool row keyed by the same `call_id`")
    func functionCallOutputRoundTrip() throws {
        let r = try request(
            #"{"model":"LFM3","input":[{"type":"function_call","call_id":"call_7","name":"read_file","arguments":"{}"},{"type":"function_call_output","call_id":"call_7","output":{"bytes":12}}]}"#
        )
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 2)
        #expect(messages[1].role == "tool")
        #expect(messages[1].toolCallID == "call_7")
        // A non-string output ships as its own JSON text: a tool result is a string on the chat
        // face, and dropping the payload would ask the model about bytes nobody read.
        #expect(text(messages[1]) == #"{"bytes":12}"#)
        // The pairing walker must accept what this mapping produced.
        #expect(ToolHistory.pairingViolation(in: messages) == nil)
    }

    @Test(
        "codex's replay shape (call, reasoning, message, then the output) lands paired")
    func interleavedReplayLandsPaired() throws {
        // The exact measured replay of codex-cli 0.162.1 (12-03, body captured through a
        // logging proxy): the `function_call_output` arrives three items after its call,
        // cut in by reasoning and assistant messages. Refusing that shape killed every
        // codex conversation; the mapping moves the result back behind its call.
        let r = try request(
            #"{"model":"LFM3","input":[{"role":"user","content":"hi"},{"type":"function_call","call_id":"call_7","name":"get_goal","arguments":"{}"},{"type":"reasoning","id":"rs_1"},{"role":"assistant","content":[{"type":"output_text","text":"checking"}]},{"type":"function_call_output","call_id":"call_7","output":"goal: none"}]}"#
        )
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 4)
        #expect(messages[1].role == "assistant")
        #expect(messages[2].role == "tool")
        #expect(messages[2].toolCallID == "call_7")
        #expect(text(messages[2]) == "goal: none")
        // The assistant commentary keeps its content, moved after the result; nothing was dropped.
        #expect(messages[3].role == "assistant")
        #expect(text(messages[3]) == "checking")
        #expect(ToolHistory.pairingViolation(in: messages) == nil)
    }

    @Test("a bare `reasoning` item contributes nothing to the prompt")
    func reasoningItemIsDropped() throws {
        let r = try request(
            #"{"model":"LFM3","input":[{"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"thought"}]},{"role":"user","content":"hi"}]}"#
        )
        let messages = ResponsesWire.messages(from: r)
        #expect(messages.count == 1)
        #expect(messages[0].role == "user")
    }

    @Test("`tool_choice`: modes pass through, a named function becomes `function:<name>`")
    func toolChoiceVocabulary() throws {
        #expect(
            ResponsesWire.chatRequest(
                from: try request(#"{"model":"m","input":"x","tool_choice":"required"}"#)
            ).toolChoice == "required")
        #expect(
            ResponsesWire.chatRequest(
                from: try request(
                    #"{"model":"m","input":"x","tool_choice":{"type":"function","name":"run"}}"#)
            ).toolChoice == "function:run")
    }

    @Test("`reasoning.effort`: `none` closes the channel, absent states no preference")
    func reasoningEffort() throws {
        #expect(
            ResponsesWire.chatRequest(
                from: try request(#"{"model":"m","input":"x","reasoning":{"effort":"none"}}"#)
            ).reasoning == false)
        #expect(
            ResponsesWire.chatRequest(
                from: try request(#"{"model":"m","input":"x","reasoning":{"effort":"high"}}"#)
            ).reasoning == true)
        #expect(
            ResponsesWire.chatRequest(from: try request(#"{"model":"m","input":"x"}"#)).reasoning
                == nil)
    }

    @Test("`metadata.session_id` is the conversation key the other two faces use")
    func sessionIdFromMetadata() throws {
        let r = try request(#"{"model":"m","input":"x","metadata":{"session_id":"s-9"}}"#)
        #expect(ResponsesWire.chatRequest(from: r).sessionID == "s-9")
    }

    /// Asserted at the consumer, not by re-encoding the request DTO: `ChatCompletionRequest` is
    /// `Decodable`-only (a request shape), and the failure under test is `AnyCodable` encoding a
    /// raw `[String: Any]` as `nil`, which deletes a tool's schema between the declaration and
    /// the engine (`OpenAIModels.swift`, `AnyCodable.wrap`).
    @Test("a declared tool's `parameters` reach the spec JSON the engine is handed")
    func toolSchemaReachesTheEngine() throws {
        let r = try request(
            #"{"model":"m","input":"x","tools":[{"type":"function","name":"ask","description":"ask","parameters":{"type":"object","properties":{"q":{"type":"string"}},"required":["q"]}}]}"#
        )
        let mapped = ResponsesWire.chatRequest(from: r)
        #expect(mapped.tools?.first?.function.name == "ask")
        let specs = try #require(openAIToolSpecsJSON(from: mapped.tools))
        let entries = try #require(
            JSONSerialization.jsonObject(with: Data(specs.utf8)) as? [[String: Any]])
        #expect(entries[0]["type"] as? String == "function")
        let function = try #require(entries[0]["function"] as? [String: Any])
        #expect(function["name"] as? String == "ask")
        let parameters = try #require(function["parameters"] as? [String: Any])
        #expect(parameters["type"] as? String == "object")
        #expect((try #require(parameters["required"] as? [String])) == ["q"])
        let properties = try #require(parameters["properties"] as? [String: Any])
        #expect(
            (try #require(properties["q"] as? [String: Any]))["type"] as? String == "string")
    }

    @Test("`text.format.json_schema` reaches the grammar the engine is constrained by")
    func structuredOutputReachesTheGrammar() throws {
        let r = try request(
            #"{"model":"m","input":"x","text":{"format":{"type":"json_schema","name":"ans","strict":true,"schema":{"type":"object","required":["a"]}}}}"#
        )
        let mapped = ResponsesWire.chatRequest(from: r)
        #expect(mapped.responseFormat?.type == "json_schema")
        #expect(mapped.responseFormat?.jsonSchema?.name == "ans")
        #expect(mapped.responseFormat?.jsonSchema?.strict == true)
        // The grammar is the observable: a schema that decodes but never reaches the guided
        // generator is a structured-output promise the turn will not keep.
        let grammar = try #require(buildGrammarSchema(from: mapped))
        #expect(grammar.contains("\"type\":\"object\"") || grammar.contains("\"type\": \"object\""))
        #expect(grammar.contains("\"a\""))
    }

    @Test("the mapped request is a synchronous, single-choice turn by default")
    func defaultsOfTheMappedRequest() throws {
        let mapped = ResponsesWire.chatRequest(from: try request(#"{"model":"m","input":"x"}"#))
        #expect(mapped.stream == false)
        #expect(mapped.parallelToolCalls == true)
        #expect(mapped.sessionID == nil)
        #expect(mapped.responseFormat == nil)
        #expect(mapped.tools == nil)
    }
}

// MARK: - Refusals

@Suite("Responses refusals name the field in error.param")
struct ResponsesRefusalTests {

    /// A table, because the shape of the bug is one branch missing, not one branch wrong.
    @Test(
        "outside the kernel: refused, and the field named is the one the caller sent",
        arguments: [
            (#"{"model":"m","input":"x","store":true}"#, "store"),
            (#"{"model":"m","input":"x","background":true}"#, "background"),
            // The refusal must fire before any stream setup: `background` is checked in the
            // same pre-dispatch pass whether or not the caller also asked to stream, so the
            // answer stays a JSON 400 naming `background` — never an SSE body.
            (#"{"model":"m","input":"x","background":true,"stream":true}"#, "background"),
            (#"{"model":"m","input":"x","previous_response_id":"resp_1"}"#, "previous_response_id"),
            (#"{"model":"m","input":"x","prompt":{"id":"p"}}"#, "prompt"),
            (
                #"{"model":"m","input":"x","text":{"format":{"type":"plaintext"}}}"#,
                "text.format.type"
            ),
            (
                #"{"model":"m","input":"x","reasoning":{"generate_summary":"auto"}}"#,
                "reasoning.generate_summary"
            ),
            (#"{"model":"m","input":[{"type":"item_reference","id":"msg_1"}]}"#, "input[].type"),
            (#"{"model":"m","input":[{"type":"compaction","data":"z"}]}"#, "input[].type"),
            (#"{"model":"m","input":[{"type":"web_search_call","id":"ws_1"}]}"#, "input[].type"),
            (
                #"{"model":"m","input":[{"type":"function_call_output","output":"ok"}]}"#,
                "input[].call_id"
            ),
        ])
    func refusedByField(json: String, param: String) throws {
        #expect(refusalParam(try request(json)) == param)
    }

    @Test(
        "inside the kernel: no refusal at all",
        arguments: [
            #"{"model":"m","input":"x"}"#,
            #"{"model":"m","input":"x","store":false,"background":false,"stream":false}"#,
            // `stream:true` is served since 12-01 (the emitter landed); it must not appear in
            // the refusal table again, and probe 63's stream arms hold the live half.
            #"{"model":"m","input":"x","stream":true}"#,
            #"{"model":"m","input":"x","tools":[{"type":"function","name":"f"}]}"#,
            #"{"model":"m","input":"x","tools":[{"name":"f"}]}"#,
            // codex-cli 0.162.1 sends `namespace`, `custom` and `web_search` on every turn, and
            // exits on any 400 (measured 12-03); all shapes are accepted, only `function` tools
            // reach the engine's toolset, and nothing else is claimed.
            #"{"model":"m","input":"x","tools":[{"type":"custom","name":"exec"}]}"#,
            #"{"model":"m","input":"x","tools":[{"type":"namespace","name":"clock","tools":[{"type":"function","name":"curr_time"}]}]}"#,
            #"{"model":"m","input":"x","tools":[{"type":"web_search"}]}"#,
            #"{"model":"m","input":"x","include":[]}"#,
            // `include` is accepted and never honored: codex-cli 0.162.1 always sends
            // `reasoning.encrypted_content` (client.rs:1343), and refusing it blocked every
            // turn (measured 12-03). The response carries only `usage` + `output`, so ignoring
            // the value claims nothing.
            #"{"model":"m","input":"x","include":["reasoning.encrypted_content"]}"#,
            #"{"model":"m","input":"x","include":["file_search_call.results"]}"#,
            #"{"model":"m","input":"x","text":{"format":{"type":"json_object"}}}"#,
            #"{"model":"m","input":"x","reasoning":{"effort":"low","summary":"auto"}}"#,
            #"{"model":"m","input":[{"type":"reasoning","id":"rs_1"}]}"#,
        ])
    func servedSilently(json: String) throws {
        #expect(ResponsesWire.unsupportedFeatureError(try request(json)) == nil)
    }
}

// MARK: - Numeric domain

@Suite("Responses numeric domain: named in the caller's own vocabulary")
struct ResponsesNumericDomainTests {

    @Test(
        "the field blamed is `max_output_tokens`, never chat's `max_tokens`",
        arguments: [
            (#"{"model":"m","input":"x","max_output_tokens":0}"#, "max_output_tokens"),
            (#"{"model":"m","input":"x","max_output_tokens":-5}"#, "max_output_tokens"),
            (#"{"model":"m","input":"x","temperature":2.5}"#, "temperature"),
            (#"{"model":"m","input":"x","top_p":1.5}"#, "top_p"),
        ])
    func rejected(json: String, param: String) throws {
        #expect(
            errorParam(try #require(ResponsesWire.numericDomainError(try request(json)))) == param)
    }

    @Test(
        "the boundaries themselves pass",
        arguments: [
            #"{"model":"m","input":"x","max_output_tokens":1}"#,
            #"{"model":"m","input":"x","temperature":0}"#,
            #"{"model":"m","input":"x","temperature":2}"#,
            #"{"model":"m","input":"x","top_p":1}"#,
        ])
    func accepted(json: String) throws {
        #expect(ResponsesWire.numericDomainError(try request(json)) == nil)
    }
}

// MARK: - Items out and the event vocabulary

@Suite("Responses output: typed items and the field's event literals")
struct ResponsesOutputTests {

    @Test("items arrive in the order the turn produced them, with the contract's id prefixes")
    func itemOrderAndIds() throws {
        let items = ResponsesWire.outputItems(
            text: "answer",
            reasoning: "thought",
            toolCalls: [(id: "call_1", name: "f", arguments: "{}")])
        #expect(items.map(\.type) == ["reasoning", "message", "function_call"])
        #expect(items[0].id.hasPrefix("rs_"))
        #expect(items[1].id.hasPrefix("msg_"))
        #expect(items[2].id.hasPrefix("fc_"))
        #expect(items[2].callId == "call_1")
        #expect(items[1].content?.first?.type == "output_text")
        #expect(items[1].content?.first?.text == "answer")
    }

    @Test("a turn that only called keeps no empty message; a turn with nothing says so")
    func emptyTurns() throws {
        #expect(
            ResponsesWire.outputItems(
                text: "", reasoning: nil, toolCalls: [(id: "c", name: "f", arguments: "{}")]
            )
            .map(\.type) == ["function_call"])
        // With no calls either, an empty `output` would be indistinguishable from a turn that
        // never produced an item, so the message item ships empty.
        #expect(
            ResponsesWire.outputItems(text: "", reasoning: nil, toolCalls: []).map(\.type)
                == ["message"])
    }

    @Test(
        "the emitted event literals are the field's, byte for byte",
        arguments: ResponsesStreamEventType.allKnownCases)
    func eventLiterals(type: ResponsesStreamEventType) {
        #expect(type.rawValue.hasPrefix("response."))
        // The literals are the interoperability claim: they must not be names invented here.
        #expect(
            [
                "response.created", "response.in_progress", "response.output_item.added",
                "response.output_item.done", "response.content_part.added",
                "response.content_part.done", "response.output_text.delta",
                "response.output_text.done", "response.function_call_arguments.delta",
                "response.function_call_arguments.done", "response.reasoning_text.delta",
                "response.reasoning_text.done", "response.completed", "response.incomplete",
                "response.failed",
            ].contains(type.rawValue))
    }

    @Test("the vocabulary floors its own size, so a deleted case is a red")
    func vocabularyFloor() {
        #expect(ResponsesStreamEventType.allKnownCases.count >= 15)
    }

    @Test("the response object carries the field's required keys")
    func responseObjectKeys() throws {
        let body = try jsonObject(
            ResponseObject(
                id: "resp_1", object: "response", createdAt: 1, status: .completed, error: nil,
                incompleteDetails: nil, instructions: nil, model: "m",
                output: ResponsesWire.outputItems(
                    text: "hi", reasoning: nil, toolCalls: []),
                outputText: "hi", previousResponseId: nil, store: false, tools: [],
                usage: ResponsesUsage(inputTokens: 3, outputTokens: 4, totalTokens: 7)))
        #expect(body["object"] as? String == "response")
        #expect(body["status"] as? String == "completed")
        #expect(body["store"] as? Bool == false)
        #expect((try #require(body["usage"] as? [String: Any]))["total_tokens"] as? Int == 7)
        let output = try #require(body["output"] as? [[String: Any]])
        #expect(output[0]["type"] as? String == "message")
        // The standard's completed example carries `"error": null` and
        // `"incomplete_details": null` (local spec `Response.example`; sglang
        // `protocol.py:2415-2470` defaults both to None and serializes them). The old
        // assertion demanded absence and reasoned that a client "reads a failed turn"
        // from null — backwards: every vendor answer a client branches on today says
        // null on success, and the local spec lists both keys as *required*. Failure is
        // `status` plus a non-null `error` object, never key absence.
        #expect(
            body.keys.contains("error") && body["error"] is NSNull,
            "error must be present as null on a completed turn")
        #expect(
            body.keys.contains("incomplete_details") && body["incomplete_details"] is NSNull,
            "incomplete_details must be present as null on a completed turn")
        // The required-and-echoed settings block, one assertion home for the whole set —
        // measured 12-02 against `Response`'s tail `required` list; a strict SDK rejects
        // the body with any of these absent.
        for key in [
            "id", "object", "created_at", "model", "output", "status", "tools", "instructions",
            "previous_response_id", "parallel_tool_calls", "tool_choice", "metadata",
            "temperature", "top_p", "access_programs",
        ] {
            #expect(body.keys.contains(key), "required key '\(key)' absent from the body")
        }
        #expect(body["parallel_tool_calls"] as? Bool == true)
        #expect(body["tool_choice"] as? String == "auto")
        // The `output_text` block requires its two arrays even empty (spec
        // `OutputTextContent.required`; the reference example emits `[]`).
        let content = try #require(output[0]["content"] as? [[String: Any]])
        let annotations = try #require(content[0]["annotations"] as? [Any])
        let logprobs = try #require(content[0]["logprobs"] as? [Any])
        #expect(annotations.isEmpty, "annotations must be present as the empty array")
        #expect(logprobs.isEmpty, "logprobs must be present as the empty array")
    }
}
