// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
//  ResponsesWire.swift. The `/v1/responses` mapping and its named refusals.
//
//  Why this file only translates: a compatibility face must reuse the main face's one
//  assembly, one steer seam and one persistence hop (`Handlers/AGENTS.md` § Endpoint
//  Promises), and the canonical servers back the same split at two sizes — sglang
//  subclasses its chat server (`class OpenAIServingResponses(OpenAIServingChat)`), vllm keeps
//  its own serving class but turns the request into the chat shape it already renders. So the
//  mapping below is the only new machinery: items in, `ChatCompletionRequest` out; the chat
//  result and its token stream come back as typed items and event literals.
//
//  Why every refusal names an exit: a request for a capability we lack is answered with the
//  exits that exist today (the doctrine this repo applies to `found 0`, to `reasoning_effort`
//  via codex's `code_mode_warning.rs`, and to sglang's disabled-store error, which refuses
//  `background` by name instead of ignoring it). Silence here would be invariant 2: a wire
//  field claiming more than the engine delivered.

import Foundation

enum ResponsesWire {

    /// One home for a refusal's wording, so every unsupported feature reads the same way: the
    /// field in `error.param` (where a client looks), then why, then what to send instead.
    /// `invalidParameter` is the case that publishes `param` (`LoRASampleDomain.swift`).
    private static func refuse(_ field: String, _ why: String, _ exit: String) -> AppError {
        AppError.invalidParameter(param: field, message: "\(why). \(exit)")
    }

    /// The text the caller actually sent, for the input guard. One reader of "what text did
    /// the client send", so the guard and the prompt cannot disagree about it.
    static func inputText(_ messages: [Message]) -> String {
        messages.compactMap { message in
            guard let content = message.content else { return nil }
            switch content {
            case .text(let text): return text
            case .parts(let parts):
                return parts.compactMap(\.text).joined()
            }
        }.joined(separator: "\n")
    }

    /// A knob outside its domain is refused where the wire value first becomes an internal
    /// count, in the caller's own field names: `max_output_tokens`, not `max_tokens`. One home
    /// for the ranges (`SamplingDomain`), same as the chat face's gate.
    /// Gate: `ResponsesWireTests`, and live probe 63 asserts the server still answers 200
    /// on the next request.
    static func numericDomainError(_ request: ResponsesRequest) -> AppError? {
        guard
            let violation = SamplingDomain.firstViolation(
                SamplingKnobs(
                    maxTokens: request.maxOutputTokens,
                    maxTokensField: "max_output_tokens",
                    temperature: request.temperature,
                    topP: request.topP
                )
            )
        else { return nil }
        return .invalidParameter(
            param: violation.param, message: violation.message, value: violation.value)
    }

    /// The first feature this build cannot serve, or nil when the request is inside the
    /// measured kernel: one turn per request (streaming and non-streaming), caller-executed
    /// function tools, typed output items.
    ///
    /// Checked in the order a client is most likely to hit them, because the first answer is
    /// the one that gets acted on.
    static func unsupportedFeatureError(_ request: ResponsesRequest) -> AppError? {
        if request.previousResponseId != nil {
            return refuse(
                "previous_response_id",
                "this build stores no response server-side, so an id has nothing to resolve to",
                "Replay the conversation in `input` (what Codex does by default: `store:false` plus the full item list), or keep server-side continuity on `/v1/chat/completions` with `session_id`."
            )
        }
        if request.conversation != nil {
            return refuse(
                "conversation",
                "the spec binds this response to a stored server-side conversation whose items prepend the request's input, and this build stores nothing between requests, so an id resolves to nothing",
                "Prepend the items yourself in `input` (the stateless form: `store:false` plus the full item list), or keep server-side continuity on `/v1/chat/completions` with `session_id`."
            )
        }
        if request.store == true {
            return refuse(
                "store",
                "nothing is retained after the turn, so there is nothing to store or retrieve",
                "Send `store:false` or omit the field; `GET /responses/{id}` is not served.")
        }
        if request.background == true {
            return refuse(
                "background",
                "every turn runs in the request; there is no queued job to poll or cancel",
                "Omit the field, and use `stream:true` to see progress.")
        }
        if request.prompt != nil {
            return refuse(
                "prompt",
                "a named prompt template would rewrite the conversation this server assembles, steers into, and keys its prompt cache on",
                "Send the text you want in `instructions` and `input`.")
        }
        // `include` is accepted and never honored: the response carries only `usage` and
        // `output`, so an ignored value claims nothing (spec openapi.yaml:4950 keeps the field
        // optional; vllm branches on it, never refuses — context.py:394). Refusing it was
        // measured 12-03 to block every codex turn: codex-cli 0.162.1 always sends
        // `reasoning.encrypted_content` (client.rs:1343).
        if let format = request.text?.format,
            !["text", "json_object", "json_schema"].contains(format.type)
        {
            return refuse(
                "text.format.type",
                "only the formats this server can constrain are honored",
                "Use `text`, `json_object`, or `json_schema`, or omit `text.format`.")
        }
        if let summary = request.reasoning?.generateSummary, !summary.isEmpty {
            return refuse(
                "reasoning.generate_summary",
                "a summary is a second generated artifact, and this build emits the reasoning text itself (`response.reasoning_text.delta`) rather than a condensed part",
                "Omit `reasoning.generate_summary` and read the reasoning text from the stream, or pass `reasoning.effort` alone."
            )
        }
        // `tools[].type` is never refused. Every shape codex-cli 0.162.1 sends (`function`,
        // `namespace`, `custom`, `web_search`) arrives on EVERY turn, and codex exits on any 400
        // instead of adapting (measured 12-03, three refusal rounds): a named refusal here would
        // block the whole face. Accepted shapes other than `function` are honest absences — the
        // engine's toolset stays the caller-declared `function` tools (mapped above), and the
        // response emits no call items for the rest, so nothing claims a provider execution.
        return request.input.firstItemRefusal().map { refuse($0.0, $0.1, $0.2) }
    }

    // MARK: - Request → chat face

    /// Validate message roles against the original Responses input indices. Other item
    /// kinds do not carry a caller role; a missing role on a message means `user`.
    static func validateMessageRoles(_ request: ResponsesRequest) throws {
        guard case .items(let items) = request.input else { return }
        for (index, item) in items.enumerated() where item.kind == "message" {
            _ = try Message.validatedRole(item.role ?? "user", param: "input[\(index)].role")
        }
    }

    /// The conversation the chat face should assemble, in the order the caller sent it.
    ///
    /// `instructions` enters as a `system` message and is hoisted by the chat face's own
    /// instruction seam (`splitInstructionMessages`) — this file must not build a second
    /// instruction channel, or cache-identity and delivery would disagree about who owns it.
    static func messages(from request: ResponsesRequest) -> [Message] {
        var messages: [Message] = []
        if let instructions = request.instructions, !instructions.isEmpty {
            messages.append(Message(role: "system", content: .text(instructions), name: nil))
        }
        switch request.input {
        case .text(let text):
            messages.append(Message(role: "user", content: .text(text), name: nil))
        case .items(let items):
            for item in items {
                if let mapped = message(for: item) { messages.append(mapped) }
            }
        }
        return normalizeToolAdjacency(messages)
    }

    /// Canonical Responses replay may interleave a call with `reasoning` and `message` items
    /// before its result arrives (measured 12-03: codex-cli 0.162.1 put the output three items
    /// after its `function_call`). The chat contract this engine renders needs every result
    /// directly behind the run that opened it (`ToolHistory`), so each result message moves to
    /// the end of its call's run. Every item's content stays; only the result's position moves.
    private static func normalizeToolAdjacency(_ messages: [Message]) -> [Message] {
        var placed: [Message] = []
        for message in messages {
            guard message.role == "tool", let callId = message.toolCallID,
                let opened = placed.lastIndex(where: { message in
                    message.role == "assistant"
                        && (message.toolCalls ?? []).contains { $0.id == callId }
                })
            else {
                placed.append(message)
                continue
            }
            var insertAt = opened + 1
            while insertAt < placed.count, placed[insertAt].role == "tool" {
                insertAt += 1
            }
            placed.insert(message, at: insertAt)
        }
        return placed
    }

    /// One input item, or nil when the item carries nothing this engine can act on.
    ///
    /// A `reasoning` item without `encrypted_content` is that case: what it holds is a trace
    /// for display (`summary` text), and re-feeding our own previous thinking into the prompt
    /// would change the answer for no reason the caller asked for. An `encrypted_content`
    /// trace is NOT dropped — it is refused, because there the caller is handing back state it
    /// expects to matter.
    private static func message(for item: ResponsesInputItem) -> Message? {
        switch item.kind {
        case "message":
            let role = Message.normalizedRole(item.role ?? "user")
            guard let content = item.content else {
                return Message(role: role, content: .text(""), name: nil)
            }
            return Message(role: role, content: contentPolymorphic(content), name: item.name)

        case "function_call":
            // A replayed assistant call. `call_id` is the correlation the result comes back
            // on; without it `ToolHistory.pairingViolation` could not tell whose result is
            // whose, and a wrong pairing is a wrong prompt.
            return Message(
                role: "assistant",
                content: nil,
                toolCalls: [
                    ToolCall(
                        id: item.callId ?? "",
                        function: ToolCallFunction(
                            name: item.name ?? "",
                            arguments: item.arguments ?? "{}"))
                ])

        case "function_call_output":
            return Message(
                role: "tool",
                content: .text(outputText(item.output)),
                toolCallID: item.callId ?? "")

        case "reasoning":
            return nil

        default:
            // Refused earlier by `unsupportedFeatureError`; unreachable for a checked request.
            return nil
        }
    }

    /// The caller's `ChatCompletionRequest`, built once here so the Responses face and the
    /// chat face cannot disagree about what was asked.
    static func chatRequest(from request: ResponsesRequest) -> ChatCompletionRequest {
        ChatCompletionRequest(
            model: request.model,
            messages: messages(from: request),
            // The chat DTO's `temperature` is not optional, so a mapping must land a number.
            // This one is a placeholder for DTO readers only: the handler builds
            // `SamplingConfiguration` from the Responses request directly, so an absent
            // `temperature` still falls through to this checkpoint's runtime defaults
            // (`ResponsesHandler` Phase 4) rather than to 0.7.
            temperature: Float(request.temperature ?? 0.7),
            topP: request.topP.map(Float.init),
            topK: nil,
            maxTokens: request.maxOutputTokens,
            responseFormat: responseFormat(from: request.text),
            stream: request.stream ?? false,
            stop: nil,
            frequencyPenalty: 0,
            repetitionPenalty: nil,
            repetitionPenaltyWindow: nil,
            presencePenalty: 0,
            // `metadata.session_id` is this server's conversation key, the same one the
            // Anthropic face reads from its `metadata`: it is what `/v1/steer` drains into and
            // what `persistConversation` resolves, so a Responses turn that names a session
            // joins the same session rows as the other two faces. Absent means a stateless
            // turn, which is what the contract's default is anyway.
            sessionID: request.metadata?["session_id"],
            system: request.instructions,
            // Only `function` tools reach the engine's toolset; `namespace` and `custom` are
            // accepted at the gate but never offered here (offering them would let the model
            // emit a call this face cannot deliver back in the shape codex parses).
            tools: request.tools?.filter { $0.kind == "function" }.map(toolDef),
            toolChoice: toolChoice(from: request),
            parallelToolCalls: true,
            reasoning: reasoningPreference(from: request.reasoning),
        )
    }

    /// `reasoning.effort` decides the engine's reasoning channel the way Anthropic's
    /// `thinking.type` decides it on the other face: `none` is a request to think less and
    /// must not open the channel, absent is no preference and leaves the model default.
    private static func reasoningPreference(from reasoning: ResponsesReasoningParam?) -> Bool? {
        guard let effort = reasoning?.effort else { return nil }
        return effort != "none"
    }

    /// The `tool_choice` shapes the contract allows, in this server's own vocabulary — the same
    /// mapping the Anthropic face makes, so `shouldConstrainOutput` and `toolChoiceDemandsCall`
    /// mean one thing on all three wires.
    private static func toolChoice(from request: ResponsesRequest) -> String? {
        guard let choice = request.toolChoice else { return nil }
        if let mode = choice.mode { return mode }
        if choice.type == "function", let name = choice.name { return "function:\(name)" }
        return nil
    }

    /// `text.format` becomes the `response_format` the grammar builder already speaks; mapped
    /// only when a schema is actually there, since a `json_schema` with no schema has nothing
    /// to constrain with.
    private static func responseFormat(from text: ResponsesTextParam?) -> ResponseFormat? {
        guard let format = text?.format else { return nil }
        switch format.type {
        case "json_object":
            return ResponseFormat(type: "json_object", jsonSchema: nil)
        case "json_schema":
            guard let schema = format.schema?.plainJSONObject() else { return nil }
            return ResponseFormat(
                type: "json_schema",
                jsonSchema: JSONSchemaRequest(
                    name: format.name ?? "response",
                    schema: schema,
                    strict: format.strict))
        default:
            return nil
        }
    }

    private static func toolDef(_ tool: ResponsesTool) -> ToolDef {
        ToolDef(
            function: FunctionDef(
                name: tool.name ?? "",
                description: tool.description,
                parameters: tool.parameters?.plainJSONObject()))
    }

    // MARK: - Items out

    /// The output items for a finished turn, in the order a client reads them: thinking first
    /// (it happened first), then the answer, then any calls. A turn with nothing to say still
    /// ships a `message` item: an empty `output` cannot be told apart from a turn that never
    /// produced one.
    static func outputItems(
        text: String,
        reasoning: String?,
        toolCalls: [(id: String, name: String, arguments: String)]
    ) -> [ResponsesOutputItem] {
        var items: [ResponsesOutputItem] = []
        if let reasoning, !reasoning.isEmpty {
            items.append(.reasoning(id: "rs_\(UUID().uuidString)", text: reasoning))
        }
        if !text.isEmpty || toolCalls.isEmpty {
            items.append(.message(id: "msg_\(UUID().uuidString)", text: text))
        }
        for call in toolCalls {
            items.append(
                .functionCall(
                    id: "fc_\(UUID().uuidString)", callId: call.id, name: call.name,
                    arguments: call.arguments))
        }
        return items
    }

    // MARK: - Content helpers

    private static func contentPolymorphic(_ content: ResponsesInputContent) -> ContentPolymorphic {
        switch content {
        case .text(let text):
            return .text(text)
        case .parts(let contentParts):
            var texts: [String] = []
            var media: [ContentPart] = []
            for part in contentParts {
                switch part.type {
                case "input_text", "output_text", "text":
                    texts.append(part.text ?? "")
                case "input_image", "image_url":
                    guard let url = part.imageUrl else { continue }
                    media.append(
                        ContentPart(
                            type: "image_url", text: nil,
                            imageUrl: ContentPart.ImageURL(url: url)))
                default:
                    continue
                }
            }
            guard !media.isEmpty else { return .text(texts.joined()) }
            var mixed: [ContentPart] = []
            if !texts.isEmpty {
                mixed.append(ContentPart(type: "text", text: texts.joined(), imageUrl: nil))
            }
            mixed.append(contentsOf: media)
            return .parts(mixed)
        }
    }

    /// `function_call_output` is any JSON value. A string ships as itself; everything else
    /// ships as its own JSON text, which is what a tool result becomes on the chat face.
    private static func outputText(_ value: ResponsesJSONValue?) -> String {
        guard let value else { return "" }
        if case .string(let text) = value { return text }
        guard
            let data = try? JSONEncoder().encode(value),
            let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }
}

extension ResponsesInput {
    /// The first input item this build cannot map, as (field, why, exit).
    fileprivate func firstItemRefusal() -> (String, String, String)? {
        guard case .items(let items) = self else { return nil }
        for item in items {
            switch item.kind {
            case "message", "function_call", "function_call_output", "reasoning":
                if item.encryptedContent != nil {
                    return (
                        "input[].encrypted_content",
                        "it is an opaque reasoning trace, and no path in this engine consumes one",
                        "Drop the field and send the visible `summary` text, or omit the reasoning item: the turn runs on `instructions` and the caller's own messages."
                    )
                }
                if item.kind == "function_call" || item.kind == "function_call_output",
                    item.callId == nil
                {
                    return (
                        "input[].call_id",
                        "a tool call and its result are correlated only by this id, and a wrong pairing changes what the model is asked",
                        "Send the `call_id` you were given on the `function_call` item, on the matching `function_call_output`."
                    )
                }
            case "item_reference":
                return (
                    "input[].type",
                    "`item_reference` resolves against stored items, and nothing is stored here",
                    "Inline the referenced item."
                )
            case "compaction":
                return (
                    "input[].type",
                    "`compaction` hands back compacted state, and this build compacts server-side on its own session lanes",
                    "Send the full item list."
                )
            default:
                if item.kind.hasSuffix("_call") || item.kind.hasSuffix("_call_output") {
                    return (
                        "input[].type",
                        "`\(item.kind)` is the record of a provider-executed call, and this build executes only caller-declared `function` tools",
                        "Run the tool yourself and report it as a `function_call` item with its `function_call_output`."
                    )
                }
            }
        }
        return nil
    }
}

extension ResponsesJSONValue {
    /// A plain Foundation JSON graph, for the sites that hold `[String: AnyCodable]`.
    /// `AnyCodable.wrap` is the required path: handing it a raw `[String: Any]` casts to nil
    /// on encode and the schema silently disappears (`OpenAIModels.swift`, `AnyCodable.wrap`).
    private func plainValue() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return value
        case .string(let value): return value
        case .array(let values): return values.map { AnyCodable.wrap($0.plainValue()) }
        case .object(let entries):
            return entries.mapValues { AnyCodable.wrap($0.plainValue()) }
        }
    }

    fileprivate func plainJSONObject() -> [String: AnyCodable]? {
        guard case .object(let entries) = self else { return nil }
        return entries.mapValues { AnyCodable.wrap($0.plainValue()) }
    }
}
