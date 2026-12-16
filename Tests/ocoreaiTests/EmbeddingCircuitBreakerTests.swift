import Foundation
import Testing

@testable import ocoreai

/// Circuit-breaker predicate for the embedding cold-load path.
///
/// Live evidence 10-06: huggingface.co unreachable while the app was in use
/// → every chat message re-ran the full two-candidate download timeout
/// (~6s/message, warning storm every ~3s for hours). The fix is a
/// fail-fast cooldown in `EmbeddingService.ensureContainer()`; the
/// throttle *predicate* is pure and pinned here without needing network.
@Suite("EmbeddingService load circuit breaker")
struct EmbeddingCircuitBreakerTests {

    @Test("no failure recorded → never throttled")
    func noFailureNeverThrottled() {
        #expect(
            !EmbeddingService.shouldThrottleLoad(
                lastFailure: nil, now: Date(), cooldown: 300))
    }

    @Test("failure inside cooldown → throttled (exact boundaries)")
    func insideCooldownThrottled() {
        let failure = Date(timeIntervalSince1970: 1_000)
        // 1s before failure+cooldown window still open
        #expect(
            EmbeddingService.shouldThrottleLoad(
                lastFailure: failure,
                now: Date(timeIntervalSince1970: 1_299), cooldown: 300))
        // exactly at window close → probe allowed again (self-healing)
        #expect(
            !EmbeddingService.shouldThrottleLoad(
                lastFailure: failure,
                now: Date(timeIntervalSince1970: 1_300), cooldown: 300))
    }

    @Test("failure past cooldown → probe allowed")
    func pastCooldownAllowsProbe() {
        let failure = Date(timeIntervalSince1970: 1_000)
        #expect(
            !EmbeddingService.shouldThrottleLoad(
                lastFailure: failure,
                now: Date(timeIntervalSince1970: 1_301), cooldown: 300))
    }

    @Test("configured window is 300s (5 min)")
    func cooldownWindowValue() {
        #expect(EmbeddingService.reloadCooldown == 300)
    }

    @Test("throttled error message carries remaining seconds")
    func throttledErrorMessage() {
        let err = EmbeddingService.EmbeddingError.loadingThrottled(remaining: 42)
        #expect(err.errorDescription?.contains("42") == true)
    }
}

/// Path lookup without fixed hops: a scan that read nothing reads like a passing one.
private func trustSource(_ relative: String) throws -> String {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0 ..< 8 {
        let candidate = dir.appendingPathComponent(relative)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return try String(contentsOf: candidate, encoding: .utf8)
        }
        let parent = dir.deletingLastPathComponent()
        if parent.path == dir.path { break }
        dir = parent
    }
    struct MissingSource: Error { let path: String }
    throw MissingSource(path: "\(dir.path)/\(relative)")
}

/// Prose must not satisfy a wiring scan: comment lines are stripped before counting.
private func trustCodeOnly(_ text: String) -> String {
    text.components(separatedBy: "\n")
        .filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("//") && !t.hasPrefix("*") && !t.hasPrefix("/*")
        }
        .joined(separator: "\n")
}

/// The embedder's local-weights resolution has ONE home: the inventory's own
/// `MLXModelLoader.readyWeightsDir` (weights-probed at every store) feeds the
/// load ladder, the `ready` state and the context length. Measured 12-17:
/// three ad-hoc HF-cache readings diverged from each other and from the load
/// — a metadata-only snapshot (refs + config + tokenizer, zero weight files)
/// was trusted as `ready`, a complete MS-store copy was invisible to the
/// loader, and retrieve said `download_required` while the list and the load
/// served the store copy.
@Suite("Embedder weights resolution")
struct EmbedderWeightsResolutionTests {

    @Test("the load ladder, the state and the context length read the one resolver")
    func embedderResolvesThroughStoreResolver() throws {
        let src = try trustSource("Sources/ocoreai/Engine/MLXBridge.swift")
        let code = trustCodeOnly(src)
        // Rung 0 of the load ladder.
        #expect(
            code.contains("MLXModelLoader.readyWeightsDir(for: config.name)"),
            "the embedder load ladder must resolve through the store resolver")
        // The canonical state and context-length answers both read it.
        let canonical =
            code.components(
                separatedBy: "MLXModelLoader.readyWeightsDir(for: canonicalModelId)"
            ).count - 1
        #expect(
            canonical >= 2,
            "isLocallyCached + canonicalContextLength must both read the resolver, found \(canonical)"
        )
        // The ad-hoc HF-cache shapes stay retired.
        #expect(!code.contains("cachedSnapshotDir("), "cachedSnapshotDir is retired")
        #expect(!code.contains("canonicalSnapshotDir"), "canonicalSnapshotDir is retired")
        #expect(!code.contains("refs/main"), "no ad-hoc refs/main resolution remains in MLXBridge")
    }
}
