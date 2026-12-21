// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// SSEHelpers.swift. Shared SSE yield utilities
///
/// Eliminates the repeat pattern: JSONEncoder().encode → String → Data → ByteBuffer → yield
/// that appeared 5+ times across ChatHandler and AnthropicMessagesHandler.

import Foundation
import HTTPTypes
import Hummingbird

// MARK: - SSE Wire Contract

/// OpenAI-compatible SSE stream terminator. The **single source of truth**.
///
/// Emitters (ChatHandler, CompletionsHandler) and consumers (swift-huggingface
/// `HTTPClient.swift` trims and compares `== SSE.doneMarker`) all depend on this
/// exact string. Case is part of the contract: consumers compare **case-sensitively**
/// (`swift-huggingface` does `eventData == "[DONE]"`), so a lowercase variant would
/// silently hang or misparse any upstream client. Defined once and referenced
/// everywhere. Never re-type the literal at an emission site.
enum SSE {
    /// The exact terminator token yielded as the final raw SSE event.
    static let doneMarker = "[DONE]"
    /// Rendered `data: …` frame (double-newline SSE terminator) for the stream close.
    static let doneFrame = "data: \(SSE.doneMarker)\n\n"
}

// MARK: - SSE Yield Helpers

/// Encode and yield an SSE chunk with an ``Encodable`` payload.
///
/// Wraps the JSON in `data: ...` prefix and double newline per SSE spec.
/// Returns `false` if encoding failed silently.
///
/// - Parameters:
///   - value: Any Encodable chat chunk DTO
///   - continuation: The async stream continuation to yield to
@Sendable
func yieldSSE(
    _ value: some Encodable,
    to continuation: AsyncStream<ByteBuffer>.Continuation,
) -> Bool {
    guard let jsonData = try? JSONEncoder().encode(value) else { return false }
    let jsonStr = String(decoding: jsonData, as: UTF8.self)
    let payload = "data: \(jsonStr)\n\n"
    guard let data = payload.data(using: .utf8) else { return false }
    continuation.yield(ByteBuffer(data: data))
    return true
}

/// Yield a raw text SSE event (for the `[DONE]` terminator marker,
/// plain diagnostic strings, etc.)
///
/// - Parameters:
///   - text: Raw text to emit
///   - continuation: The async stream continuation to yield to
@Sendable
func yieldSSERaw(
    _ text: String,
    to continuation: AsyncStream<ByteBuffer>.Continuation,
) {
    if let data = "data: \(text)\n\n".data(using: .utf8) {
        continuation.yield(ByteBuffer(data: data))
    }
}

/// A failure frame on an OpenAI-compatible stream, then that stream's terminator.
///
/// The `data:` field of this endpoint is JSON: vllm serializes an `ErrorResponse` into the
/// frame (`vllm/entrypoints/openai/chat_completion/serving.py:455-464`) and sglang
/// `json.dumps`es the same envelope
/// (`sglang/python/sglang/srt/entrypoints/openai/serving_base.py:261-275`). A bracketed
/// plain-text marker is not parseable — measured 12-22, openai-python 2.48.0 raised
/// `JSONDecodeError` on `data: [diagnostic: budget_truncated]` and lost the turn. The frame
/// carries the object the non-stream face answers with, off the one builder
/// (``AppError/wireErrorObject()``), so a canonical client surfaces the cause as its
/// own typed error. Nothing follows the frame: a terminal chunk after a failure would settle
/// the turn as `finish_reason:"stop"`, and both references end the stream where it failed.
///
/// An envelope that will not serialize yields nothing at all, and the caller's `finish()`
/// closes the stream. `[DONE]` on its own would announce a turn that failed as a turn that
/// ended; a closed stream with no frame says only what is known.
@Sendable
func yieldSSEError(
    _ error: AppError,
    to continuation: AsyncStream<ByteBuffer>.Continuation,
) {
    guard
        let data = try? JSONSerialization.data(
            withJSONObject: error.wireErrorFrameBody(), options: []),
        let jsonStr = String(data: data, encoding: .utf8)
    else { return }
    yieldSSERaw(jsonStr, to: continuation)
    yieldSSERaw(SSE.doneMarker, to: continuation)
}

// MARK: - SSE Headers

/// Standard SSE response headers applied to streaming endpoints.
var SSEHeaders: HTTPFields {
    var h: HTTPFields = [:]
    h[.contentType] = "text/event-stream"
    h[.cacheControl] = "no-cache"
    if let connectionName = HTTPField.Name("Connection") {
        h[connectionName] = "keep-alive"
    }
    if let accelName = HTTPField.Name("X-Accel-Buffering") {
        h[accelName] = "no"
    }
    return h
}
