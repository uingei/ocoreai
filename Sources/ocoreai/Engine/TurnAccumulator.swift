// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// TurnAccumulator.swift. The one reducer over ``InferenceEvent/Kind-swift.enum``.
///
/// Before this type every consumer of the engine stream (the OpenAI, Anthropic, Responses and
/// Completions wire faces, the GUI fast path, the self-correction re-generation, the summarizer)
/// destructured the same event enum itself: the same positional 10-field `.done` pattern, the same
/// token accounting, the same tool-call append. Eleven copies; one of them (chat non-stream, 10-18)
/// silently dropped every `.toolCall` but the last, and a client saw an empty answer. Where the
/// copies disagreed on a fact — whether a later `.done` may erase an earlier prompt-token count,
/// whether `.error` aborts or merely records — this type keeps the majority-safe reading and each
/// face decides its own reaction from the returned ``TurnDelta``.
///
/// Contract:
/// - ``consume(_:)`` is the only place `InferenceEvent.Kind` is pattern-matched outside the engine
///   that emits it. A face switches on ``TurnDelta``, never on the engine enum.
/// - Counts are the engine's, not the handler's guess: `.done(tokenCount:)` overwrites the
///   per-event tally when present (a `.text` chunk is one-or-more tokens).
/// - `observedPromptTokens` keeps the first engine-reported truth of the turn (per-pass `.done`s
///   in a tool loop; a later pass without an `.info` reports nil, and nil must not erase a
///   measured number — Invariant 2). `observedCachedPromptTokens` and the rate/MTP fields are
///   last-pass truth, assigned as reported (nil = this path has no value, a known absence).
/// - Text and reasoning never merge (the reasoning-content channel rule).

import Foundation

/// What a face must still react to after the accumulator has folded the event in.
///
/// Everything derived (text, counts, calls, results) already travels on the accumulator; a face
/// emits or throws on these cases and reads `acc` for the values.
enum TurnDelta: Equatable, Sendable {
    /// Raw token id appended to ``TurnAccumulator/tokenIDs`` (CoreAI/FM path; the face owns
    /// batched detokenization and its own TTFB timestamps).
    case tokenID(Int32)
    /// Text delta appended to ``TurnAccumulator/text``.
    case text(String)
    /// Reasoning delta appended to ``TurnAccumulator/reasoning`` (separate channel).
    case reasoning(String)
    /// A generation pass ended; ``TurnAccumulator/lastStopReason`` and the counts are set.
    case done
    /// A structured tool call appended to ``TurnAccumulator/toolCalls``.
    case toolCall(ToolCall)
    /// A dispatched tool finished; outcome appended to ``TurnAccumulator/toolResults``.
    case toolResult(ToolResultMeta)
    /// The engine reported a fatal error for this pass. The face decides: abort the turn
    /// (OpenAI/Anthropic non-stream, fast path) or record-and-continue (SSE diagnostic).
    case engineError(String)
    /// Prefill progress for a client-facing progress channel.
    case prefillProgress(processed: Int, total: Int)
    /// A budget/diagnostic signal (guided-gen truncation, incomplete output). Log line is the
    /// face's own words; the fact is this case.
    case diagnostic(TurnDiagnostic)
    /// Compute-channel identification (informational).
    case channel(ComputeChannel)
    /// An event with no observable effect (guided-gen grammar-complete, etc.).
    case none
}

/// Which truncation diagnostic fired. `String`-free so a face cannot print a word the enum
/// does not carry.
enum TurnDiagnostic: String, Sendable {
    case guidedGenIncomplete
    case incompleteOutput
}

/// Fold ``InferenceEvent/Kind`` values into one per-turn record.
///
/// Not Sendable by design: it lives inside a single consumption loop (a handler Task, a GUI
/// stream task) and never crosses an actor boundary; the counts and text are read after the
/// stream finishes.
struct TurnAccumulator {
    /// Answer text (`text` channel only — reasoning never merges in here).
    private(set) var text = ""
    /// Raw token ids for faces that detokenize themselves (CoreAI/FM path).
    private(set) var tokenIDs: [Int32] = []
    /// Reasoning text from `.reasoning` events, kept out of ``text`` (channel rule).
    private(set) var reasoning = ""
    /// Structured calls the engine emitted, in stream order. Append-only: a turn may call
    /// several tools (the bug this line exists for, 10-18).
    private(set) var toolCalls: [ToolCall] = []
    /// Measured outcome of every tool dispatched this turn.
    private(set) var toolResults: [ToolResultMeta] = []
    /// Per-event tally, overwritten by engine truth at `.done` when the engine reports one.
    private(set) var outputTokenCount = 0
    /// Engine-measured prompt tokens (first non-nil of the turn; see file contract).
    private(set) var observedPromptTokens: Int?
    /// Prompt tokens served by a reused KV-cache prefix (upstream `GenerateCompletionInfo`).
    private(set) var observedCachedPromptTokens: Int?
    /// Reasoning tokens from `.done(reasoningTokenCount:)`.
    private(set) var observedReasoningTokens: Int?
    /// Generation throughput from `.done` (upstream measurement, never a local estimate).
    private(set) var tokensPerSecond: Double?
    private(set) var promptTokensPerSecond: Double?
    /// MTP/speculative-decoding telemetry from `.done` (nil on non-MTP paths).
    private(set) var proposedDraftTokens: Int?
    private(set) var acceptedDraftTokens: Int?
    private(set) var passthroughReason: String?
    /// Stop reason of the most recent `.done` (per-pass truth; the terminal word resolves from
    /// the last pass, as every face did).
    private(set) var lastStopReason: StopReason?
    /// True once any `.engineError` was consumed (faces that record-and-continue mark the turn).
    private(set) var sawEngineError = false
    /// True once any truncation diagnostic fired (budget exhausted before completion).
    private(set) var truncatedByBudget = false

    /// Fold one engine event. Returns what the face must react to.
    mutating func consume(_ kind: InferenceEvent.Kind) -> TurnDelta {
        switch kind {
        case .token(let id):
            tokenIDs.append(id)
            outputTokenCount += 1
            return .tokenID(id)
        case .text(let t):
            text += t
            outputTokenCount += 1
            return .text(t)
        case .reasoning(let r):
            reasoning += r
            outputTokenCount += 1
            return .reasoning(r)
        case .done(
            let reason, let tokenCount, let promptTokenCount,
            let tokPerSec, let promptTokPerSec, let reasoningTokenCount,
            let cachedPromptTokens, let proposed, let accepted, let passthrough
        ):
            lastStopReason = reason
            // A turn that ran out of output budget is a non-happy state on every lane: the wire
            // says so as `finish_reason: length`, so the GUI must raise the same marker the guided
            // lane raises, never show a silently cut (or empty, reasoning-fed) answer.
            if reason == .maxTokens { truncatedByBudget = true }
            if let tokenCount { outputTokenCount = tokenCount }
            if let promptTokenCount, observedPromptTokens == nil {
                observedPromptTokens = promptTokenCount
            }
            observedCachedPromptTokens = cachedPromptTokens
            observedReasoningTokens = reasoningTokenCount
            tokensPerSecond = tokPerSec
            promptTokensPerSecond = promptTokPerSec
            proposedDraftTokens = proposed
            acceptedDraftTokens = accepted
            passthroughReason = passthrough
            return .done
        case .error(let msg):
            sawEngineError = true
            return .engineError(msg)
        case .toolCall(let tc):
            toolCalls.append(tc)
            return .toolCall(tc)
        case .toolResult(let meta):
            toolResults.append(meta)
            return .toolResult(meta)
        case .guidedGenDiagnostic(_, incompleteOutput: true):
            truncatedByBudget = true
            return .diagnostic(.guidedGenIncomplete)
        case .incompleteOutput(true):
            truncatedByBudget = true
            return .diagnostic(.incompleteOutput)
        case .guidedGenDiagnostic, .incompleteOutput:
            return .none
        case .prefillProgress(let processed, let total):
            return .prefillProgress(processed: processed, total: total)
        case .channel(let ch):
            return .channel(ch)
        }
    }
}
