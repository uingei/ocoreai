// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// AppError.modelUnsupported contract tests. A checkpoint whose `model_type` the upstream
/// factory refuses is permanent: the identical refusal repeats on every retry. Measured 12-09
/// with a live external harness (openclaw on this host) requesting an MTP drafter-only
/// checkpoint as a chat target: the refusal (`Unsupported model type: qwen3_5_mtp`,
/// `ModelFactoryError.unsupportedModelType` in the pinned mlx-swift-lm) fell through the
/// handler catch-alls to 503 "Engine unavailable" — a retry code — and openclaw repeated the
/// load 8 times before surfacing "temporarily overloaded". Same family as the structural-404
/// guard (`structurallyUnresolvableModelId`): a permanent client error must not wear a
/// transient status. These arms gate the typed case, its envelope, the classifier, and the
/// GUI face; the live loop is scripts/probes/66-model-unsupported.sh.

import Foundation
import HTTPTypes
import Hummingbird
import Logging
import MLXLMCommon
import NIOCore
import NIOEmbedded
import Testing

@testable import ocoreai

/// Same collector as `AppErrorToolCallExhaustionTests`: `ResponseBody.write` consumes the
/// writer as an existential copy, so a struct copy would strand the bytes inside the copy.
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
        source: .init(
            channel: EmbeddedChannel(), logger: Logger(label: "test.apperror.unsupported"))
    )
}

private func envelope(_ response: Response) async throws -> [String: Any] {
    let collector = BodyCollector()
    try await response.body.write(collector)
    let text = collector.bytes.getString(at: 0, length: collector.bytes.readableBytes) ?? ""
    let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    return root?["error"] as? [String: Any] ?? [:]
}

private let refusal = AppError.modelUnsupported(
    modelId: "mlx-community/Qwen3.6-35B-A3B-MTP-4bit",
    reason: "Unsupported model type: qwen3_5_mtp")

@Suite("AppError.modelUnsupported — the permanent refusal must not wear a retry code")
struct ModelUnsupportedLoadTests {

    @Test("status: badRequest — re-sending the identical request fails identically")
    func statusIsBadRequest() {
        #expect(refusal.status == .badRequest, "got \(refusal.status)")
    }

    @Test("description names the model, the upstream's own words, and the exit")
    func descriptionCarriesCauseAndExit() {
        let text = refusal.description
        #expect(text.contains("mlx-community/Qwen3.6-35B-A3B-MTP-4bit"), "id missing: \(text)")
        #expect(
            text.contains("Unsupported model type: qwen3_5_mtp"),
            "the upstream's own sentence is the fact; missing: \(text)")
        #expect(text.contains("GET /v1/models"), "the exit is missing: \(text)")
    }

    @Test("envelope: model_unsupported + reason + param=model, OpenAI face")
    func envelopeCarriesTheCause() async throws {
        let response = try refusal.response(
            from: request(path: "/v1/chat/completions"), context: context())
        #expect(response.status == .badRequest)
        let body = try await envelope(response)
        #expect(body["error_code"] as? String == "model_unsupported")
        #expect(body["reason"] as? String == "Unsupported model type: qwen3_5_mtp")
        #expect(body["param"] as? String == "model")
        #expect(body["type"] as? String == "invalid_request_error")
        // The premise of this whole fix: nothing here may read as overloaded, which is
        // the code that bought 8 identical retries from a real harness on 12-09.
        #expect(body["code"] as? Int == 400)
    }

    @Test("classifier: only the factory's permanent refusals, nothing else")
    func classifierTypesOnlyPermanentRefusals() {
        let model = permanentModelTypeRefusal(
            ModelFactoryError.unsupportedModelType("qwen3_5_mtp"))
        #expect(model == "Unsupported model type: qwen3_5_mtp", "got \(model ?? "nil")")
        let processor = permanentModelTypeRefusal(
            ModelFactoryError.unsupportedProcessorType("some_processor"))
        #expect(
            processor?.contains("Unsupported processor type") == true, "got \(processor ?? "nil")")
        // A malformed or mid-download config can succeed on a re-fetch: it must keep
        // falling to the existing transient mapping, not be memoized as final.
        #expect(
            permanentModelTypeRefusal(ModelFactoryError.invalidConfiguration("missing key")) == nil)
        struct unrelatedError: Error {}
        #expect(permanentModelTypeRefusal(unrelatedError()) == nil)
    }

    /// The GUI face is the same fix on the app surface: "still loading" would promise a flip
    /// that never comes and Retry re-buys the identical refusal. One home for the mapping is
    /// `ChatState.failureFace` (see `ChatFailureFaceTests` for the other faces).
    @Test("the GUI face names the dead end and offers the Models page")
    func guiFaceNamesTheDeadEnd() {
        for locale in OCALocale.availableLocales {
            let face = ChatState.failureFace(for: refusal, locale: locale)
            #expect(face.message == StringKey.modelUnsupportedTitle.localized(for: locale))
            #expect(face.offersModels)
            #expect(
                face.message != StringKey.modelLoadingTitle.localized(for: locale),
                "a permanent refusal may not read as a wait: \(face.message)")
        }
    }
}
