// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The delivery chain behind OOMGuard's level transitions (12-04 full-repo review
/// F5): one linked task per transition, so delivery order == transition order.
/// The behavior arm drives a real ``MemoryTracker`` through a real allocation burst
/// into a real ``OOMGuard``; the scan arm pins the mechanism. The race itself is
/// scheduling-dependent (actor re-entrancy between two transitions), so no unit
/// test reproduces the pre-fix interleaving on demand — the scan is the gate that
/// goes red when the chain is removed, the behavior arm pins the contract.
///
/// The burst also pins the ``MemoryTracker/deallocation(_:)`` underflow floor: five
/// releases of 900 against 2 700 reserved walk past zero, and the pre-fix
/// `max(0, reservedBytes - bytes)` trapped the process there (arithmetic overflow on
/// UInt64, measured 12-04 — crash report names the line). The red sample for that
/// fix is this test itself.

import Foundation
import Testing

@testable import ocoreai

/// Path lookup without fixed hops: a scan that read nothing reads like a passing one.
private func source(_ relative: String) throws -> String {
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

private func codeOnly(_ text: String) -> String {
    text.components(separatedBy: "\n")
        .filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("//") && !t.hasPrefix("*") && !t.hasPrefix("/*")
        }
        .joined(separator: "\n")
}

/// Records delivered levels in arrival order.
private actor LevelLog {
    private(set) var levels: [MemoryLevel] = []
    func record(_ level: MemoryLevel) { levels.append(level) }
}

struct MemoryTrackerDeliveryOrderTests {
    @Test("a real allocation burst delivers .oom then .normal, in order, and the guard recovers")
    func burstDeliversInOrder() async throws {
        let oomGuard = OOMGuard()
        let tracker = MemoryTracker(budgetBytes: 1_000, oomGuard: oomGuard)
        let log = LevelLog()
        // Wired the way App.swift wires it: record AND drive the guard, so the
        // recovery expectation below tests the guard, not a vacuous initial state.
        await tracker.setOOMCallback { level in
            await log.record(level)
            await oomGuard.respond(to: level)
        }

        // Three allocations over 80% of budget: the hysteresis window fires .oom.
        for _ in 0 ..< 3 { await tracker.allocation(900) }
        // Descend (.oom/.critical readings do not fire), then three consecutive
        // .normal readings fire the recovery transition.
        for _ in 0 ..< 5 { await tracker.deallocation(900) }

        // Deliveries are chained, so both land without further input; bounded wait,
        // exact expectation.
        var levels: [MemoryLevel] = []
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            levels = await log.levels
            if levels.count >= 2 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(levels == [.oom, .normal])
        #expect(await oomGuard.currentQuantization() == .bits8)
        // The recovery delivery carries the transition-time usage (reserved hit 0),
        // not a value read late at delivery time.
        let snap = await oomGuard.budgetSnapshot()
        #expect(snap.usedGB == 0)
    }

    @Test("the chain mechanism is pinned: one linked task per transition, no bare spawns")
    func chainMechanismPinned() throws {
        let text = codeOnly(try source("Sources/ocoreai/Scheduler/MemoryTracker.swift"))
        #expect(text.components(separatedBy: "private var deliveryTask").count - 1 == 1)
        #expect(text.components(separatedBy: "await previous?.value").count - 1 == 1)
        // The pre-fix shape: an independent unordered Task per half of a transition.
        #expect(text.components(separatedBy: "Task { await oomg.updateUsage").count - 1 == 0)
        #expect(text.components(separatedBy: "Task { await callback(newLevel) }").count - 1 == 0)
    }
}
