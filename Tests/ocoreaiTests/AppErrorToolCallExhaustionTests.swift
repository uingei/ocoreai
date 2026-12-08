// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// AppError.toolCallRetryExhausted contract tests. The std lane's bounded tool-call
/// recovery ends in a named refusal, not a bare 500 (CHANGELOG 12-03: a board task
/// exhausted the 3-attempt retry and the caller got `500 api_error` — model quality
/// wearing an HTTP-500 coat). The shape follows the wall's `context_window_exhausted`
/// pair and mini-swe-agent's named `exit_status`: one named `error_code`, the counters
/// the caller branches on, and a reason-aware remediation.
///
/// The scans floor themselves: a lost throw site or an unread tree reddens instead of
/// passing vacuously.

import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import NIOEmbedded
import Testing

@testable import ocoreai

/// A class, not a struct: `ResponseBody.write` consumes the writer as an existential
/// copy, and a struct copy would strand the bytes inside the copy.
private final class BodyCollector: ResponseBodyWriter {
    var bytes = ByteBuffer()
    func write(_ buffer: ByteBuffer) async throws {
        var incoming = buffer
        bytes.writeBuffer(&incoming)
    }
    func finish(_ trailingHeaders: HTTPFields?) async throws {}
}

private func request(path: String) -> Request {
    Request(
        head: HTTPRequest(method: .post, scheme: "http", authority: "127.0.0.1", path: path),
        body: .init(buffer: ByteBuffer()))
}

private func context() -> OCoreAIContext {
    OCoreAIContext(
        source: .init(channel: EmbeddedChannel(), logger: Logger(label: "test.apperror.exhaustion"))
    )
}

private func envelope(_ response: Response) async throws -> [String: Any] {
    let collector = BodyCollector()
    try await response.body.write(collector)
    let text = collector.bytes.getString(at: 0, length: collector.bytes.readableBytes) ?? ""
    let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    return root?["error"] as? [String: Any] ?? [:]
}

private func exhaustionRoot() -> URL {
    var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while root.path != "/",
        !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
    {
        root.deleteLastPathComponent()
    }
    #expect(root.path != "/", "repo root not found from \(#filePath)")
    return root
}

@Suite("AppError.toolCallRetryExhausted — the named refusal the exhausted retry owes")
struct ToolCallRetryExhaustionTests {

    @Test("status: badRequest — re-sending the identical request fails identically")
    func statusIsBadRequest() {
        let error = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "incomplete_output", toolName: "echo")
        #expect(error.status == .badRequest, "exhaustion must map to 400, got \(error.status)")
    }

    @Test("description: carries the counters and both exits")
    func descriptionCarriesCountersAndExits() {
        let error = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "incomplete_output", toolName: "echo")
        let text = error.description
        #expect(text.contains("3"), "the attempt count is missing: \(text)")
        #expect(text.contains("incomplete_output"), "the mechanism is missing: \(text)")
        #expect(text.contains("echo"), "the tool is missing: \(text)")
        #expect(text.contains("raise the output budget"), "exit one is missing: \(text)")
        #expect(text.contains("needs no tool call"), "exit two is missing: \(text)")

        let unnamed = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "malformedSyntax", toolName: nil)
        #expect(
            !unnamed.description.contains("tool:"),
            "a nil tool must not spell a tool slot: \(unnamed.description)")
    }

    @Test("envelope: error_code + counters + a reason-aware remediation, OpenAI face")
    func envelopeCarriesTheCounters() async throws {
        let error = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "incomplete_output", toolName: "echo")
        let response = try error.response(
            from: request(path: "/v1/chat/completions"), context: context())
        #expect(response.status == .badRequest)
        let body = try await envelope(response)
        #expect(body["error_code"] as? String == "tool_call_retry_exhausted")
        #expect(body["attempts"] as? Int == 3)
        #expect(body["reason"] as? String == "incomplete_output")
        #expect(body["tool"] as? String == "echo")
        let remediation = try #require(body["remediation"] as? String)
        #expect(remediation.contains("max_tokens"), "the budget exit is missing: \(remediation)")

        // The undeclared-tool mechanism gets its own exit — raising the budget does not
        // help a name the request never declared.
        let undeclared = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "undeclared_tool", toolName: "memory")
        let other = try await envelope(
            try undeclared.response(
                from: request(path: "/v1/chat/completions"), context: context()))
        #expect(
            (other["remediation"] as? String)?.contains("declare") == true,
            "the declare exit is missing: \(other["remediation"] ?? "nil")")
        #expect(
            other["tool"] as? String == "memory",
            "the called name is the fact the caller repairs against: \(other)")
    }

    @Test("a nil tool name is omitted from the envelope, never nulled")
    func nilToolIsOmitted() async throws {
        let error = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "malformedSyntax", toolName: nil)
        let response = try error.response(
            from: request(path: "/v1/chat/completions"), context: context())
        let body = try await envelope(response)
        #expect(body["tool"] == nil, "the envelope spelled a tool slot: \(body)")
        #expect(body["reason"] as? String == "malformedSyntax")
    }

    @Test("the Anthropic face keeps the same fact inside its own envelope")
    func anthropicFaceKeepsTheFact() async throws {
        let error = AppError.toolCallRetryExhausted(
            attempts: 3, reason: "incomplete_output", toolName: "echo")
        let response = try error.response(from: request(path: "/v1/messages"), context: context())
        #expect(response.status == .badRequest)
        let body = try await envelope(response)
        #expect(body["error_code"] as? String == "tool_call_retry_exhausted")
        #expect(body["attempts"] as? Int == 3)
        #expect(body["code"] == nil, "Anthropic's error object is {type,message}: \(body)")
    }

    @Test("the throw site names the error — the raw rejection does not ride to the wire")
    func throwSiteNamesTheRefusal() throws {
        let source = try String(
            contentsOf: exhaustionRoot().appendingPathComponent(
                "Sources/ocoreai/Engine/EngineInference.swift"),
            encoding: .utf8)
        guard let site = source.range(of: "StdToolCallRecovery.decide(attempt:") else {
            Issue.record("the decide site is gone — the scan's premise died with it")
            return
        }
        let slice = String(source[site.lowerBound...].prefix(600))
        #expect(
            slice.contains("AppError.toolCallRetryExhausted("),
            "the abort branch no longer throws the named refusal")
        #expect(
            !slice.contains("throw rejection"),
            "the abort branch propagates the raw rejection again — the bare-500 shape is back")
    }

    @Test("the never-thrown placeholder stays retired")
    func placeholderStaysRetired() throws {
        let sources = exhaustionRoot().appendingPathComponent("Sources/ocoreai")
        var fileCount = 0
        var hits: [String] = []
        guard
            let enumerator = FileManager.default.enumerator(
                at: sources, includingPropertiesForKeys: nil)
        else {
            Issue.record("the Sources tree could not be enumerated")
            return
        }
        for case let file as URL in enumerator {
            guard file.pathExtension == "swift" else { continue }
            fileCount += 1
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if text.contains("toolCallFailed") {
                hits.append(file.lastPathComponent)
            }
        }
        #expect(fileCount > 100, "the sweep read \(fileCount) files — it did not run")
        #expect(hits.isEmpty, "the retired placeholder is back: \(hits)")
    }
}
