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

/// An actor releases its isolation at every `await`, so `ensureContainer`'s
/// `if let container { return container }` is not a latch on its own: every caller that
/// arrived before the first assignment landed started a load of its own. Measured 12-23
/// against a live turn — one persisted turn's first index started five 350M embedder
/// loads at once, and four containers were dropped un-released.
///
/// Driven without weights: `EmbedderModelContainer` cannot be built without real tensors,
/// so `loadAttemptOverride` replaces the whole attempt and the attempt count is the
/// observation. Each caller is answered by the attempt that served it, so the answers
/// name the attempts their group saw — a caller that started a second load says so itself
/// instead of being counted as a join.
@Suite("EmbeddingService coalesces concurrent loads")
struct EmbeddingLoadCoalescingTests {

    /// How many callers race one in-flight attempt. Chosen so a latch that only ever
    /// coalesces two of them still reddens.
    private static let callers = 20

    /// The hold that makes the race a sequence: while it is closed no attempt can finish,
    /// so `inFlight` stays set and every caller that enters joins attempt 1.
    private static let holdGraceNanos: UInt64 = 300_000_000

    private actor LoadLedger {
        private var attempts = 0
        private var notedCallers = 0
        private var parked: [CheckedContinuation<Void, Never>] = []

        func noteCaller() { notedCallers += 1 }
        var callerCount: Int { notedCallers }
        var attemptCount: Int { attempts }

        /// Enters an attempt and parks it until `release`. Every attempt parks, including
        /// the ones a broken latch would have started, so a regression reddens the counts
        /// instead of hanging the suite.
        func beginAttempt() async -> Int {
            attempts += 1
            await withCheckedContinuation { parked.append($0) }
            return attempts
        }

        func release() {
            let waiting = parked
            parked = []
            for continuation in waiting { continuation.resume() }
        }
    }

    @Test("callers arriving during a load join it, and exactly one attempt runs")
    func concurrentCallersJoinOneAttempt() async throws {
        let ledger = LoadLedger()
        let service = EmbeddingService(loadAttemptOverride: {
            let attempt = await ledger.beginAttempt()
            throw EmbeddingService.EmbeddingError.modelLoadFailed("attempt \(attempt)")
        })

        var callers: [Task<String, Never>] = []
        for _ in 0 ..< Self.callers {
            callers.append(
                Task {
                    await ledger.noteCaller()
                    do {
                        _ = try await service.embedText("semantic index row")
                        return "answered"  // unreachable: every attempt throws
                    } catch let error as EmbeddingService.EmbeddingError {
                        if case .modelLoadFailed(let message) = error { return message }
                        return error.errorDescription ?? "unnamed"
                    } catch {
                        return "unexpected:\(error)"
                    }
                })
        }

        // Every caller has started. The grace period is a timing assumption and is named
        // as one: it cannot make this pass quietly, because a caller that had not reached
        // the actor by then starts attempt 2 and answers "attempt 2" — a false red, never
        // a false green.
        while await ledger.callerCount < Self.callers {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try await Task.sleep(nanoseconds: Self.holdGraceNanos)
        await ledger.release()

        var answers: [String] = []
        for caller in callers { answers.append(await caller.value) }
        let attempts = await ledger.attemptCount
        #expect(answers.allSatisfy { $0 == "attempt 1" }, "answers: \(answers)")
        #expect(attempts == 1, "attempts started: \(attempts)")
    }
}
