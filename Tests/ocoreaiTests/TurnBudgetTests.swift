// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// TurnBudgetTests. A turn has a ceiling, the model is warned before it is refused, and a model
/// that calls again after the refusal loses the turn.
///
/// The ceiling is a runaway net, and the number says so. Measured in this server's own session
/// store: of 21 850 turns the heaviest one a person drove made 8 dispatches and the heaviest
/// automated session it has served made 36. A red in the ceiling tests therefore means the net
/// moved into legitimate work, not that a task got long.
///
/// Exact values throughout; the scans floor their own hit counts, so a pattern that stops matching
/// fails instead of passing empty (root § Code Conventions).

import Foundation
import Logging
import Testing

@testable import ocoreai

private func stubEntry(name: String) -> ToolEntry {
    ToolEntry(
        name: name,
        toolset: "files",
        schema: ToolSchema(),
        handler: { arguments in "ran:" + arguments }
    )
}

private func freshRegistry() -> ToolRegistry {
    ToolRegistry(log: Logger(label: "test.turnbudget"))
}

/// One call, reported as the caller sees it: the result, or the name of the refusal.
private func dispatch(
    _ registry: ToolRegistry, arguments: String, turnToken: String?
) async -> String {
    do {
        return try await registry.call(
            "stub_tool", arguments: arguments, caller: "test", headless: true,
            conversationKey: "conv.budget", turnToken: turnToken)
    } catch let error as ToolError {
        if case .turnBudgetExhausted(let attempts, let cap) = error {
            return "refused:\(attempts)/\(cap)"
        }
        return "error:\(error.localizedDescription)"
    } catch {
        return "unexpected:\(error.localizedDescription)"
    }
}

// MARK: - The decision, decided once

@Test("the ladder of the ceiling, at every boundary")
func decisionLadder() {
    // Nothing counted claims nothing.
    #expect(TurnBudget.decision(attempts: 0) == .proceed)
    #expect(TurnBudget.decision(attempts: -1) == .proceed)
    #expect(TurnBudget.decision(attempts: 1) == .proceed)
    #expect(TurnBudget.decision(attempts: TurnBudget.warningAt - 1) == .proceed)
    // Half the budget: the turn is still its own, and the model is told.
    #expect(
        TurnBudget.decision(attempts: TurnBudget.warningAt)
            == .warn(used: TurnBudget.warningAt, cap: TurnBudget.maxDispatchesPerTurn))
    #expect(
        TurnBudget.decision(attempts: TurnBudget.maxDispatchesPerTurn)
            == .warn(used: TurnBudget.maxDispatchesPerTurn, cap: TurnBudget.maxDispatchesPerTurn))
    // The ceiling itself is honoured; the attempt past it is refused.
    #expect(
        TurnBudget.decision(attempts: TurnBudget.refusalAt)
            == .refuse(attempts: TurnBudget.refusalAt, cap: TurnBudget.maxDispatchesPerTurn))
    #expect(
        TurnBudget.decision(attempts: 10_000)
            == .refuse(attempts: 10_000, cap: TurnBudget.maxDispatchesPerTurn))
}

@Test("one refusal is advice, the second ends the turn")
func stopsTurnBoundary() {
    #expect(!TurnBudget.stopsTurn(attempts: TurnBudget.maxDispatchesPerTurn))
    #expect(!TurnBudget.stopsTurn(attempts: TurnBudget.refusalAt))
    #expect(TurnBudget.stopsTurn(attempts: TurnBudget.turnEndsAt))
    #expect(TurnBudget.turnEndsAt == TurnBudget.refusalAt + 1)
}

// MARK: - The model-facing contract

@Test("the warning line is the exact bytes the model reads")
func warningLineIsExact() {
    #expect(
        TurnBudget.warningLine(used: 32, cap: 64)
            == "<turn-budget>32/64 tool calls used this turn. Finish what you are holding and "
            + "answer; do not start a new search.</turn-budget>")
}

@Test("the refusal says what did not happen and what to do instead")
func refusalLineIsExact() {
    let line = TurnBudget.refusalLine(attempts: 65, cap: 64)
    #expect(
        line.hasPrefix(
            "NOT executed. This turn's whole tool budget of 64 calls is spent; this was attempt 65."
        ), "got \(line)")
    #expect(line.contains("Do NOT call any tool again."))
    #expect(line.contains("what is left"))
    #expect(line.contains("asking you to continue gives you another turn"))
}

@Test("the budget refusal wears the same prefix as every other tool verdict")
func recoveryTextKeepsThePrefix() {
    let text = EnginePool.toolRecoveryText(
        for: ToolError.turnBudgetExhausted(attempts: 65, cap: 64))
    #expect(
        text.hasPrefix(
            "[tool_error: Turn tool budget exhausted: 64 calls used, this was attempt 65] NOT executed."
        ), "got \(text)")
    // A stall stays a stall: the budget branch must not swallow it.
    #expect(
        EnginePool.toolRecoveryText(for: ToolError.loopStalled("read_file"))
            .contains("it will not run again this turn"))
}

// MARK: - The registry enforces it

@Test("the ceiling counts, warns inside the result, and refuses past itself")
func registryEnforcesTheCeiling() async throws {
    let registry = freshRegistry()
    try await registry.register(stubEntry(name: "stub_tool"))

    var warnedAt: Int?
    for attempt in 1 ... TurnBudget.maxDispatchesPerTurn {
        let arguments = "{\"n\":\(attempt)}"
        let got = await dispatch(registry, arguments: arguments, turnToken: "turn-1")
        if attempt < TurnBudget.warningAt {
            #expect(got == "ran:" + arguments, "attempt \(attempt): got \(got)")
        } else {
            #expect(
                got == "ran:" + arguments + "\n" + TurnBudget.warningLine(used: attempt, cap: 64),
                "attempt \(attempt): got \(got)")
            warnedAt = attempt
        }
    }
    #expect(warnedAt == TurnBudget.maxDispatchesPerTurn, "the last allowed call is the last warned")
    // The attempt past the ceiling is refused, with the counters the caller branches on.
    #expect(
        await dispatch(registry, arguments: #"{"n":65}"#, turnToken: "turn-1")
            == "refused:65/64")
    // And it stays refused: the count does not reset on a refusal.
    #expect(
        await dispatch(registry, arguments: #"{"n":66}"#, turnToken: "turn-1")
            == "refused:66/64")
}

@Test("the ceiling belongs to a turn, not to the conversation or the process")
func ceilingIsTurnScoped() async throws {
    let registry = freshRegistry()
    try await registry.register(stubEntry(name: "stub_tool"))
    let half = TurnBudget.maxDispatchesPerTurn

    // Two turns of 64 in one conversation: 128 dispatches, zero refusals.
    for turn in 1 ... 2 {
        for attempt in 1 ... half {
            let got = await dispatch(
                registry, arguments: "{\"t\":\(turn),\"n\":\(attempt)}", turnToken: "turn-\(turn)")
            #expect(!got.hasPrefix("refused"), "turn \(turn) attempt \(attempt): \(got)")
        }
    }
    // No turn token means no turn to bound. Inbound MCP `tools/call` and a GUI one-off read are
    // not agent turns, and charging them against a conversation would refuse honest later work.
    let beyondTheCeiling = half + 8
    for attempt in 1 ... beyondTheCeiling {
        let got = await dispatch(
            registry, arguments: "{\"untagged\":\(attempt)}", turnToken: nil)
        #expect(!got.hasPrefix("refused"), "untagged attempt \(attempt): \(got)")
    }
}

// MARK: - The lanes honour the refusal

private func repoRoot() -> URL {
    var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while root.path != "/",
        !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
    {
        root.deleteLastPathComponent()
    }
    return root
}

private func readSource(_ relative: String) throws -> String {
    try String(
        contentsOf: repoRoot().appendingPathComponent(relative), encoding: .utf8)
}

@Test("both lanes ask the one stop question, and only the registry decides the count")
func bothLanesAskAndOneHomeCounts() throws {
    let inference = try readSource("Sources/ocoreai/Engine/EngineInference.swift")
    let registry = try readSource("Sources/ocoreai/Tools/ToolRegistry.swift")
    // Two call sites: the shared dispatch closure every route goes through, and the MTP inline
    // fallback that runs when no dispatcher was installed. One fewer means a lane stopped honouring
    // the ceiling; one more means a lane started deciding for itself.
    #expect(inference.components(separatedBy: "Self.enforceTurnBudget(").count - 1 == 2)
    // One stop rule, defined once, and no lane reads the budget's thresholds itself.
    #expect(inference.components(separatedBy: "static func enforceTurnBudget(").count - 1 == 1)
    #expect(
        inference.components(separatedBy: "TurnBudget.maxDispatchesPerTurn").count - 1 == 0,
        "a lane that knows the number is a second home for it")
    // The count lives at the chokepoint, counted once, refused once.
    #expect(registry.components(separatedBy: "accountTurnAttempt(scope:").count - 1 == 2)
    #expect(registry.components(separatedBy: "TurnBudget.decision(attempts:").count - 1 == 1)
    #expect(registry.components(separatedBy: "throw ToolError.turnBudgetExhausted").count - 1 == 1)
}
