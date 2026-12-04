// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The kill escalation every MCP child-exit path now shares (12-04 full-repo review
/// F4): SIGTERM → bounded grace → SIGKILL, house shape `ExecSessions`. The child
/// below traps SIGTERM away — MCP children are third-party code, the population
/// least likely to behave. Red sample: with `terminateWithEscalation` reduced to a
/// bare `terminate()` the child survives and the dead-by assertion goes red.

import Darwin
import Foundation
import Testing

@testable import ocoreai

struct MCPChildKillEscalationTests {
    @Test("a SIGTERM-ignoring child is SIGKILLed within the grace window")
    func ignoringChildDies() async throws {
        // Readiness is a marker, not a sleep: a SIGTERM sent before the child
        // installs its trap lands on the default disposition and kills it
        // (measured 12-04: status 15 within 58 ms, the escalation never exercised).
        // The marker proves the trap is in place before the signal goes.
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("ocoreai-mcp-kill-\(UUID().uuidString).ready")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "trap '' TERM; echo ready > \"\(marker.path)\"; sleep 15"]
        try proc.run()
        defer {
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: marker)
        }

        // Bounded wait for the trap to be installed.
        let readyDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: marker.path) {
            if Date() > readyDeadline {
                Issue.record("child never signalled trap readiness")
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(proc.isRunning)

        await MCPStdioClient.terminateWithEscalation(proc, graceSeconds: 1)

        // SIGKILL lands at the grace expiry; give Foundation's reaping a bounded moment.
        let deadline = Date().addingTimeInterval(2)
        while proc.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!proc.isRunning)
        #expect(proc.terminationStatus == 9)  // SIGKILL, exact
        #expect(proc.terminationReason == .uncaughtSignal)
    }

    @Test("an already-dead child is a prompt no-op, not a crash or a wait")
    func deadChildNoOp() async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "exit 0"]
        try proc.run()
        proc.waitUntilExit()
        // A grace window that was actually waited out would take ≥1 s; the guard
        // reads `isRunning` first and returns immediately.
        let start = Date()
        await MCPStdioClient.terminateWithEscalation(proc, graceSeconds: 5)
        #expect(Date().timeIntervalSince(start) < 1)
        #expect(proc.terminationStatus == 0)
    }
}
