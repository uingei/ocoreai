// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// AppError contract tests. New ``modelLoading`` case must stay distinct
/// from ``engineUnavailable`` so clients can tell transient-retry apart from
/// permanent-fail.

import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import NIOEmbedded
import Testing

@testable import ocoreai

// MARK: - AppError.modelLoading

@Suite("AppError.modelLoading — new case contract")
struct ModelErrorLoadingTests {

    /// A refusal from a path that owns no clock keeps the sentence it has always had, byte for
    /// byte: appending "(0s elapsed)" to a wait that measured nothing would be the surface
    /// claiming a number the engine never delivered.
    @Test("no measurement → the sentence is unchanged, with no invented numbers")
    func sentenceWithoutMeasurement() {
        #expect(
            AppError.modelLoading("org/repo", nil).description
                == "Model org/repo is still loading — retry when state == \"ready\"",
            "the bare refusal's wording is a client-visible constant")
    }

    @Test("a measurement extends the sentence instead of replacing it")
    func sentenceWithMeasurement() {
        let e = AppError.modelLoading(
            "org/repo",
            ModelLoadProgress(
                elapsedSeconds: 41, downloading: true, bytesDownload: 1_000, bytesTotal: 4_000,
                bytesPerSecond: 100, secondsRemainingEstimate: 30))
        #expect(
            e.description.hasPrefix("Model org/repo is still loading — retry"),
            "the retry guidance must survive the disclosure: \(e.description)")
        // The numbers arrive in the measurement type's own words, so a second publisher
        // cannot word the same wait differently.
        #expect(
            e.description.contains("41s elapsed, 1000 of 4000 B, 100 B/s, ~30s remaining"),
            "the disclosure did not reach the description: \(e.description)")
    }

    @Test("status: serviceUnavailable (503 → transient, not 500)")
    func statusIsServiceUnavailable() {
        let e = AppError.modelLoading("mlx-community/gemma-4-e2b-it-4bit", nil)
        #expect(e.status == .serviceUnavailable, "modelLoading must map to 503, got \(e.status)")
    }

    @Test("description: carries the model id + retry guidance")
    func descriptionContainsRetryGuidance() {
        let e = AppError.modelLoading("mlx-community/gemma-4-e2b-it-4bit", nil)
        #expect(
            e.description.contains("gemma-4-e2b-it-4bit"),
            "description must name the model: \(e.description)")
        #expect(
            e.description.contains("still loading"),
            "description must be explicit about loading: \(e.description)")
    }

    @Test("errorDescription mirrors description (JSON body uses it)")
    func jsonBodyUsesDescription() {
        let e = AppError.modelLoading("org/repo-4bit", nil)
        #expect(e.errorDescription == e.description, "JSON error body must carry the retry wording")
        #expect(
            e.errorDescription?.contains("retry") == true
                || e.errorDescription?.contains("state") == true)
    }

    @Test("distinct from engineUnavailable (500 semantics preserved on the other case)")
    func distinctFromEngineUnavailable() {
        let a = AppError.modelLoading("org/repo", nil)
        let b = AppError.engineUnavailable
        #expect(
            a.description != b.description,
            "new case must have its own message: \(a.description) vs \(b.description)")
        #expect(a.status == b.status, "both are 503 today — clients key off message + state field")
    }

    // MARK: - Retry-After — the header is the measurement or nothing (ruled 12-03)

    private static func request(path: String) -> Request {
        Request(
            head: HTTPRequest(method: .post, scheme: "http", authority: "127.0.0.1", path: path),
            body: .init(buffer: ByteBuffer()))
    }

    private static func context() -> OCoreAIContext {
        OCoreAIContext(
            source: .init(
                channel: EmbeddedChannel(), logger: Logger(label: "test.apperror.loading")))
    }

    /// The header and the body's `seconds_remaining_estimate` read the same field of the same
    /// measurement, so they cannot drift; the body spelling is pinned in
    /// `ModelLoadProgressHonestyTests` (the response body is write-only, unreadable here).
    @Test("a measured remaining estimate rides Retry-After")
    func measuredEstimateRidesRetryAfter() throws {
        let error = AppError.modelLoading(
            "org/repo",
            ModelLoadProgress(
                elapsedSeconds: 41, downloading: true, bytesDownload: 1_000, bytesTotal: 4_000,
                bytesPerSecond: 100, secondsRemainingEstimate: 30))
        let response = try error.response(
            from: Self.request(path: "/v1/chat/completions"), context: Self.context())
        #expect(response.status == .serviceUnavailable)
        #expect(
            response.headers[.retryAfter] == "30",
            "Retry-After was \(response.headers[.retryAfter] ?? "nil"), the estimate is 30")
    }

    @Test("a wait with no measured forward number omits the header rather than guessing a cadence")
    func unmeasuredWaitOmitsRetryAfter() throws {
        let bare = AppError.modelLoading("org/repo", nil)
        let bareResponse = try bare.response(
            from: Self.request(path: "/v1/chat/completions"), context: Self.context())
        #expect(bareResponse.headers[.retryAfter] == nil, "a bare refusal invented a cadence")

        // Weights on disk, no transfer in flight: the body still says what was measured, and
        // the header stays absent — mapping speed is not a number this type owns.
        let onDisk = AppError.modelLoading(
            "org/repo", ModelLoadProgress(elapsedSeconds: 9, downloading: false))
        let onDiskResponse = try onDisk.response(
            from: Self.request(path: "/v1/chat/completions"), context: Self.context())
        #expect(onDiskResponse.headers[.retryAfter] == nil)
    }
}
