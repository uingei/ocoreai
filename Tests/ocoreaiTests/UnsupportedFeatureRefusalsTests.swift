// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
// UnsupportedFeatureRefusalsTests.swift. A spec field this build cannot honor comes back a
// refusal that names the field, or it is concealed behind a 200. AGENTS.md invariant 2.
//
// The silent shape was measured 10-31 on `/v1/completions`: six un-honoured parameters each
// produced a body identical to the plain request, HTTP 200. `echo` was the expensive one — a
// loglikelihood harness scored the continuation it got and reported an accuracy from the wrong
// quantity. This suite pins the opposite shape across the faces that take those fields: the
// refusal arrives with `param` naming what the client sent and a message stating an exit, and
// the fields that are genuinely honored (real knobs, or the default) still reach the engine.
// Live route: probe 37 (scripted engine, no weights), which decides the same claims on a server.

import Foundation
import Testing

@testable import ocoreai

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

@Suite("Named refusals for un-honored spec fields — across faces")
struct UnsupportedFeatureRefusalsTests {

    // MARK: /v1/chat/completions

    private func chat(_ json: String) throws -> AppError? {
        let req = try decode(ChatCompletionRequest.self, json)
        return req.unsupportedFeatureError()
    }

    private static func chatWith(_ extra: String = "") -> String {
        let tail = extra.isEmpty ? "" : ",\(extra)"
        return "{\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]\(tail)}"
    }

    @Test("logprobs / top_logprobs answer the completion face's 501, not a silent 200")
    func chatLogprobs() throws {
        for body in [Self.chatWith("\"logprobs\":true"), Self.chatWith("\"top_logprobs\":5")] {
            let error = try chat(body)
            guard case .some(.logitsUnsupported) = error else {
                Issue.record("expected logitsUnsupported, got \(String(describing: error))")
                continue
            }
            #expect(error?.status.code == 501)
        }
        // top_logprobs:0 asks for nothing; it must not fire the 501.
        #expect(try chat(Self.chatWith("\"top_logprobs\":0")) == nil)
    }

    @Test("each un-honored chat field is refused with its own `param`")
    func chatNamedParams() throws {
        let cases: [(String, String)] = [
            ("\"logit_bias\":{\"50257\":1.0}", "logit_bias"),
            ("\"web_search_options\":{}", "web_search_options"),
            ("\"modalities\":[\"text\",\"audio\"]", "modalities"),
            ("\"audio\":{\"voice\":\"alloy\",\"format\":\"wav\"}", "audio"),
            ("\"functions\":[{\"name\":\"f\"}]", "functions"),
            ("\"function_call\":\"auto\"", "function_call"),
            ("\"verbosity\":\"low\"", "verbosity"),
        ]
        for (extra, expectedParam) in cases {
            let error = try chat(Self.chatWith(extra))
            guard case .some(.invalidParameter(let param, let message, _)) = error else {
                Issue.record(
                    "\(extra): expected invalidParameter, got \(String(describing: error))")
                continue
            }
            #expect(param == expectedParam, "\(extra) → param \(param)")
            // A refusal must offer a way forward, not just a wall (the exit lives in the message).
            #expect(
                message.lowercased().contains("not implemented") || message.contains("`"),
                "\(extra): refusal must name the gap: \(message)")
        }
    }

    /// An empty `logit_bias`, `modalities:["text"]`, and a clean body all ask for nothing and
    /// must NOT be refused, or the refusal over-fires and costs a working client a turn.
    @Test("the refusals do not fire on defaults or honored shapes")
    func chatDefaultsPass() throws {
        #expect(try chat(Self.chatWith()) == nil)
        #expect(try chat(Self.chatWith("\"logit_bias\":{}")) == nil)
        #expect(try chat(Self.chatWith("\"modalities\":[\"text\"]")) == nil)
        #expect(try chat(Self.chatWith("\"logit_bias\":{},\"modalities\":[\"text\"]")) == nil)
    }

    // MARK: /v1/completions

    private static func completionsWith(_ extra: String = "") -> String {
        let tail = extra.isEmpty ? "" : ",\(extra)"
        return "{\"prompt\":\"hi\",\"max_tokens\":4\(tail)}"
    }

    @Test("completions best_of / logit_bias refused by name; best_of:1 passes")
    func completionsUnkeptPromises() throws {
        let bestOf = try decode(CompletionRequest.self, Self.completionsWith("\"best_of\":3"))
            .unkeptPromise()
        guard case .some(.invalidParameter(let p, _, _)) = bestOf else {
            Issue.record("best_of:3 must refuse")
            return
        }
        #expect(p == "best_of")
        // best_of:1 is the default and asks for exactly what this route produces.
        #expect(
            try decode(CompletionRequest.self, Self.completionsWith("\"best_of\":1"))
                .unkeptPromise() == nil)
        let bias = try decode(
            CompletionRequest.self, Self.completionsWith("\"logit_bias\":{\"1\":2}")
        )
        .unkeptPromise()
        guard case .some(.invalidParameter(let bp, _, _)) = bias else {
            Issue.record("logit_bias must refuse")
            return
        }
        #expect(bp == "logit_bias")
    }

    @Test("token-id prompt is refused naming the shape, not as 'empty'")
    func completionsTokenPrompt() throws {
        for json in [
            "{\"prompt\":[1,2,3]}", "{\"prompt\":[[1,2],[3,4]]}",
        ] {
            let req = try decode(CompletionRequest.self, json)
            #expect(req.promptTokenIDsRequested, "\(json) must be tagged a token-id prompt")
            #expect(req.prompt.isEmpty)  // normalized away, so the empty-prompt 400 would mislead
            let error = req.tokenIDPromptError()
            guard case .some(.invalidParameter(let p, let message, _)) = error else {
                Issue.record("\(json): expected token-id refusal")
                continue
            }
            #expect(p == "prompt")
            #expect(message.contains("token-id"), "must name the shape: \(message)")
        }
        // A text prompt never sets the flag.
        let text = try decode(CompletionRequest.self, "{\"prompt\":\"hello\"}")
        #expect(!text.promptTokenIDsRequested)
        #expect(text.tokenIDPromptError() == nil)
    }

    // MARK: /v1/messages

    @Test("a provider-executed tool is refused by name; a custom tool is not")
    func anthropicServerTool() throws {
        let server = """
            {"model":"m","max_tokens":16,"messages":[{"role":"user","content":"hi"}],\
            "tools":[{"type":"web_search_20250305","name":"web_search"}]}
            """
        let req = try decode(AnthropicMessageRequest.self, server)
        let error = req.serverToolRefusal()
        guard case .some(.invalidParameter(let p, let message, _)) = error else {
            Issue.record("server tool must refuse, got \(String(describing: error))")
            return
        }
        #expect(p == "tools[].type")
        #expect(message.contains("web_search_20250305"), "must name the tool type: \(message)")
        // A custom tool (type absent) must not trip the refusal.
        let custom = """
            {"model":"m","max_tokens":16,"messages":[{"role":"user","content":"hi"}],\
            "tools":[{"name":"get_weather","input_schema":{"type":"object"}}]}
            """
        #expect(try decode(AnthropicMessageRequest.self, custom).serverToolRefusal() == nil)
    }

    @Test("thinking.type maps adaptive to ON, between_tools to OFF up front")
    func anthropicThinking() throws {
        let cases: [(String, Bool?)] = [
            ("enabled", true), ("adaptive", true),
            ("disabled", false), ("between_tools", false),
            ("bogus", nil),
        ]
        for (type, expected) in cases {
            let req = try decode(
                AnthropicMessageRequest.self,
                """
                {"model":"m","max_tokens":16,"messages":[{"role":"user","content":"hi"}],\
                "thinking":{"type":"\(type)"}}
                """
            )
            #expect(req.thinking?.reasoningEnabled == expected, "type \(type)")
        }
    }

    // MARK: /v1/responses

    @Test("conversation binding is refused like previous_response_id")
    func responsesConversation() throws {
        let req = try decode(
            ResponsesRequest.self,
            "{\"model\":\"m\",\"input\":\"hi\",\"conversation\":\"conv_123\"}"
        )
        let error = ResponsesWire.unsupportedFeatureError(req)
        guard case .some(.invalidParameter(let p, let message, _)) = error else {
            Issue.record("conversation must refuse, got \(String(describing: error))")
            return
        }
        #expect(p == "conversation")
        #expect(
            message.contains("stores nothing") || message.contains("input"),
            "must give the stateless exit: \(message)")
        // No conversation → no refusal from this rule.
        let clean = try decode(ResponsesRequest.self, "{\"model\":\"m\",\"input\":\"hi\"}")
        #expect(ResponsesWire.unsupportedFeatureError(clean) == nil)
    }
}
