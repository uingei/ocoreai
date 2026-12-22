// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//! MTPToolLoopCapTerminalTests.swift. The MTP tool loop cuts a turn when its round cap
//! is spent: the last dispatched tool result was never read by the model. The terminal
//! then says so — `.maxTokens` is the word both wire faces already render as a cut
//! (`finish_reason: length`, `stop_reason: max_tokens`) and what ``TurnAccumulator``
//! folds into `truncatedByBudget` — while a natural completion keeps its last pass's
//! reason verbatim. A capped turn reporting a natural stop is the surface claiming a
//! completion the engine never allowed.

import Foundation
import Testing

@testable import ocoreai

@Suite("MTP loop terminal — a capped turn states the cap, a finished one states its stop")
struct MTPToolLoopCapTerminalTests {

    @Test(
        "the cap outranks every last-pass reason",
        arguments: [
            (StopReason.eos, StopReason.maxTokens),
            (StopReason.stopSequence, StopReason.maxTokens),
            (StopReason.cancelled, StopReason.maxTokens),
            (StopReason.error, StopReason.maxTokens),
            (StopReason.maxTokens, StopReason.maxTokens),
        ] as [(last: StopReason, expected: StopReason)])
    func cappedTurnStatesTheCap(_ arm: (last: StopReason, expected: StopReason)) {
        #expect(
            mtpLoopTerminalStopReason(
                lastStopReason: arm.last, endedOnRoundCap: true)
                == arm.expected)
    }

    @Test(
        "an uncapped exit keeps the last pass's reason verbatim; a missing reason falls to the cap word",
        arguments: [
            (StopReason.eos, StopReason.eos),
            (StopReason.stopSequence, StopReason.stopSequence),
            (StopReason.cancelled, StopReason.cancelled),
            (StopReason.maxTokens, StopReason.maxTokens),
        ] as [(last: StopReason, expected: StopReason)])
    func naturalExitKeepsTheReason(_ arm: (last: StopReason, expected: StopReason)) {
        #expect(
            mtpLoopTerminalStopReason(
                lastStopReason: arm.last, endedOnRoundCap: false)
                == arm.expected)
        #expect(
            mtpLoopTerminalStopReason(
                lastStopReason: nil, endedOnRoundCap: false)
                == .maxTokens)
    }

    // MARK: - The lane asks the seam

    private func repoRoot() -> URL {
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while root.path != "/",
            !FileManager.default.fileExists(
                atPath: root.appendingPathComponent("Package.swift").path)
        {
            root.deleteLastPathComponent()
        }
        return root
    }

    @Test("the MTP terminal asks the one stop question, and the borrowed reason is gone")
    func laneHonoursTheSeam() throws {
        let inference = try String(
            contentsOf: repoRoot().appendingPathComponent(
                "Sources/ocoreai/Engine/EngineInference.swift"), encoding: .utf8)
        // One definition plus one call site: a second call site would be a second loop
        // deciding its own exit, one fewer would be the cap path borrowing a reason again.
        #expect(inference.components(separatedBy: "mtpLoopTerminalStopReason(").count - 1 == 2)
        // The fallback shape survives exactly once, inside the seam itself. A second
        // `lastStopReason ?? .maxTokens` in this file is a lane borrowing a natural stop
        // for a turn the harness cut.
        #expect(inference.components(separatedBy: "lastStopReason ?? .maxTokens").count - 1 == 1)
        // The flag is declared once, set once, read by the log and the terminal.
        #expect(inference.components(separatedBy: "mtpEndedOnRoundCap").count - 1 == 4)
    }
}
