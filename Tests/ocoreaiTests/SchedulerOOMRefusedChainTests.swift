// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Live chain test. Real ``OOMGuard`` + real ``SchedulerActor`` (no mocks of
/// the actors under test): the refusal must surface the budget snapshot
/// captured at the throw site, not a static message.
@_spi(Testing) import Foundation
import Testing

@testable import ocoreai

@MainActor
@Suite("Scheduler OOM refusal carries live budget snapshot")
struct SchedulerOOMRefusedChainTests {
    @Test("refusal carries used/budget from the snapshot at throw time")
    func liveChainRefusalCarriesBudget() async throws {
        let oomGuard = OOMGuard()
        await oomGuard.setLevel(.refuse)
        await oomGuard.updateUsage(
            14 * 1_073_741_824,
            budget: 16 * 1_073_741_824
        )

        let scheduler = SchedulerActor(oomGuard: oomGuard)
        let request = SchedulingRequest(
            id: "oom-chain-1", priority: .chat, modelId: "test", prompt: "oom probe"
        )

        do {
            _ = try await scheduler.submit(request)
            Issue.record("submit should throw while OOMGuard is in refuse")
        } catch let error as SchedulerError {
            guard case .oomRefused(let used, let budget) = error else {
                // swift-format-ignore: multiple
                Issue.record("expected oomRefused, got \(error)")
                return
            }
            #expect(used == 14, "usedGB must round 14.0 → 14")
            #expect(budget == 16, "budgetGB must round 16.0 → 16")
            let desc = error.errorDescription ?? ""  // swift-format-ignore: multiple
            #expect(desc.contains("14"), "description carries used value: \(desc)")
            #expect(desc.contains("16"), "description carries budget value: \(desc)")
        }
    }

    @Test("acceptance path unchanged — guard not refusing admits")
    func liveChainAcceptsWhenNotRefused() async throws {
        let oomGuard = OOMGuard()
        await oomGuard.setLevel(.bits4)
        let scheduler = SchedulerActor(oomGuard: oomGuard)
        let request = SchedulingRequest(
            id: "oom-chain-ok", priority: .chat, modelId: "test", prompt: "ok probe"
        )
        let id = try await scheduler.submit(request)
        #expect(id == "oom-chain-ok")
    }

    /// The refuse latch this file's sibling fix removed. Measured 12-04 read: the pre-fix
    /// `respond(to:)` rescued only `.bits4` on `.normal`, so one sustained tracker `.oom`
    /// latched `.refuse` forever — the tracker keeps firing as bytes free back, `submit` keeps
    /// throwing `.oomRefused`, and no production path calls `setLevel`. Each arm states the rung
    /// by exact value; every arm is red against the pre-fix shape (refuse never left).
    @Test("refuse recovers rung-for-rung, and the recovered guard admits again")
    func refuseLadderRecovers() async throws {
        let oomGuard = OOMGuard()

        // Latch it the way production does: the tracker's `.oom` reading.
        await oomGuard.respond(to: .oom)
        #expect(await oomGuard.currentQuantization() == .refuse)
        #expect(await oomGuard.shouldAcceptRequest() == false)

        // Pressure easing to a degraded reading lifts refuse to the degraded rung, not to full.
        await oomGuard.respond(to: .critical)
        #expect(await oomGuard.currentQuantization() == .bits4)
        #expect(await oomGuard.shouldAcceptRequest())

        // And full recovery from 4-bit stays what it always was.
        await oomGuard.respond(to: .normal)
        #expect(await oomGuard.currentQuantization() == .bits8)

        // The one sentence the operator acts on: after ONE `.oom` → one `.normal` pair, a real
        // SchedulerActor submit succeeds. Against the pre-fix shape this is the line that
        // throws `.oomRefused` forever.
        await oomGuard.respond(to: .oom)
        await oomGuard.respond(to: .normal)
        #expect(await oomGuard.currentQuantization() == .bits8)
        let scheduler = SchedulerActor(oomGuard: oomGuard)
        let id = try await scheduler.submit(
            SchedulingRequest(
                id: "oom-chain-recovered", priority: .chat, modelId: "test",
                prompt: "after recovery")
        )
        #expect(id == "oom-chain-recovered")

        // Downgrade direction unchanged: `.warning` still takes 8-bit down to 4-bit, and a
        // `.warning` reading never lifts a fresh refuse past its rung.
        await oomGuard.respond(to: .warning)
        #expect(await oomGuard.currentQuantization() == .bits4)
        await oomGuard.respond(to: .oom)
        await oomGuard.respond(to: .warning)
        #expect(await oomGuard.currentQuantization() == .bits4)
        await oomGuard.respond(to: .normal)
        #expect(await oomGuard.currentQuantization() == .bits8)
    }
}
