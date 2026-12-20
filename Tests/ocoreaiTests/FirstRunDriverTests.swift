// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The first-run driver (P9 slice 2): every transition by exact value, with the
/// seams injected — no engine, no store, no disk, no wall clock. The ticker parks
/// on an injected sleep, so tests drive `tick()` / `retry()` / `settle()` and
/// assert settled state; the one scheduling bet (`startIsIdempotent`) uses a
/// MainActor yield, which is deterministic task ordering, not a timing bound.
/// Red samples: verifying a load the flow did not drive, kicking where the
/// resolver says wait, losing the way out of a failure, reading a cancel as a
/// defect, or claiming `.done` for a parked flow.

import Foundation
import Testing

@testable import ocoreai

@MainActor
struct FirstRunDriverTests {
    // MARK: Harness

    private final class SeamCalls {
        var kicks = 0
        var checks = 0
        var engineRetries = 0
    }

    private static func facts(
        cached: Bool = false, serving: Bool = false, download: Bool = false, load: Bool = false
    ) -> FirstRunFacts {
        FirstRunFacts(
            defaultModelCached: cached, defaultModelServing: serving,
            downloadActive: download, loadActive: load)
    }

    /// A driver with a scripted fact sequence (consumed in order; the last entry
    /// repeats) and recorded seam calls. The injected sleep parks any auto-started
    /// ticker after its first tick, so nothing races the test's own driving.
    private func makeDriver(
        _ script: [FirstRunFacts?],
        kick: @escaping @MainActor () async -> FirstRunDriver.KickOutcome = { .loaded },
        check: @escaping @MainActor () async -> FirstRunPhase = { .verified(answer: "READY") },
        trouble: @escaping @MainActor () -> (failed: Bool, cause: String?) = { (false, nil) },
        onRetryEngine: (@MainActor () async -> Void)? = nil,
        calls: SeamCalls = SeamCalls()
    ) -> (driver: FirstRunDriver, calls: SeamCalls) {
        let driver = FirstRunDriver()
        var step = 0
        driver.sleepNanos = { _ in try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
        driver.readFacts = {
            let next = script[min(step, script.count - 1)]
            step += 1
            return next
        }
        driver.kickLoad = {
            calls.kicks += 1
            return await kick()
        }
        driver.runCheck = {
            calls.checks += 1
            return await check()
        }
        driver.readEngineTrouble = { trouble() }
        driver.retryEngine = {
            calls.engineRetries += 1
            await onRetryEngine?()
        }
        return (driver, calls)
    }

    // MARK: - Decision ①: serving ends the question, verification only for the flow's own work

    @Test("a serving machine at boot ends the flow — no kick, no check, no friction")
    func bootServingEndsTheFlow() async {
        let (driver, calls) = makeDriver([Self.facts(serving: true)])
        await driver.tick()
        #expect(driver.phase == .done)
        #expect(calls.kicks == 0)
        #expect(calls.checks == 0)
        driver.confirmDownload()  // no-op outside .needsModel
        driver.finish()  // no-op outside .verified
        await driver.retry()  // no-op outside .failed
        #expect(driver.phase == .done)
    }

    @Test(
        "a prewarm load is watched, not driven — serving without the flow's hand is done, never verified"
    )
    func prewarmLoadIsWatchedNotDriven() async {
        let (driver, calls) =
            makeDriver([Self.facts(cached: true, load: true), Self.facts(serving: true)])
        await driver.tick()  // cached + loadActive → .loading, and no kick: someone else's load
        #expect(driver.phase == .loading)
        #expect(calls.kicks == 0)
        await driver.tick()  // serving arrives, flowDrove == false
        #expect(driver.phase == .done)
        #expect(calls.checks == 0)
    }

    // MARK: - The stranger's path: catalog → confirmation → the flow's own chain

    @Test("a stranger gets the catalog step and nothing downloads before confirmation")
    func strangerWaitsForConfirmation() async {
        let (driver, calls) = makeDriver([Self.facts()])
        await driver.tick()
        #expect(driver.phase == .needsModel)
        #expect(calls.kicks == 0)  // P12: download AFTER confirmation, never before
        await driver.settle()  // nothing in flight
        #expect(driver.phase == .needsModel)
    }

    @Test("confirmation drives the flow's own download, load and check — proof, then done")
    func confirmationDrivesTheWholeChain() async {
        let (driver, calls) = makeDriver([Self.facts(), Self.facts(serving: true)])
        await driver.tick()  // .needsModel
        driver.confirmDownload()
        driver.confirmDownload()  // a second tap while the kick is in flight is a no-op
        await driver.settle()
        #expect(calls.kicks == 1)
        await driver.tick()  // serving + flowDrove → the acceptance tail
        await driver.settle()
        #expect(calls.checks == 1)
        #expect(driver.phase == .verified(answer: "READY"))
        driver.finish()
        #expect(driver.phase == .done)
    }

    @Test("a cached-but-idle default is kicked by the driver — the resolver's rung")
    func cachedIdleKicksAndVerifies() async {
        let (driver, calls) =
            makeDriver([Self.facts(cached: true), Self.facts(serving: true)])
        await driver.tick()  // cached + idle → .loading and the auto-kick
        #expect(driver.phase == .loading)
        await driver.settle()  // kick .loaded — the recorded call happens inside the task
        #expect(calls.kicks == 1)
        await driver.tick()  // serving + flowDrove → check
        await driver.settle()
        #expect(driver.phase == .verified(answer: "READY"))
        #expect(calls.checks == 1)
    }

    /// The in-flight window is an order claim, not a latency bet (the timer-wake
    /// family's recipe): a bare `Task.yield()` let a fast runner finish the kick and
    /// clear the guard before the driving tick ran, and the driver then legitimately
    /// re-kicked — measured red on CI 12-21 (run 50651779968). The kick now parks on
    /// the gate, so the tick provably lands while it is in flight.
    private final class KickGate {
        var entered = false
        var released = false
    }

    @Test("a kick in flight is never re-kicked, even when facts flip to cached-idle under it")
    func kickInFlightIsNotReKicked() async {
        var factsNow = Self.facts()  // stranger: nothing on disk yet
        let gate = KickGate()
        let (driver, calls) = makeDriver(
            [Self.facts()],
            kick: {
                // The bytes land under the kick; the kick then suspends here until
                // the test releases it. Without the kickTask guard the guarded tick
                // below starts a second load (kicks == 2).
                factsNow = Self.facts(cached: true)
                gate.entered = true
                while !gate.released { await Task.yield() }
                return .failed("boom")
            })
        driver.readFacts = { factsNow }
        await driver.tick()  // .needsModel
        driver.confirmDownload()
        while !gate.entered { await Task.yield() }  // the kick is now in flight
        await driver.tick()  // cached+idle with a kick in flight: must NOT re-kick
        gate.released = true
        await driver.settle()
        #expect(calls.kicks == 1)
        #expect(
            driver.phase
                == .failed(
                    reason:
                        "the model could not be loaded: boom — retry, or choose another model"))
    }

    @Test("a download already in flight renders; the driver does not re-kick it")
    func inFlightDownloadIsRenderedNotKicked() async {
        let (driver, calls) = makeDriver([Self.facts(download: true)])
        await driver.tick()
        #expect(driver.phase == .downloading)
        #expect(calls.kicks == 0)
    }

    @Test("a download started elsewhere flips the catalog step — the flow keeps watching")
    func downloadStartedElsewhereFlipsTheCatalog() async {
        let (driver, calls) = makeDriver([Self.facts(), Self.facts(download: true)])
        await driver.tick()  // .needsModel
        #expect(driver.phase == .needsModel)
        await driver.tick()  // bytes now in flight (someone else's download)
        #expect(driver.phase == .downloading)
        #expect(calls.kicks == 0)
    }

    // MARK: - Failures keep the way out; a cancel is a pause

    @Test("a failed kick quotes the cause and keeps both exits")
    func kickFailureQuotesTheCause() async {
        let (driver, _) = makeDriver([Self.facts()], kick: { .failed("disk full") })
        await driver.tick()
        driver.confirmDownload()
        await driver.settle()
        #expect(
            driver.phase
                == .failed(
                    reason:
                        "the model could not be loaded: disk full — retry, or choose another model")
        )
    }

    @Test("a cancel is a pause, not a defect — back to the catalog, bytes kept")
    func cancelIsAPauseNotADefect() async {
        let (driver, _) = makeDriver([Self.facts()], kick: { .cancelled })
        await driver.tick()
        driver.confirmDownload()
        await driver.settle()
        #expect(driver.phase == .needsModel)
    }

    @Test("a check failure retries the check, not the load")
    func checkFailureReChecksNotReKicks() async {
        var checkRound = 0
        let (driver, calls) = makeDriver(
            [Self.facts(cached: true), Self.facts(serving: true)],
            check: {
                checkRound += 1
                return checkRound == 1
                    ? .failed(
                        reason:
                            "the check turn failed: boom — retry, or choose another model")
                    : .verified(answer: "READY")
            })
        await driver.tick()  // auto-kick (cached idle)
        await driver.settle()
        await driver.tick()  // serving → check #1
        await driver.settle()
        #expect(
            driver.phase
                == .failed(
                    reason: "the check turn failed: boom — retry, or choose another model"))
        await driver.retry()  // re-entry: serving + flowDrove → check #2
        await driver.settle()
        #expect(calls.kicks == 1)  // the load is not re-driven
        #expect(calls.checks == 2)
        #expect(driver.phase == .verified(answer: "READY"))
    }

    // MARK: - The engine axis: starting stays checking, a recorded failure has a way out

    @Test("the engine starting up keeps the flow checking — no failure invented")
    func engineStartingStaysChecking() async {
        let (driver, _) = makeDriver([nil])
        await driver.tick()
        #expect(driver.phase == .checking)
        await driver.tick()
        #expect(driver.phase == .checking)
    }

    @Test("an engine that recorded a startup failure publishes failed with the cause quoted")
    func engineFailureHasAWayOut() async {
        let (driver, calls) = makeDriver([nil], trouble: { (true, "components not ready") })
        await driver.tick()
        #expect(
            driver.phase
                == .failed(
                    reason:
                        "the engine failed to start (components not ready) — retry, or choose another model"
                ))
        await driver.retry()  // the engine is still dead: failed again, way out again
        #expect(calls.engineRetries == 1)
        guard case .failed = driver.phase else {
            Issue.record("expected failed, got \(driver.phase)")
            return
        }
    }

    @Test(
        "retry after an engine recovery re-enters the flow — serving without the flow's hand is done"
    )
    func engineRetryReEntersTheFlow() async {
        var engineDead = true
        let (driver, calls) = makeDriver(
            [nil, Self.facts(serving: true)],
            trouble: { (engineDead, engineDead ? "boom" : nil) },
            onRetryEngine: { engineDead = false })
        await driver.tick()
        #expect(
            driver.phase
                == .failed(
                    reason: "the engine failed to start (boom) — retry, or choose another model"))
        await driver.retry()
        #expect(calls.engineRetries == 1)
        #expect(driver.phase == .done)  // engine recovered, default serving, flow never drove
    }

    // MARK: - Parking and idempotence

    @Test("bypass parks the flow without claiming done")
    func bypassParksWithoutClaimingDone() async {
        let (driver, _) = makeDriver([Self.facts()])
        await driver.tick()  // .needsModel
        driver.bypass()
        #expect(driver.bypassed)
        #expect(driver.phase == .needsModel)  // parked, not .done
        driver.bypass()  // idempotent
        #expect(driver.bypassed)
    }

    @Test("start is idempotent — a repeated shell onAppear never double-drives the flow")
    func startIsIdempotent() async {
        let (driver, calls) = makeDriver([Self.facts(cached: true)])
        driver.start()
        driver.start()
        // One MainActor yield runs the auto-ticker to its first suspension
        // (deterministic task ordering, not wall clock): exactly one kick.
        await Task.yield()
        await driver.settle()
        #expect(calls.kicks == 1)
    }
}
