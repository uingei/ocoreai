// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// TurnBudget.swift. The ceiling one turn gets, and what the model is told as it nears it.
///
/// The loop net refuses a call that has stopped producing information. Nothing bounded a turn
/// whose every round looked new: upstream restarts while the model keeps calling tools
/// (`ChatSession.swift`, the `restart: while !pendingMessages.isEmpty` loop) and the std lane
/// installs no ceiling of its own, so a checkpoint that keeps issuing distinct calls spins until
/// the person presses Stop. This is that ceiling.
///
/// The shape is the corpus's: `~/references/goose`'s `MaxTurnsOperation` warns the model inside its
/// own context once half the budget is gone (`turn_budget_part`) and ends the turn with a stated
/// reason rather than silence; `mini-swe-agent` raises a typed limit exit carrying `exit_status`.
/// What is ours is the number, and where it bites — the registry chokepoint every lane and every
/// external caller already crosses, so no lane can forget it and a refused call still costs the turn.
///
/// Contract:
/// - The ceiling counts **dispatches the harness attempted** in one turn, including the ones it
///   refused. A refusal that cost nothing is renewable (the lesson `ZeroGain` records).
/// - It applies only where a turn can be named (`call(..., turnToken:)`). Inbound MCP
///   `tools/call` and a GUI one-off read have no turn, and a per-turn ceiling charged against a
///   conversation would refuse legitimate later work — so no token means no ceiling, stated rather
///   than silently stretched.
/// - Crossing the ceiling refuses the call. Being called again **after** the refusal ends the turn
///   on the harness's authority (`stopsTurn`), because that caller is not short of information,
///   it is short of stopping.

import Foundation

enum TurnBudget {

    /// Attempted dispatches one turn may make.
    ///
    /// A runaway net, not a work budget. Measured in this server's own session store: of 21 850
    /// turns, the heaviest one a person drove made 8 dispatches and the heaviest automated session
    /// it has ever served made 36. goose ships 1000 (`GOOSE_MAX_TURNS`) because a cloud agent can
    /// afford to wait for its own runaway; on one Mac a round is seconds of GPU, so the net has to
    /// close long before a runaway has cost the caller their whole afternoon.
    /// Re-measure it against a trace, do not tune it blind.
    static let maxDispatchesPerTurn = 64

    /// Half the ceiling: the point where finishing the current step beats starting a new one.
    /// goose's `turn_budget_part` fires at the same fraction of its budget.
    static let warningAt = maxDispatchesPerTurn / 2

    /// The first attempt that is over the line. The dispatch count includes the attempt being
    /// decided, so the ceiling itself is still honoured.
    static let refusalAt = maxDispatchesPerTurn + 1

    /// The second refusal. One refusal is the harness telling the model to wrap up; a model that
    /// calls again immediately after it has stopped taking instructions, and the lane stops the
    /// turn instead of paying for another round.
    static let turnEndsAt = maxDispatchesPerTurn + 2

    /// What the harness does with the `attempts`-th attempt of a turn.
    ///
    /// Pure, and `attempts <= 0` claims nothing, so it proceeds.
    enum Decision: Equatable, Sendable {
        case proceed
        case warn(used: Int, cap: Int)
        case refuse(attempts: Int, cap: Int)
    }

    static func decision(attempts: Int) -> Decision {
        guard attempts > 0 else { return .proceed }
        if attempts >= refusalAt { return .refuse(attempts: attempts, cap: maxDispatchesPerTurn) }
        if attempts >= warningAt { return .warn(used: attempts, cap: maxDispatchesPerTurn) }
        return .proceed
    }

    /// Whether a refusal this late ends the turn rather than waiting one more round for the model
    /// to notice. The lane that owns its loop asks this and raises its own cancellation.
    static func stopsTurn(attempts: Int) -> Bool { attempts >= turnEndsAt }

    /// The line the model reads while the turn is still its own. It rides the tool result, the
    /// channel steering and refreshed perception already use, so the harness gains no second
    /// injection surface to keep honest.
    static func warningLine(used: Int, cap: Int) -> String {
        "<turn-budget>\(used)/\(cap) tool calls used this turn. Finish what you are holding and "
            + "answer; do not start a new search.</turn-budget>"
    }

    /// The body of the refusal the model reads, in the voice a terminal stall uses: what did not
    /// happen, and the only next step that is real. `EngineInference.toolRecoveryText` owns the
    /// `[tool_error: …]` prefix every refusal wears.
    static func refusalLine(attempts: Int, cap: Int) -> String {
        "NOT executed. This turn's whole tool budget of \(cap) calls is spent; this was attempt "
            + "\(attempts). Do NOT call any tool again. Do NOT claim you created, wrote, ran, or "
            + "read anything you do not already have. Tell the user what you finished and what is "
            + "left, and that asking you to continue gives you another turn."
    }
}
