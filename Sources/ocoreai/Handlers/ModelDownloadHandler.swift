// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ModelDownloadHandler.swift. SSE handler for ``POST /v1/models/download``
///
/// Streams download progress as SSE events:
/// - "progress" with percentage, bytes, eta
/// - "completed" with cache path
/// - "error" with error message

import Foundation
import HTTPTypes
import HuggingFace
import Hummingbird
import Logging
import MLXHuggingFace
import MLXLLM
import MLXLMCommon

// MARK: - Helpers

private func encodeEvent(_ event: DownloadSSEEvent) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(event)
    guard let json = String(data: data, encoding: .utf8) else {
        return "[]"
    }
    return "data: \(json)\n\n"
}

// MARK: - Handler

/// Handle POST /v1/models/download
func modelDownloadHandler(
    request: DownloadModelRequest,
    hfToken: String?,
    msToken: String?,
    logger: Logger,
) async throws -> Response {
    try request.validate()

    let provider = request.effectiveProvider
    let downloadId = "\(provider):\(request.model)"

    let responseHeaders = SSEHeaders

    // A dry-run answers the same question the pre-flight guard blocks on and fetches nothing,
    // so a client can size a multi-GB download before committing to it. It rides the route's
    // own SSE contract with one `plan` event and no `completed` -- nothing was completed.
    if request.dryRun {
        return Response(
            status: .ok,
            headers: responseHeaders,
            body: .init { writer in
                let frame: String
                do {
                    let planned = try await planDownload(
                        model: request.model, provider: provider, revision: request.revision,
                        useLatest: request.useLatest, msToken: msToken, logger: logger)
                    frame = try encodeEvent(.plan(downloadId, plan: planned))
                } catch {
                    frame =
                        (try? encodeEvent(
                            .error(downloadId, message: error.localizedDescription))) ?? "[]"
                }
                if let bytes = frame.data(using: .utf8) {
                    try? await writer.write(.init(data: bytes))
                }
                try? await writer.finish(nil)
            })
    }

    return Response(
        status: .ok,
        headers: responseHeaders,
        body: .init { writer in
            // AsyncStream channel decouples download producer from SSE writer. Avoids
            // capturing non-Sendable `writer` in a Task/Sendable closure.
            // Bounded buffer prevents unbounded memory growth if the client
            // disconnects during a long download.
            let (events, eventCont) = AsyncStream<DownloadSSEEvent>.makeStream(
                bufferingPolicy: .bufferingOldest(64),
            )

            let downloadTask = Task {
                do {
                    let cacheDir = try await doDownload(
                        downloadId: downloadId,
                        modelId: request.model,
                        provider: provider,
                        revision: request.revision,
                        useLatest: request.useLatest,
                        hfToken: hfToken,
                        msToken: msToken,
                        logger: logger,
                        emit: { event in eventCont.yield(event) },
                    )
                    eventCont.yield(.completed(downloadId, cacheDir: cacheDir))
                } catch {
                    eventCont.yield(.error(downloadId, message: error.localizedDescription))
                }
                eventCont.finish()
            }

            defer {
                // Cancel the download task if the client disconnects or the
                // SSE writer loop exits. Prevents orphaned downloads running
                // after the HTTP response is gone.
                downloadTask.cancel()
            }

            for await event in events {
                do {
                    let line = try encodeEvent(event)
                    guard let lineData = line.data(using: .utf8) else { break }
                    try await writer.write(.init(data: lineData))
                } catch {
                    // Client disconnected or encoding failed. Stop streaming
                    logger.warning("SSE write failed: \(error)")
                    break
                }
            }
            // Terminate the chunked response (.end). The protocol requires it; without it a keep-alive client never sees the stream end.
            try? await writer.finish(nil)
        },
    )
}

// MARK: - Dry Run

/// The plan for either provider, read off the same assemblies the real download uses.
private func planDownload(
    model: String,
    provider: String,
    revision: String?,
    useLatest: Bool,
    msToken: String?,
    logger: Logger
) async throws -> DownloadPlan {
    logger.info("Planning download (no bytes fetched)", metadata: ["model": .string(model)])
    switch provider {
    case "hf":
        return try await ReadyHubDownloader(
            hub: ModelStore.readyHubClient(), flatRoot: ModelStore.root
        ).plan(
            id: model, revision: revision, useLatest: useLatest,
            matching: ModelStore.modelDownloadPatterns)
    case "mscope":
        return try await ModelScopeDownloader(token: msToken).plan(
            id: model, revision: revision, matching: ModelStore.modelDownloadPatterns,
            useLatest: useLatest)
    default: throw AppError.invalidRequest("Unknown provider: \(provider)")
    }
}

// MARK: - Download Dispatch

/// Actually run the download, emitting SSE progress events.
///
/// Acquires a global download concurrency slot before starting. Prevents
/// API path from bypassing UI path's concurrency limits. Releases the slot
/// on both success and failure.
private func doDownload(
    downloadId: String,
    modelId: String,
    provider: String,
    revision: String?,
    useLatest: Bool,
    hfToken: String?,
    msToken: String?,
    logger: Logger,
    emit: @Sendable @escaping (DownloadSSEEvent) -> Void,
) async throws -> String {
    // Extract bare repoId for semaphore key
    let bareId = modelId

    // Acquire concurrency slot. Waits if all slots are busy
    let shouldProceed = await DownloadSemaphore.shared.acquireOrWait(for: bareId)
    guard shouldProceed else {
        throw AppError.invalidRequest(
            "Model \(modelId) is already being downloaded by another request")
    }
    defer {
        // Release slot on all exit paths (return, throw, cancel)
        DownloadSemaphore.shared.release(for: bareId)
    }

    switch provider {
    case "hf":
        return try await downloadFromHF(
            downloadId: downloadId, modelId: modelId, revision: revision,
            useLatest: useLatest, hfToken: hfToken, logger: logger, emit: emit,
        )
    case "mscope":
        return try await downloadFromMscope(
            downloadId: downloadId, modelId: modelId, revision: revision,
            useLatest: useLatest, msToken: msToken, logger: logger, emit: emit,
        )
    default: throw AppError.invalidRequest("Unknown provider: \(provider)")
    }
}

// MARK: - HF Download

private func downloadFromHF(
    downloadId: String,
    modelId: String,
    revision: String?,
    useLatest: Bool,
    hfToken _: String?,
    logger: Logger,
    emit: @Sendable @escaping (DownloadSSEEvent) -> Void,
) async throws -> String {
    // M7: the ready-model catalog. Ready downloader (same contract as #hubDownloader(),
    // pinned to ModelStore.hubRoot so the registry stays the single source).
    // Auth auto-detection (HF_TOKEN / keychain) is unchanged: HubClient
    // resolves credentials the same way it did under the default cache.
    let downloader = ReadyHubDownloader(
        hub: ModelStore.readyHubClient(), flatRoot: ModelStore.root)
    logger.info(
        "Fetching from HuggingFace (local-cache hit possible)",
        metadata: ["model": .string(modelId)])

    let result: URL
    result = try await downloader.download(
        id: modelId,
        revision: revision,
        matching: ModelStore.modelDownloadPatterns,
        useLatest: useLatest,
        progressHandler: { progress in
            let pct = Int(progress.fractionCompleted * 100)
            let eta = progress.estimatedTimeRemaining ?? 0
            emit(
                .progress(
                    downloadId,
                    percentage: min(pct, 99),
                    totalBytes: progress.totalUnitCount,
                    transferredBytes: progress.completedUnitCount,
                    eta: Int64(eta),
                ))
        },
    )
    return result.path(percentEncoded: false)
}

// MARK: - ModelScope Download

private func downloadFromMscope(
    downloadId: String,
    modelId: String,
    revision: String?,
    useLatest: Bool,
    msToken: String?,
    logger: Logger,
    emit: @Sendable @escaping (DownloadSSEEvent) -> Void,
) async throws -> String {
    let downloader = ModelScopeDownloader(token: msToken)
    logger.info(
        "Fetching from ModelScope (local-cache hit possible)", metadata: ["model": .string(modelId)]
    )

    let result: URL
    result = try await downloader.download(
        id: modelId,
        revision: revision,
        matching: ModelStore.modelDownloadPatterns,
        useLatest: useLatest,
        progressHandler: { progress in
            let pct = Int(progress.fractionCompleted * 100)
            let eta = progress.estimatedTimeRemaining ?? 0
            emit(
                .progress(
                    downloadId,
                    percentage: min(pct, 99),
                    totalBytes: progress.totalUnitCount,
                    transferredBytes: progress.completedUnitCount,
                    eta: Int64(eta),
                ))
        },
    )
    return result.path(percentEncoded: false)
}
