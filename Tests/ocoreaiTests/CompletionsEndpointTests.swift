// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Completions Endpoint Tests. /v1/completions wire contract + HTTP validation
///
/// Two suites:
/// 1. ``CompletionsWireTests``. Precise-value DTO decode/encode assertions
///    (prompt union decode, default fields, object/id/choices/usage wire shape,
///    stream-option usage presence). No inference required.
/// 2. ``CompletionsE2ETests``. HTTP pipeline (router guard → handler validation)
///    through a real Hummingbird test app, mirroring ``HTTPE2ESmokeTests`` scope
///    (no inference / no model load).

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import Testing
import ocoreaiTestUtilities

@testable import ocoreai

// MARK: - Wire Contract (DTO decode/encode, precise values)

@Suite("Completions Wire — DTO Contract")
struct CompletionsWireTests {
    private func decode(_ json: String) throws -> CompletionRequest {
        try JSONDecoder().decode(CompletionRequest.self, from: Data(json.utf8))
    }

    private static func encodeDict<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    // MARK: Prompt union decode

    @Test("Bare-string prompt decodes to single-element array")
    func bareStringPrompt() throws {
        let req = try decode(#"{"prompt": "Hello world", "model": "m"}"#)
        #expect(req.prompt == ["Hello world"])
        #expect(req.prompt.count == 1)
    }

    @Test("Array-of-strings prompt decodes preserving order")
    func arrayPrompt() throws {
        let req = try decode(#"{"prompt": ["a", "b", "c"]}"#)
        #expect(req.prompt == ["a", "b", "c"])
    }

    @Test("Missing prompt field decodes to empty (enforced as 400 at router/handler)")
    func missingPromptDecodesEmpty() throws {
        // House design: decode is lenient (token-id payloads must not hard-fail,
        // per `init(from:)` comment); the 400 is enforced by the router guard
        // + handler guard (both observed in-tree at 169-170 / 57-59).
        let req = try decode(#"{"model": "m"}"#)
        #expect(req.prompt.isEmpty)
    }

    @Test("Empty-string array prompt decodes (handler rejects via 400)")
    func emptyArrayPromptDecodes() throws {
        let req = try decode(#"{"prompt": []}"#)
        #expect(req.prompt.isEmpty)
    }

    // MARK: Wire defaults (vllm parity)

    @Test("Defaults: n=1, stream=false, temperature=0.7, penalties=0")
    func wireDefaults() throws {
        let req = try decode(#"{"prompt": "hi"}"#)
        #expect(req.n == 1)
        #expect(req.stream == false)
        #expect(req.temperature == 0.7)
        #expect(req.topP == nil)
        #expect(req.maxTokens == nil)
        #expect(req.frequencyPenalty == 0)
        #expect(req.presencePenalty == 0)
        #expect(req.echo == false)
        #expect(req.stop == nil)
        #expect(req.streamOptions == nil)
    }

    @Test("Explicit values override defaults")
    func explicitOverrides() throws {
        let req = try decode(
            #"{"prompt": "hi", "n": 3, "seed": 42, "temperature": 0.1, "top_p": 0.9, "max_tokens": 128, "stop": ["\n"], "stream": true}"#
        )
        #expect(req.n == 3)
        #expect(req.seed == 42)
        #expect(req.temperature == 0.1)
        #expect(req.topP == 0.9)
        #expect(req.maxTokens == 128)
        #expect(
            req.stop?.first == "\n",
            "stop first = \(String(format: "%d chars", (req.stop?.first ?? "").utf8.count)) utf8")
        #expect(req.stream == true)
    }

    // MARK: Non-stream response encode

    @Test("TextCompletionResponse wire shape (object/id/choices/usage)")
    func responseEncode() throws {
        let resp = TextCompletionResponse(
            id: "cmpl-test123",
            created: 1_700_000_000,
            model: "model-x",
            choices: [
                TextCompletionChoice(text: "Hi there", finishReason: "stop", index: 0)
            ],
            usage: Usage(input: 9, output: 3),
        )
        let root = try Self.encodeDict(resp)
        #expect(root["object"] as? String == "text_completion")
        #expect(root["id"] as? String == "cmpl-test123")
        #expect(root["created"] as? Int == 1_700_000_000)
        #expect(root["model"] as? String == "model-x")

        let choices = root["choices"] as? [[String: Any]]
        #expect(choices?.count == 1)
        #expect(choices?[0]["text"] as? String == "Hi there")
        #expect(choices?[0]["finish_reason"] as? String == "stop")
        #expect(choices?[0]["index"] as? Int == 0)

        let usage = root["usage"] as? [String: Any]
        #expect(usage?["prompt_tokens"] as? Int == 9)
        #expect(usage?["completion_tokens"] as? Int == 3)
        #expect(usage?["total_tokens"] as? Int == 12)
    }

    @Test("Multiple choices encode in order with distinct indices")
    func multipleChoicesEncode() throws {
        let resp = TextCompletionResponse(
            id: "cmpl-multi",
            created: 1,
            model: "m",
            choices: [
                TextCompletionChoice(text: "one", finishReason: "stop", index: 0),
                TextCompletionChoice(text: "two", finishReason: "length", index: 1),
            ],
            usage: Usage(input: 1, output: 8),
        )
        let root = try Self.encodeDict(resp)
        let choices = root["choices"] as? [[String: Any]]
        #expect(choices?.count == 2)
        #expect(choices?[0]["text"] as? String == "one")
        #expect(choices?[1]["text"] as? String == "two")
        #expect(choices?[0]["index"] as? Int == 0)
        #expect(choices?[1]["index"] as? Int == 1)
        #expect(choices?[1]["finish_reason"] as? String == "length")
    }

    // MARK: Stream chunk encode

    @Test("CompletionChunk: object + delta text, usage omitted when nil")
    func chunkNoUsage() throws {
        let chunk = CompletionChunk(
            id: "cmpl-s1",
            created: 1_700_000_001,
            model: "m",
            choices: [CompletionChunkChoice(text: "delta", finishReason: nil, index: 0)],
        )
        let root = try Self.encodeDict(chunk)
        #expect(root["object"] as? String == "text_completion")
        #expect(root["id"] as? String == "cmpl-s1")
        #expect(!root.keys.contains("usage"), "usage key must be absent when nil")
        let choices = root["choices"] as? [[String: Any]]
        let first = choices?.first ?? [:]
        #expect(first["text"] as? String == "delta")
        // The text-completion stream choice is required to carry `finish_reason` and
        // `logprobs` on every chunk (local spec `CompletionResponseStreamChoice`;
        // the live API sends them null mid-stream). This assertion used to demand their
        // absence — a pinned deviation, the same shape the 10-19 Anthropic comment
        // convicts. Measured 12-02: the keys were absent on the scripted face.
        #expect(
            first.keys.contains("finish_reason") && first["finish_reason"] is NSNull,
            "finish_reason must be present as null on delta chunks")
        #expect(
            first.keys.contains("logprobs") && first["logprobs"] is NSNull,
            "logprobs must be present as null on every text chunk")
    }

    @Test("CompletionChunk stop-chunk: empty text + finish_reason")
    func chunkStop() throws {
        let chunk = CompletionChunk(
            id: "cmpl-s2",
            created: 1_700_000_002,
            model: "m",
            choices: [CompletionChunkChoice(text: "", finishReason: "stop", index: 0)],
        )
        let root = try Self.encodeDict(chunk)
        let choices = root["choices"] as? [[String: Any]]
        #expect(choices?[0]["text"] as? String == "")
        #expect(choices?[0]["finish_reason"] as? String == "stop")
    }

    @Test("CompletionChunk with include_usage carries usage payload")
    func chunkWithUsage() throws {
        let chunk = CompletionChunk(
            id: "cmpl-s3",
            created: 1_700_000_003,
            model: "m",
            choices: [CompletionChunkChoice(text: "", finishReason: "stop", index: 0)],
            usage: Usage(input: 5, output: 4),
        )
        let root = try Self.encodeDict(chunk)
        let usage = root["usage"] as? [String: Any]
        #expect(usage?["prompt_tokens"] as? Int == 5)
        #expect(usage?["completion_tokens"] as? Int == 4)
        #expect(usage?["total_tokens"] as? Int == 9)
    }

    // MARK: A2 loglikelihood. What a position with no measurement looks like

    @Test("LogprobsResult: an unmeasured position is JSON null, arrays stay aligned")
    func logprobsNullAbsence() throws {
        // Two routes reach the same slot: the first prompt token (no preceding context) and a
        // position whose logits were never a distribution. Neither may arrive as a number.
        let result = LogprobsResult(
            tokens: ["a", "b"],
            tokenLogprobs: [nil, -log(2.0)],
            topLogprobs: [nil, ["b": -log(2.0)]],
            textOffset: [0, 1])
        let root = try Self.encodeDict(result)
        let values = root["token_logprobs"] as? [Any] ?? []
        #expect(values.count == 2)
        #expect(values[0] is NSNull)
        #expect((values[1] as? Double).map { abs($0 - (-log(2.0))) < 1e-12 } == true)
        // `tokens` / `token_logprobs` / `text_offset` are positional siblings: dropping a slot
        // would shift every later token onto the wrong logprob, so the null must carry its place.
        #expect(root["tokens"] as? [String] == ["a", "b"])
        #expect(root["text_offset"] as? [Int] == [0, 1])
    }

    @Test("A non-finite logprob has no JSON encoding at all")
    func nonFiniteLogprobCannotBeEncoded() {
        // Why the payload spends `null` instead of a sentinel: `0.0` encodes fine and reads as
        // probability 1.0, while the truthful number cannot be expressed, so absence, not a value.
        let result = LogprobsResult(
            tokens: ["a"], tokenLogprobs: [-Double.infinity], topLogprobs: [nil], textOffset: [0])
        #expect(throws: (any Error).self) { try JSONEncoder().encode(result) }
    }
}

// MARK: - Key coverage: every wire key this DTO declares must reach a property

/// A `CodingKeys` case that no line of `init(from:)` reads is a wire field a client can set
/// with no effect and no word. The same shape as the dropped `input_audio` part, one struct
/// over. Two were live here before this suite: `logprob_token_ids` and `repetition_context_size`
/// were declared, listed in `CodingKeys`, and never decoded, so `repetition_context_size` (the
/// spelling `/v1/chat/completions` honours at `ChatHandler.swift:635`) was dropped on this route
/// while its sibling knob was applied.
///
/// One body, every declared key, each value distinct from its default: that is what makes this
/// self-flooring rather than a list of hopes. A key name that drifts, or a decode line that is
/// deleted, leaves its property at the default and the assertion names it.
@Suite("Completions wire keys — declared keys are decoded keys")
struct CompletionRequestKeyCoverageTests {
    @Test("every declared wire key lands on its property, not on a default")
    func allDeclaredKeysDecode() throws {
        let wire = #"""
            {
              "model": "probe-model", "prompt": "The capital of France is", "n": 3,
              "stream": true, "stop": ["\n\n"], "temperature": 0.42, "top_p": 0.31,
              "top_k": 17, "max_tokens": 77, "frequency_penalty": 0.11,
              "presence_penalty": 0.12, "min_p": 0.05, "seed": 4242,
              "repetition_penalty": 1.05, "repetition_penalty_window": 9,
              "repetition_context_size": 12,
              "presence_context_size": 200, "frequency_context_size": 300,
              "stream_options": {"include_usage": true}, "echo": true, "suffix": " END",
              "logprobs": 2, "logprob_token_ids": [7, 8],
              "include_stop_str_in_output": true, "min_tokens": 5,
              "skip_special_tokens": false
            }
            """#
        let req = try JSONDecoder().decode(CompletionRequest.self, from: Data(wire.utf8))
        #expect(req.model == "probe-model")
        #expect(req.prompt == ["The capital of France is"])
        #expect(req.n == 3)
        #expect(req.stream == true)
        #expect(req.stop == ["\n\n"])
        #expect(req.temperature == 0.42)
        #expect(req.topP == 0.31)
        #expect(req.topK == 17)
        #expect(req.maxTokens == 77)
        #expect(req.frequencyPenalty == 0.11)
        #expect(req.presencePenalty == 0.12)
        #expect(req.minP == 0.05)
        #expect(req.seed == 4242)
        #expect(req.repetitionPenalty == 1.05)
        #expect(req.repetitionPenaltyWindow == 9)
        // The two this suite was written against: declared, never decoded.
        #expect(req.repetitionContextSize == 12)
        #expect(req.logprobTokenIds == [7, 8])
        // The penalty windows: declared after the round that found the two above, because a
        // penalty without its window is applied over a window the client never asked for.
        #expect(req.presenceContextSize == 200)
        #expect(req.frequencyContextSize == 300)
        #expect(req.streamOptions?.includeUsage == true)
        // The refused six still have to decode: the refusal is only honest if it knows what
        // the client sent.
        #expect(req.echo == true)
        #expect(req.suffix == " END")
        #expect(req.logprobs == 2)
        #expect(req.includeStopStrInOutput == true)
        #expect(req.minTokens == 5)
        #expect(req.skipSpecialTokens == false)
    }

    @Test("an absent key stays a default — the floor under the test above")
    func absentKeysStayAtDefaults() throws {
        let req = try JSONDecoder().decode(
            CompletionRequest.self, from: Data(#"{"prompt": "hi"}"#.utf8))
        #expect(req.repetitionContextSize == nil)
        #expect(req.presenceContextSize == nil)
        #expect(req.frequencyContextSize == nil)
        #expect(req.logprobTokenIds == nil)
        #expect(req.echo == false)
        #expect(req.minTokens == 0)
        #expect(req.skipSpecialTokens == true)
        #expect(req.n == 1)
    }

    @Test("a refused parameter is named by the field the client sent, not the next one")
    func unkeptPromiseNamesTheField() throws {
        func param(_ body: String) throws -> String? {
            let req = try JSONDecoder().decode(CompletionRequest.self, from: Data(body.utf8))
            guard case .invalidParameter(let p, _, _)? = req.unkeptPromise() else { return nil }
            return p
        }
        let plain = #"{"prompt": "hi", "model": "m"}"#
        #expect(try param(plain) == nil)
        #expect(try param(#"{"prompt":"hi","echo":true}"#) == "echo")
        #expect(try param(#"{"prompt":"hi","suffix":" x"}"#) == "suffix")
        #expect(try param(#"{"prompt":"hi","logprob_token_ids":[1]}"#) == "logprob_token_ids")
        #expect(
            try param(#"{"prompt":"hi","include_stop_str_in_output":true}"#)
                == "include_stop_str_in_output")
        #expect(try param(#"{"prompt":"hi","min_tokens":4}"#) == "min_tokens")
        #expect(try param(#"{"prompt":"hi","skip_special_tokens":false}"#) == "skip_special_tokens")
        // The defaults ask for nothing, and `logprobs` has its own honest answer (A2 scoring
        // where it exists, 501 `logitsUnsupported` where it does not). Never this refusal.
        #expect(
            try param(
                #"{"prompt":"hi","echo":false,"min_tokens":0,"skip_special_tokens":true,"logprobs":2}"#
            ) == nil)
        // The first offender is enough to act on; the order is stable so a probe can pin one.
        #expect(try param(#"{"prompt":"hi","min_tokens":4,"echo":true}"#) == "echo")
    }
}

// MARK: - E2E: Router guard + handler validation (no inference)

@Suite("Completions E2E — HTTP Validation Pipeline")
struct CompletionsE2ETests {
    // MARK: - Helpers (mirror HTTPE2ESmokeTests test-app construction)

    private static func uuidPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "comple_\(UUID().uuidString.prefix(8)).sqlite"
        ).path
    }

    private static func cleanupDBs(_ p1: String, _ p2: String) {
        try? FileManager.default.removeItem(atPath: p1)
        try? FileManager.default.removeItem(atPath: p2)
    }

    private static func makeRateLimitMiddleware() -> RateLimitMiddleware<OCoreAIContext> {
        RateLimitMiddleware(
            provider: RateLimitProvider(
                config: RateLimitProvider.Config(
                    globalRate: 1000,
                    globalBurst: 2000,
                    perModelRate: 500,
                    perModelBurst: 1000,
                    perIPRate: 500,
                    perIPBurst: 1000,
                    enabled: true
                ),
                logger: Logger(label: "test.comple")
            ),
            logger: Logger(label: "test.comple")
        )
    }

    private static func makeTestApp(_ dbPath1: String, _ dbPath2: String) async throws
        -> some ApplicationProtocol
    {
        // "no default configured" fixture: .default carries gemma as the
        // production default (EngineConfig.swift:61); since EnginePool now
        // seeds config-authored defaults into modelSamplingDefaults, these
        // 400-tests must explicitly clear it. The honest fixture shape for
        // "no default" is an empty defaultModelId, not an unseeded map.
        var poolConfig = EnginePoolConfig.default
        poolConfig.defaultModelId = ""
        let enginePool = EnginePool(
            config: poolConfig,
            logger: Logger(label: "test.comple"),
            tokenizerManager: TokenizerManager()
        )
        let store = SQLiteStore(path: dbPath1)
        try await store.open()
        let fts = FTS5Search(store: store)
        let compressor = SessionCompressor(store: store, fts: fts)

        let mbStore = SQLiteStore(path: dbPath2)
        try await mbStore.open()
        let mbFts = FTS5Search(store: mbStore)
        let mb = MessageBuilder(
            systemPromptBuilder: SystemPromptBuilder(basePrompt: "test"),
            sessionCompressor: SessionCompressor(store: mbStore, fts: mbFts),
            complexityAnalyzer: ComplexityAnalyzer(),
            thinkingBudget: ThinkingBudget()
        )

        let scheduler = SchedulerActor(
            maxQueueSize: 4,
            memoryTracker: nil,
            log: Logger(label: "test.comple")
        )

        let mcpBridge = MCPBridge(
            toolRegistry: ToolRegistry(log: Logger(label: "test.comple")),
            transport: MCPStdioTransport(log: Logger(label: "test.comple"))
        )

        return try await buildApplication(
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: MetricsRegistry(),
            sessionCompressor: compressor,
            semanticSearch: nil,
            mcpBridge: mcpBridge,
            systemPromptBuilder: SystemPromptBuilder(basePrompt: "test"),
            messageBuilder: mb,
            logger: Logger(label: "test.comple"),
            authMiddleware: AuthMiddleware<OCoreAIContext>(
                config: .default,
                logger: Logger(label: "test.comple")
            ),
            rateLimitMiddleware: makeRateLimitMiddleware(),
            hfToken: nil,
            msToken: nil
        )
    }

    private static func jsonBody(_ dict: [String: Any]) throws -> ByteBuffer {
        var buffer = ByteBufferAllocator().buffer(capacity: 1024)
        let data = try JSONSerialization.data(withJSONObject: dict, options: [])
        buffer.writeBytes(data)
        return buffer
    }

    private static func stringBody(_ s: String) -> ByteBuffer {
        var buffer = ByteBufferAllocator().buffer(capacity: s.utf8.count)
        buffer.writeString(s)
        return buffer
    }

    private static func responseBody(from response: TestResponse) -> String {
        response.body.getString(at: 0, length: response.body.readableBytes) ?? ""
    }

    // MARK: - Tests

    @Test("POST /v1/completions empty prompt → 400 with message")
    func emptyPrompt() async throws {
        let db1 = Self.uuidPath()
        let db2 = Self.uuidPath()
        defer { Self.cleanupDBs(db1, db2) }
        try await Self.makeTestApp(db1, db2).test(.router) { client in
            let buf: ByteBuffer = try Self.jsonBody([
                "model": "any-model", "prompt": "",
            ])
            var headers: HTTPFields = [:]
            headers[.contentType] = "application/json"
            try await client.execute(
                uri: "/v1/completions", method: .post, headers: headers, body: buf
            ) { response in
                #expect(response.status == .badRequest)
                let body = Self.responseBody(from: response)
                #expect(body.contains("non-empty"), "body: \(body)")
            }
        }
    }

    @Test("POST /v1/completions whitespace-only prompt array → 400")
    func whitespaceOnlyPrompts() async throws {
        let db1 = Self.uuidPath()
        let db2 = Self.uuidPath()
        defer { Self.cleanupDBs(db1, db2) }
        try await Self.makeTestApp(db1, db2).test(.router) { client in
            let buf: ByteBuffer = try Self.jsonBody([
                "model": "any-model", "prompt": ["   ", "\t\n"],
            ])
            var headers: HTTPFields = [:]
            headers[.contentType] = "application/json"
            try await client.execute(
                uri: "/v1/completions", method: .post, headers: headers, body: buf
            ) { response in
                #expect(response.status == .badRequest)
            }
        }
    }

    @Test("POST /v1/completions prompt but no model + no default → 400")
    func noModelNoDefault() async throws {
        // The premise is that NO model resolves. While another suite's lease holds
        // `OCOREAI_SCRIPTED_ENGINE`, `EnginePool.defaultModelId()` answers the scripted lane's
        // id and this payload serves 200 (measured 12-10: stable when run alone, rotates when
        // ToolSurfaceHonestyTests shares the process — the 11-27 ruling's shape, and its
        // answer: the victim leases too).
        let lease = await ProcessGlobalLease(envKeys: [ScriptedInference.environmentKey])
        defer { lease.release() }
        let db1 = Self.uuidPath()
        let db2 = Self.uuidPath()
        defer { Self.cleanupDBs(db1, db2) }
        try await Self.makeTestApp(db1, db2).test(.router) { client in
            let buf: ByteBuffer = try Self.jsonBody(["prompt": "say hi"])
            var headers: HTTPFields = [:]
            headers[.contentType] = "application/json"
            try await client.execute(
                uri: "/v1/completions", method: .post, headers: headers, body: buf
            ) { response in
                #expect(response.status == .badRequest)
                let body = Self.responseBody(from: response)
                #expect(body.contains("default model"), "body: \(body)")
            }
        }
    }

    @Test("POST /v1/completions stream=true decodes through router validation")
    func streamFlagValidation() async throws {
        // Same no-resolution premise as `noModelNoDefault`; same lease (11-27 precedent).
        let lease = await ProcessGlobalLease(envKeys: [ScriptedInference.environmentKey])
        defer { lease.release() }
        let db1 = Self.uuidPath()
        let db2 = Self.uuidPath()
        defer { Self.cleanupDBs(db1, db2) }
        try await Self.makeTestApp(db1, db2).test(.router) { client in
            let buf: ByteBuffer = try Self.jsonBody([
                "prompt": "hi", "stream": true,
            ])
            var headers: HTTPFields = [:]
            headers[.contentType] = "application/json"
            try await client.execute(
                uri: "/v1/completions", method: .post, headers: headers, body: buf
            ) { response in
                // No model + no default → 400 regardless of stream flag.
                #expect(response.status == .badRequest)
            }
        }
    }

    @Test("POST /v1/completions invalid JSON → 400")
    func invalidJSON() async throws {
        let db1 = Self.uuidPath()
        let db2 = Self.uuidPath()
        defer { Self.cleanupDBs(db1, db2) }
        try await Self.makeTestApp(db1, db2).test(.router) { client in
            let buf = Self.stringBody("not json at all")
            var headers: HTTPFields = [:]
            headers[.contentType] = "application/json"
            try await client.execute(
                uri: "/v1/completions", method: .post, headers: headers, body: buf
            ) { response in
                #expect(response.status == .badRequest)
            }
        }
    }
}
