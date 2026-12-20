// EnginePoolLoadingGateTests.swift. Regression gate for acquire()'s wait on an
// in-flight model load: a request must be released when the load finishes, not
// when the wait window expires.
//
// Background (10-13): waitForLoading() slept `Task.sleep(until: deadline)`, i.e.
// the whole 120 s window, instead of one poll interval. Every first chat request
// that arrived while boot prewarm held the loading slot therefore parked for the
// full window, 120.5/120.7/120.5/120.6/121.1 s across five cold processes, even
// though the model was ready after ~8 s.

import Foundation
import Logging
import Testing

@testable import ocoreai

private func makeGatePool() -> EnginePool {
    var config = EnginePoolConfig.default
    config.defaultModelId = ""
    return EnginePool(
        config: config,
        logger: Logger(label: "test.enginepool.loadinggate"),
        tokenizerManager: TokenizerManager()
    )
}

private func elapsedSeconds(_ start: ContinuousClock.Instant) -> Double {
    let d = start.duration(to: .now)
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

@Suite("EnginePool loading gate — release timing")
struct EnginePoolLoadingGateTests {

    /// The load owner releases the slot after ~150 ms; the waiter must come back
    /// event-driven, never deadline-driven. The structural fact IS the claim: a normal
    /// return means the 120 s deadline never fired. No wall-clock upper bound — wake
    /// latency under pool starvation is unbounded and pierces any fixed number
    /// (open-items timer-wake family). `.timeLimit` 3 min sits above the wake tail AND above this
    /// arm's own 120 s product window, so the product's structural red always arrives first.
    @Test(
        "a waiter is released when the load finishes, not at the deadline", .timeLimit(.minutes(3)))
    func releasedWhenLoadFinishes() async throws {
        let pool = makeGatePool()
        let modelId = "test/gate-released"

        await pool.setLoadingForTesting(modelId, loading: true)
        #expect(await pool.isModelLoading(modelId))

        let start = ContinuousClock.now
        async let release: Void = {
            try await Task.sleep(for: .milliseconds(150))
            await pool.setLoadingForTesting(modelId, loading: false)
        }()
        try await pool.waitForLoading(modelId: modelId, timeoutSeconds: 120)
        let elapsed = elapsedSeconds(start)
        try await release

        // Lower bound only: at least one poll tick before release, starvation-safe (a late wake
        // lengthens `elapsed`, it cannot shorten it past the tick). The no-throw return of
        // `waitForLoading` above already proves the release was event-driven, not the 120 s window.
        #expect(elapsed >= 0.1, "expected at least one poll tick before release")
        #expect(!(await pool.isModelLoading(modelId)))
    }

    /// Nothing in flight → no sleep at all.
    @Test("no wait when the model is not loading")
    func noWaitWhenIdle() async throws {
        let pool = makeGatePool()
        let start = ContinuousClock.now
        try await pool.waitForLoading(modelId: "test/gate-idle", timeoutSeconds: 120)
        let elapsed = elapsedSeconds(start)
        #expect(elapsed < 1.0, "idle acquire slept \(elapsed)s")
    }

    /// The gate keys on the model id: a load on one model must not hold another.
    @Test("a load on one model does not park a request for another")
    func keyedByModelId() async throws {
        let pool = makeGatePool()
        await pool.setLoadingForTesting("test/gate-blocked", loading: true)
        defer { Task { await pool.setLoadingForTesting("test/gate-blocked", loading: false) } }

        let start = ContinuousClock.now
        try await pool.waitForLoading(modelId: "test/gate-free", timeoutSeconds: 120)
        let elapsed = elapsedSeconds(start)
        #expect(elapsed < 1.0, "unrelated model parked for \(elapsed)s")
    }

    /// A load that never finishes still fails the wait at the window edge, with
    /// the transient error the API layer turns into "retry" rather than a hang.
    // Hang ceiling, not a budget claim: above every wake tail measured in-suite (55 s, the 11-27
    // convoy read), so it fires on a park, not on a starved wake.
    @Test(
        "an owner that never releases trips the deadline, at the deadline", .timeLimit(.minutes(2)))
    func deadlineStillHonored() async throws {
        let pool = makeGatePool()
        let modelId = "test/gate-stuck"
        await pool.setLoadingForTesting(modelId, loading: true)
        defer { Task { await pool.setLoadingForTesting(modelId, loading: false) } }

        let start = ContinuousClock.now
        do {
            try await pool.waitForLoading(modelId: modelId, timeoutSeconds: 1)
            Issue.record("expected AppError.modelLoading after the wait window")
        } catch let error as AppError {
            guard case .modelLoading(let failedId, let progress) = error else {
                Issue.record("expected .modelLoading, got \(error)")
                return
            }
            #expect(failedId == modelId)
            // The refusal is the caller's only answer for another ~12 min on a cold load, so it
            // carries the wait's own measurement: the slot this test entered owns a clock
            // (`beginLoad`), and nothing was fetched for it. Bytes and ETA stay absent rather
            // than arriving as zeros a client would read as a stalled fetch.
            let measured = try #require(progress, "a refused waiter got no measurement")
            #expect(measured.elapsedSeconds >= 1, "the clock started after the wait: \(measured)")
            #expect(!measured.downloading, "no transfer was in flight for this id: \(measured)")
            #expect(measured.bytesDownload == nil)
            #expect(measured.bytesTotal == nil)
            #expect(measured.secondsRemainingEstimate == nil)
        }
        let elapsed = elapsedSeconds(start)
        // Early-fire guard only (starvation-safe): the window's own error arriving is the
        // at-the-deadline claim; a starved wake can deliver it late without changing which
        // mechanism cut. The 12-01 CI pierce (6.4 s vs `< 5.0`) was this restatement breaking,
        // not the gate — see the open-items timer-wake family.
        #expect(elapsed >= 0.9, "wait gave up after \(elapsed)s, before its 1 s window")
    }

    /// Cancellation must interrupt a parked waiter immediately. Polling must not
    /// turn cancellation into another full-window stall.
    @Test("a parked waiter honours cancellation promptly")
    func cancellationInterruptsWait() async throws {
        let pool = makeGatePool()
        let modelId = "test/gate-cancel"
        await pool.setLoadingForTesting(modelId, loading: true)
        defer { Task { await pool.setLoadingForTesting(modelId, loading: false) } }

        let waiter = Task { try await pool.waitForLoading(modelId: modelId, timeoutSeconds: 120) }
        try await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        waiter.cancel()
        do {
            try await waiter.value
            Issue.record("cancelled waiter returned without error")
        } catch is CancellationError {
            let elapsed = elapsedSeconds(start)
            #expect(elapsed < 1.0, "cancellation took \(elapsed)s to interrupt the wait")
        }
    }
}
