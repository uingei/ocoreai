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
        private var finished = false
        private var parked: [CheckedContinuation<Void, Never>] = []

        func noteCaller() { notedCallers += 1 }
        var callerCount: Int { notedCallers }
        var attemptCount: Int { attempts }
        func noteFinished() { finished = true }
        var isFinished: Bool { finished }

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

    @Test(
        "semantic shutdown drains an accepted index and rejects new work", .timeLimit(.minutes(1)))
    func semanticShutdownDrainsBackgroundIndex() async throws {
        let ledger = LoadLedger()
        let service = EmbeddingService(loadAttemptOverride: {
            let attempt = await ledger.beginAttempt()
            throw EmbeddingService.EmbeddingError.modelLoadFailed("attempt \(attempt)")
        })
        let store = SQLiteStore(path: NSTemporaryDirectory() + "/ocoreai-semantic-lifecycle.sqlite")
        let search = SemanticSearch(store: store, embeddingService: service)
        defer { Task { await ledger.release() } }

        let indexTask = await search.indexMessagesInBackground([(id: 1, text: "hello")])
        #expect(indexTask != nil)
        while await ledger.attemptCount < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }

        let shutdownTask = Task {
            await search.shutdown()
            await ledger.noteFinished()
        }
        try await Task.sleep(for: .milliseconds(50))
        let finishedBeforeRelease = await ledger.isFinished
        #expect(!finishedBeforeRelease, "shutdown returned before the accepted load finished")

        await ledger.release()
        await shutdownTask.value
        let finishedAfterRelease = await ledger.isFinished
        #expect(finishedAfterRelease)
        if let indexTask { await indexTask.value }
        let rejectedAfterShutdown = await search.indexMessagesInBackground([(id: 2, text: "later")])
        #expect(rejectedAfterShutdown == nil)
        await store.close()
    }
}

/// The post-turn index is one batched call per turn, not one task per message.
///
/// Measured 12-23: `persistConversation` started a `Task` for every added message, and a first
/// turn's additions are the whole client history — one eight-message turn produced five added
/// rows, so five callers raced one embedder load (that half is now coalesced in
/// `EmbeddingService.ensureContainer`) and then paid five forwards where one batch would do.
/// The batch seam already existed; this pins that the cold path is its consumer.
///
/// Scope, stated so it is not over-read: these are wiring scans. They catch the regression that
/// matters — a per-row embed coming back, or the collection collapsing to one append — and they
/// floor their own premises. They do **not** prove a batch produces correct vectors; that half is
/// the live run (`serve` + one turn + the row count with `embed_vector` set), recorded in
/// `docs/agent/open-items.md` against this change.
@Suite("Post-turn indexing is one batched call")
struct PostTurnIndexBatchingTests {

    private func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test("the handler collects the turn's rows and indexes them once")
    func handlerIndexesOncePerTurn() throws {
        let code = trustCodeOnly(
            try trustSource("Sources/ocoreai/Handlers/ChatHandler.swift"))
        // Premise first: the scan is about the hop it names, and a moved hop fails here rather
        // than passing with zero hits.
        #expect(code.contains("func persistConversation("), "the persistence hop moved")
        // The retired per-row shape stays retired.
        #expect(!code.contains("embedMessage("), "the per-row embedding path came back")
        // One indexing call, and the rows are collected on the way: one append inside the row
        // loop plus one for the assistant reply.
        #expect(
            count("indexMessagesInBackground(", in: code) == 1,
            "indexing is no longer one owned background call per turn")
        #expect(!code.contains("Task { await ss.indexMessages("), "unowned index task came back")
        #expect(
            count("pending.append(", in: code) == 2,
            "expected the row-loop append and the assistant-row append")
    }

    @Test("non-stream persistence is owned by the request, not a detached task")
    func nonStreamPersistenceIsNotDetached() throws {
        let code = trustCodeOnly(
            try trustSource("Sources/ocoreai/Handlers/ChatHandler.swift"))
        #expect(code.contains("func persistConversation("), "the persistence hop moved")
        #expect(code.contains("await persistConversation("), "the persistence call is missing")
        #expect(
            code.range(
                of: #"Task\s*\{\s*await persistConversation\("#,
                options: .regularExpression) == nil,
            "non-stream persistence must not outlive the request")
    }

    @Test("the batch rides the seam the wire already uses, once")
    func batchRidesTheExistingSeam() throws {
        let code = trustCodeOnly(
            try trustSource("Sources/ocoreai/SQLite/SemanticSearch.swift"))
        #expect(code.contains("func indexMessages("), "the batch entry point moved")
        // Exactly one batch call for the whole turn. `embedTextsDetailed` is the wire's route and
        // `embedText(` belongs to the query path in `search`, so neither may appear here twice or
        // stand in for the batch.
        #expect(count("embeddingService.embedTexts(", in: code) == 1)
        #expect(
            !code.contains("embeddingService.embedTextsDetailed(")
                || code.contains("func embedTextsDetailed("))
    }
}
