// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
//  ResponsesModels.swift — the `/v1/responses` wire face (OpenAI Responses API).
//
//  ### Why this face exists
//  `/v1/responses` is measured, not asserted: 16 of the 21 client/server trees in
//  `~/references` speak it across ≥10 unrelated organizations, codex removed the chat
//  dialect outright (`model-provider-info/src/lib.rs`, `WireApi` parses only
//  "responses"), and `response.output_text.delta` is byte-identical in six independent
//  implementations. It is the door to the Codex class; chat remains dialled by others
//  (aider, OpenHands, gemini-cli), so this face adds a door and moves none.
//
//  ### Scope: the measured kernel, and nothing from one implementation
//  The kernel every surveyed server and client shares is a *stateless* turn: the client
//  replays the whole `input` (codex sends `store=false` with the full list), the answer
//  arrives as typed output items, streamed as the event vocabulary in
//  `ResponsesStreamEventType`, and tools are executed by the caller.
//  Server-held state (`store:true`, `background`, `previous_response_id`, the
//  `/responses/{id}` family) and hosted tools are **refused by name with the exits that
//  exist today**, the shape sglang ships for a disabled store
//  (`serving_responses.py:483-484`: refuse, never silently ignore).
//  `reasoning.encrypted_content` is refused too: it is the opaque blob a `store=false`
//  client replays to hand a reasoning trace back (sglang `responses_adapters.py` names it
//  as one of two things chat cannot express), and ocoreai has no engine path that consumes
//  one. vllm and sglang both refuse it as well, so refusing is field practice here, not a
//  gap dressed up as a choice.
//
//  ### Optionality is a wire fact, not an init default
//  Every field the contract calls optional is `Optional` here: the synthesized `Decodable`
//  requires every non-Optional key, so a default does not make a key absent-able
//  (`Handlers/AGENTS.md` § Wire DTOs, gated by `WireDTOOptionalityTests`).

import Foundation

// MARK: - Request

/// `POST /v1/responses`. Only `model` and `input` are required.
struct ResponsesRequest: Codable, Sendable {
    let model: String
    let input: ResponsesInput
    let instructions: String?
    let previousResponseId: String?
    let store: Bool?
    let background: Bool?
    let stream: Bool?
    let include: [String]?
    let tools: [ResponsesTool]?
    let toolChoice: ResponsesToolChoice?
    let maxOutputTokens: Int?
    let temperature: Double?
    let topP: Double?
    let reasoning: ResponsesReasoningParam?
    let text: ResponsesTextParam?
    let metadata: [String: String]?
    let user: String?
    /// Rejected by name rather than ignored: a prompt template overrides the assembled
    /// conversation, which is the one thing our steer seam and cache keys cannot tolerate.
    let prompt: ResponsesJSONValue?
    /// Rejected by name, same reason as `previous_response_id`: the spec's `conversation`
    /// ("items from this conversation are prepended to `input_items`", `ConversationParam` in
    /// the OpenAI spec) binds server-side stored state, and nothing here stores anything.
    let conversation: ResponsesJSONValue?

    enum CodingKeys: String, CodingKey {
        case model, input, instructions, store, background, stream, include, tools, reasoning, text,
            temperature, metadata, user, prompt, conversation
        case previousResponseId = "previous_response_id"
        case toolChoice = "tool_choice"
        case maxOutputTokens = "max_output_tokens"
        case topP = "top_p"
    }
}

/// `input` is a plain string or an ordered item list; a decoder that picked one shape would
/// answer 400 to a caller doing the other.
enum ResponsesInput: Codable, Sendable {
    case text(String)
    case items([ResponsesInputItem])

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let text = try? box.decode(String.self) {
            self = .text(text)
            return
        }
        self = .items(try box.decode([ResponsesInputItem].self))
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .text(let text): try box.encode(text)
        case .items(let items): try box.encode(items)
        }
    }
}

/// One entry of the caller's replayed history. `message` carries the caller's own role;
/// `function_call` / `function_call_output` are the caller's executed tools coming back;
/// `reasoning` is a trace, which this build refuses when it carries `encrypted_content`.
struct ResponsesInputItem: Codable, Sendable {
    let type: String?
    let role: String?
    /// A string OR an array of typed parts — one union, not an array of unions. Declaring the
    /// array form makes the legal `"content":"hi"` body a 400 and the legal
    /// `"content":[{"type":"input_text",…}]` body a 400 too, because each element then has to
    /// be a string-or-array itself. Caught by `ResponsesRequestDecodingTests`.
    let content: ResponsesInputContent?
    let callId: String?
    let name: String?
    let arguments: String?
    let output: ResponsesJSONValue?
    let id: String?
    let summary: [ResponsesReasoningSummary]?
    let encryptedContent: String?

    enum CodingKeys: String, CodingKey {
        case type, role, content, name, arguments, output, id, summary
        case callId = "call_id"
        case encryptedContent = "encrypted_content"
    }

    /// The item kind, defaulting the way the contract does: a bare `{role, content}` object
    /// IS a message.
    var kind: String { type ?? "message" }
}

/// Message content: a string, or typed parts. `input_text` / `input_image` / `input_file`
/// on the way in, `output_text` on the way back.
enum ResponsesInputContent: Codable, Sendable {
    case text(String)
    case parts([ResponsesContentPart])

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let text = try? box.decode(String.self) {
            self = .text(text)
            return
        }
        self = .parts(try box.decode([ResponsesContentPart].self))
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .text(let text): try box.encode(text)
        case .parts(let parts): try box.encode(parts)
        }
    }
}

/// A typed content part. Kept as a type + optional payload rather than one struct per part,
/// because the vocabulary is open-ended (`refusal`, `video`, `audio`) and an unknown part
/// must survive a round trip instead of killing the decode.
struct ResponsesContentPart: Codable, Sendable {
    let type: String
    let text: String?
    let refusal: String?
    let imageUrl: String?
    let fileUrl: String?
    let fileId: String?
    let detail: String?
    /// `output_text` carries these two arrays even when empty (the standard's
    /// `OutputTextContent` lists `annotations` and `logprobs` in `required`, and the
    /// reference's own example emits `"annotations": [], "logprobs": []`). They are absent
    /// on every other part kind, so they are only forced on `output_text` at encode time
    /// (see ``encode(to:)``) rather than threaded through every construction site.
    var annotations: [ResponsesJSONValue]? = nil
    var logprobs: [ResponsesJSONValue]? = nil

    enum CodingKeys: String, CodingKey {
        case type, text, refusal, detail
        case imageUrl = "image_url"
        case fileUrl = "file_url"
        case fileId = "file_id"
        case annotations
        case logprobs
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(refusal, forKey: .refusal)
        try container.encodeIfPresent(imageUrl, forKey: .imageUrl)
        try container.encodeIfPresent(fileUrl, forKey: .fileUrl)
        try container.encodeIfPresent(fileId, forKey: .fileId)
        try container.encodeIfPresent(detail, forKey: .detail)
        if type == "output_text" {
            try container.encode(annotations ?? [], forKey: .annotations)
            try container.encode(logprobs ?? [], forKey: .logprobs)
        } else {
            try container.encodeIfPresent(annotations, forKey: .annotations)
            try container.encodeIfPresent(logprobs, forKey: .logprobs)
        }
    }
}

/// A caller-declared tool. Anything whose execution would be ours (`web_search`,
/// `file_search`, `code_interpreter`, `computer_use`, `custom`, `mcp`, a namespace) is
/// refused by name at the handler: the declaration asks us to run something we cannot run.
struct ResponsesTool: Codable, Sendable {
    let type: String?
    let name: String?
    let description: String?
    let parameters: ResponsesJSONValue?
    let strict: Bool?

    var kind: String { type ?? "function" }
}

/// `tool_choice` — the string modes, or a named/forced function.
struct ResponsesToolChoice: Codable, Sendable {
    let mode: String?
    let type: String?
    let name: String?
    let id: String?

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let text = try? box.decode(String.self) {
            mode = text
            type = nil
            name = nil
            id = nil
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        mode = try keyed.decodeIfPresent(String.self, forKey: .mode)
        type = try keyed.decodeIfPresent(String.self, forKey: .type)
        name = try keyed.decodeIfPresent(String.self, forKey: .name)
        id = try keyed.decodeIfPresent(String.self, forKey: .id)
    }

    private enum CodingKeys: String, CodingKey { case mode, type, name, id }

    func encode(to encoder: Encoder) throws {
        if mode != nil && type == nil {
            var box = encoder.singleValueContainer()
            try box.encode(mode)
            return
        }
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        try keyed.encodeIfPresent(mode, forKey: .mode)
        try keyed.encodeIfPresent(type, forKey: .type)
        try keyed.encodeIfPresent(name, forKey: .name)
        try keyed.encodeIfPresent(id, forKey: .id)
    }
}

/// `reasoning: {effort, summary, encrypted_content?}`. `encrypted_content` decodes here so
/// the refusal can name the field instead of dropping it silently.
struct ResponsesReasoningParam: Codable, Sendable {
    let effort: String?
    let summary: String?
    let generateSummary: String?

    enum CodingKeys: String, CodingKey {
        case effort, summary
        case generateSummary = "generate_summary"
    }
}

struct ResponsesReasoningSummary: Codable, Sendable {
    let type: String?
    let text: String?
}

/// `text: {format, verbosity}`. A structured-output format is honored only where the chat
/// face already honors one; anything else is refused by name, not downgraded in silence.
struct ResponsesTextParam: Codable, Sendable {
    let format: ResponsesTextFormat?
    let verbosity: String?
}

struct ResponsesTextFormat: Codable, Sendable {
    let type: String
    let name: String?
    let schema: ResponsesJSONValue?
    let strict: Bool?
}

// MARK: - Response

/// The `response` object. `output` holds typed items; `output` is empty until a status
/// says why.
struct ResponseObject: Codable, Sendable {
    let id: String
    let object: String
    let createdAt: Int
    let status: ResponsesStatus
    let error: ResponsesError?
    let incompleteDetails: ResponsesIncompleteDetails?
    let instructions: String?
    let model: String
    let output: [ResponsesOutputItem]
    let outputText: String
    let previousResponseId: String?
    let store: Bool
    let tools: [ResponsesTool]
    let usage: ResponsesUsage?

    /// The settings block the standard echoes on every `response`, required keys included:
    /// measured 12-02 against `~/references/openai-openapi/openapi.json`
    /// (`ResponseProperties` + the `Response` tail), the required list is
    /// `id, object, created_at, error, incomplete_details, instructions, model, tools,
    /// output, parallel_tool_calls, metadata, tool_choice, temperature, top_p,
    /// access_programs` — nullable members must still be *present*, and a strict SDK
    /// (`openai` Responses model, sglang `protocol.py:2415-2470` which carries one default
    /// per key for exactly this reason) rejects a body with a required key absent. The
    /// scalars are the caller's own request echoed back; `parallel_tool_calls`/`tool_choice`
    /// keep OpenAI's documented defaults when the request did not set them;
    /// `accessPrograms` is the newest required key and no backend here has an
    /// access-program concept, so it is a fixed null.
    var parallelToolCalls: Bool = true
    var toolChoice: ResponsesJSONValue = .string("auto")
    var metadata: [String: String] = [:]
    var temperature: Double? = nil
    var topP: Double? = nil
    var user: String? = nil
    var maxOutputTokens: Int? = nil
    var reasoning: ResponsesJSONValue? = nil
    var truncation: String? = nil
    /// Unix seconds when the turn reached a terminal status; null while it has not.
    var completedAt: Int? = nil
    /// The newest required member. No backend here has an access-program concept, so it is
    /// a fixed null; it is a stored property (not just an encode-time literal) because the
    /// synthesized `Decodable` needs one stored property per `CodingKeys` case.
    var accessPrograms: ResponsesJSONValue? = nil

    enum CodingKeys: String, CodingKey {
        case id, object, status, error, instructions, model, output, store, tools, usage
        case createdAt = "created_at"
        case completedAt = "completed_at"
        case incompleteDetails = "incomplete_details"
        case outputText = "output_text"
        case previousResponseId = "previous_response_id"
        case parallelToolCalls = "parallel_tool_calls"
        case toolChoice = "tool_choice"
        case metadata
        case temperature
        case topP = "top_p"
        case user
        case maxOutputTokens = "max_output_tokens"
        case reasoning
        case truncation
        case accessPrograms = "access_programs"
    }

    /// The synthesized encoder drops every nil optional, which for this object means
    /// dropping spec-*required* keys (`error`, `incomplete_details`, `instructions`,
    /// `previous_response_id`, `temperature`, …). Required-and-nullable keys are therefore
    /// encoded explicitly; genuinely-absent extensions (`reasoning` when the caller did not
    /// ask) keep omit-when-absent.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(object, forKey: .object)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(completedAt, forKey: .completedAt)
        if let error {
            try container.encode(error, forKey: .error)
        } else {
            try container.encodeNil(forKey: .error)
        }
        if let incompleteDetails {
            try container.encode(incompleteDetails, forKey: .incompleteDetails)
        } else {
            try container.encodeNil(forKey: .incompleteDetails)
        }
        try container.encode(instructions, forKey: .instructions)
        try container.encode(model, forKey: .model)
        try container.encode(output, forKey: .output)
        try container.encode(outputText, forKey: .outputText)
        try container.encode(previousResponseId, forKey: .previousResponseId)
        try container.encode(store, forKey: .store)
        try container.encode(tools, forKey: .tools)
        try container.encode(usage, forKey: .usage)
        try container.encode(parallelToolCalls, forKey: .parallelToolCalls)
        try container.encode(toolChoice, forKey: .toolChoice)
        try container.encode(metadata, forKey: .metadata)
        try container.encode(temperature, forKey: .temperature)
        try container.encode(topP, forKey: .topP)
        try container.encode(user, forKey: .user)
        try container.encode(maxOutputTokens, forKey: .maxOutputTokens)
        try container.encode(truncation, forKey: .truncation)
        try container.encode(ResponsesJSONValue.null, forKey: .accessPrograms)
        try container.encodeIfPresent(reasoning, forKey: .reasoning)
    }
}

extension ResponseObject {
    /// One home for the settings echo the standard carries on every `response`:
    /// `metadata`/`temperature`/`top_p`/`user`/`max_output_tokens` are the caller's own
    /// request values returned verbatim, `tool_choice` keeps the wire shape the caller
    /// used (a string stays a string), and `completed_at` is the wall clock of this
    /// build reaching `completed` — never a guess. A constructed object passes through
    /// here at every emission site, so the non-stream body and the stream's terminal
    /// frame cannot drift apart on a later field addition.
    func echoing(_ request: ResponsesRequest) -> ResponseObject {
        var response = self
        response.metadata = request.metadata ?? [:]
        response.temperature = request.temperature
        response.topP = request.topP
        response.user = request.user
        response.maxOutputTokens = request.maxOutputTokens
        if let choice = request.toolChoice {
            if let mode = choice.mode {
                response.toolChoice = .string(mode)
            } else {
                var shape: [String: ResponsesJSONValue] = [
                    "type": .string(choice.type ?? "function")
                ]
                if let name = choice.name { shape["name"] = .string(name) }
                if let id = choice.id { shape["id"] = .string(id) }
                response.toolChoice = .object(shape)
            }
        }
        if let reasoning = request.reasoning, reasoning.effort != nil || reasoning.summary != nil {
            response.reasoning = .object([
                "effort": reasoning.effort.map(ResponsesJSONValue.string) ?? .null,
                "summary": reasoning.summary.map(ResponsesJSONValue.string) ?? .null,
            ])
        }
        if status == .completed {
            response.completedAt = Int(Date().timeIntervalSince1970)
        }
        return response
    }
}

/// The terminal words of a turn. `incomplete` and `failed` are states a client can read a
/// reason from; a turn that stops without one of these four never leaves the handler.
enum ResponsesStatus: String, Codable, Sendable {
    case completed
    case failed
    case inProgress = "in_progress"
    case cancelled
    case queued
    case incomplete
}

struct ResponsesError: Codable, Sendable {
    let code: String
    let message: String
}

struct ResponsesIncompleteDetails: Codable, Sendable {
    let reason: String
}

/// One emitted output item: `message`, `function_call` or `reasoning`.
struct ResponsesOutputItem: Codable, Sendable {
    let type: String
    let id: String
    let status: String?
    let role: String?
    let content: [ResponsesContentPart]?
    let callId: String?
    let name: String?
    let arguments: String?
    let summary: [ResponsesReasoningSummary]?
    let encryptedContent: String?

    enum CodingKeys: String, CodingKey {
        case type, id, status, role, content, name, arguments, summary
        case callId = "call_id"
        case encryptedContent = "encrypted_content"
    }

    static func message(id: String, text: String) -> ResponsesOutputItem {
        ResponsesOutputItem(
            type: "message", id: id, status: "completed", role: "assistant",
            content: [
                ResponsesContentPart(
                    type: "output_text", text: text, refusal: nil,
                    imageUrl: nil, fileUrl: nil, fileId: nil, detail: nil)
            ],
            callId: nil, name: nil, arguments: nil, summary: nil, encryptedContent: nil)
    }

    static func functionCall(id: String, callId: String, name: String, arguments: String)
        -> ResponsesOutputItem
    {
        ResponsesOutputItem(
            type: "function_call", id: id, status: "completed", role: nil, content: nil,
            callId: callId, name: name, arguments: arguments, summary: nil, encryptedContent: nil)
    }

    static func reasoning(id: String, text: String) -> ResponsesOutputItem {
        ResponsesOutputItem(
            type: "reasoning", id: id, status: "completed", role: nil, content: nil,
            callId: nil, name: nil, arguments: nil,
            summary: [ResponsesReasoningSummary(type: "summary_text", text: text)],
            encryptedContent: nil)
    }
}

struct ResponsesUsage: Codable, Sendable {
    let inputTokens: Int
    let outputTokens: Int
    let totalTokens: Int

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case totalTokens = "total_tokens"
    }
}

// MARK: - Stream events

/// The event vocabulary this face emits. The literals are the contract: they are
/// byte-identical across vllm, sglang, Rapid-MLX, oh-my-pi, codex and omlx, so a client
/// written against any of them reads this face. Deliberately absent: `refusal.*`,
/// `code_interpreter_call.*`, `web_search_call.*`, `mcp_call*`, `audio.*`,
/// `custom_tool_call_input.*` and the compaction events — this build emits no such item,
/// and emitting an event whose item cannot exist is how a stream starts lying.
enum ResponsesStreamEventType: String, Codable, Sendable {
    case created = "response.created"
    case inProgress = "response.in_progress"
    case outputItemAdded = "response.output_item.added"
    case outputItemDone = "response.output_item.done"
    case contentPartAdded = "response.content_part.added"
    case contentPartDone = "response.content_part.done"
    case outputTextDelta = "response.output_text.delta"
    case outputTextDone = "response.output_text.done"
    case functionCallArgumentsDelta = "response.function_call_arguments.delta"
    case functionCallArgumentsDone = "response.function_call_arguments.done"
    case reasoningTextDelta = "response.reasoning_text.delta"
    case reasoningTextDone = "response.reasoning_text.done"
    case completed = "response.completed"
    case incomplete = "response.incomplete"
    case failed = "response.failed"

    /// The whole vocabulary this face may emit. Listed rather than counted so a deleted case
    /// is a compile error at the emitter, and so the gate can floor the count against a
    /// scan that stopped matching (`ResponsesOutputTests.vocabularyFloor`).
    static var allKnownCases: [ResponsesStreamEventType] {
        [
            .created, .inProgress, .outputItemAdded, .outputItemDone, .contentPartAdded,
            .contentPartDone, .outputTextDelta, .outputTextDone, .functionCallArgumentsDelta,
            .functionCallArgumentsDone, .reasoningTextDelta, .reasoningTextDone, .completed,
            .incomplete, .failed,
        ]
    }
}

/// One SSE `data` payload. One flat shape with optional members, because every event
/// carries `type` + `sequence_number` and the rest varies by kind; a per-event struct set
/// would be 15 types whose only difference is which keys are nil.
struct ResponsesStreamEvent: Codable, Sendable {
    let type: ResponsesStreamEventType
    var sequenceNumber: Int
    let response: ResponseObject?
    let outputIndex: Int?
    let item: ResponsesOutputItem?
    let itemId: String?
    let contentIndex: Int?
    let part: ResponsesContentPart?
    let delta: String?
    let text: String?
    let arguments: String?
    let summary: String?
    let error: ResponsesError?

    enum CodingKeys: String, CodingKey {
        case type, response, item, delta, text, arguments, summary, error
        case sequenceNumber = "sequence_number"
        case outputIndex = "output_index"
        case itemId = "item_id"
        case contentIndex = "content_index"
        case part
    }
}

/// Any JSON value, for the fields whose shape belongs to the caller (a tool's `parameters`,
/// a structured-output `schema`, an opaque `function_call_output`, a refused `prompt`).
/// `JSONSerialization` rejects a top-level scalar, so a passthrough needs a sum type, not
/// `Any`. One home for this shape exists per module boundary on purpose: MCP's nested
/// `JSONValue` is that subsystem's, and reaching into it would couple two wire faces.
indirect enum ResponsesJSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ResponsesJSONValue])
    case object([String: ResponsesJSONValue])

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() {
            self = .null
            return
        }
        if let value = try? box.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? box.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? box.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? box.decode([ResponsesJSONValue].self) {
            self = .array(value)
            return
        }
        self = .object(try box.decode([String: ResponsesJSONValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .null: try box.encodeNil()
        case .bool(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .string(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        }
    }
}
