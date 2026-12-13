// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
// TurnAccumulatorTests. The reducer every face consumes the engine stream through, pinned at
// the facts the eleven per-face copies used to each re-derive (and two of them got wrong):
// the 10-18 dropped-tool-call bug, the reasoning-leak bug, the estimate-over-engine-truth
// bug. These are wire-visible facts (a client reads exactly these numbers), so they are
// asserted as exact values, and the file floors each regression by name.
import Foundation
import Testing

@testable import ocoreai

private func done(
    _ reason: StopReason = .eos,
    tokens: Int? = nil,
    prompt: Int? = nil,
    cached: Int? = nil,
    reasoningTokens: Int? = nil
) -> InferenceEvent.Kind {
    .done(
        reason, tokenCount: tokens, promptTokenCount: prompt,
        reasoningTokenCount: reasoningTokens, cachedPromptTokens: cached)
}

private func toolCall(_ id: String, _ name: String) -> InferenceEvent.Kind {
    .toolCall(
        ToolCall(id: id, type: "function", function: ToolCallFunction(name: name, arguments: "{}")))
}

struct TurnAccumulatorTests {

    @Test("text accumulates, reasoning never merges into it, counts are per-event until .done")
    func channelsAndCounts() {
        var acc = TurnAccumulator()
        #expect(acc.consume(.text("Hello ")) == .text("Hello "))
        #expect(acc.consume(.reasoning("think")) == .reasoning("think"))
        #expect(acc.consume(.text("world")) == .text("world"))
        #expect(acc.text == "Hello world")
        #expect(acc.reasoning == "think")
        // Per-event tally: text and reasoning each count, before any engine truth.
        #expect(acc.outputTokenCount == 3)
        _ = acc.consume(done(tokens: 42))
        // Engine truth overwrites the tally (a `.text` chunk is one-or-more tokens).
        #expect(acc.outputTokenCount == 42)
        #expect(acc.lastStopReason == .eos)
    }

    @Test(".done with a nil token count keeps the per-event tally, does not zero it")
    func nilTokenCountKeepsTally() {
        var acc = TurnAccumulator()
        _ = acc.consume(.text("a"))
        _ = acc.consume(.text("b"))
        _ = acc.consume(done(tokens: nil))
        #expect(acc.outputTokenCount == 2)
    }

    @Test("multi-pass .done: first measured prompt survives a later pass reporting nil")
    func promptTokenPreservation() {
        var acc = TurnAccumulator()
        _ = acc.consume(done(prompt: 774, cached: 100))
        _ = acc.consume(done(.maxTokens, prompt: nil, cached: 64))
        // The tool-loop's second pass has no .info; it must not erase pass 1's measurement.
        #expect(acc.observedPromptTokens == 774)
        // Cached and stop reason are last-pass truth.
        #expect(acc.observedCachedPromptTokens == 64)
        #expect(acc.lastStopReason == .maxTokens)
    }

    @Test("every tool call of a turn is collected — the 10-18 drop regression")
    func toolCallsAppend() {
        var acc = TurnAccumulator()
        _ = acc.consume(toolCall("a", "get_weather"))
        _ = acc.consume(toolCall("b", "read_file"))
        if case .toolCall(let tc) = acc.consume(toolCall("c", "write_file")) {
            #expect(tc.function.name == "write_file")
        } else {
            Issue.record("toolCall delta must carry the call")
        }
        #expect(acc.toolCalls.map(\.id) == ["a", "b", "c"])
    }

    @Test(".error surfaces as engineError with the engine's own words, never as text")
    func engineErrorIsolation() {
        var acc = TurnAccumulator()
        _ = acc.consume(.text("partial"))
        let delta = acc.consume(.error("metal: out of memory"))
        #expect(delta == .engineError("metal: out of memory"))
        #expect(acc.sawEngineError)
        #expect(acc.text == "partial")  // the message is not answer content
    }

    @Test("all three truncation signals fold into truncatedByBudget; a clean .eos end stays silent")
    func diagnostics() {
        var acc = TurnAccumulator()
        #expect(
            acc.consume(.guidedGenDiagnostic(grammarTerminated: false, incompleteOutput: true))
                == .diagnostic(.guidedGenIncomplete))
        #expect(acc.truncatedByBudget)
        var quiet = TurnAccumulator()
        #expect(
            quiet.consume(.guidedGenDiagnostic(grammarTerminated: true, incompleteOutput: false))
                == .none)
        #expect(!quiet.truncatedByBudget)
        var incomplete = TurnAccumulator()
        #expect(incomplete.consume(.incompleteOutput(true)) == .diagnostic(.incompleteOutput))
        #expect(incomplete.truncatedByBudget)
        #expect(incomplete.consume(.incompleteOutput(false)) == .none)
        // Unguided lane: budget exhaustion arrives only as the .done stop reason. Before this
        // fold the GUI showed an empty bubble for a reasoning-starved turn (the eval creative
        // pair's signature); the wire already said `length`, the GUI said nothing.
        var cut = TurnAccumulator()
        _ = cut.consume(done(.maxTokens))
        #expect(cut.truncatedByBudget)
        var ended = TurnAccumulator()
        _ = ended.consume(done(.eos))
        #expect(!ended.truncatedByBudget)
    }

    @Test("token ids accumulate for faces that detokenize themselves")
    func tokenIDs() {
        var acc = TurnAccumulator()
        _ = acc.consume(.token(7))
        _ = acc.consume(.token(9))
        #expect(acc.tokenIDs == [7, 9])
        #expect(acc.outputTokenCount == 2)
        #expect(acc.text == "")
    }

    @Test("tool results, prefill progress and channel events reach the face as deltas")
    func forwardedEvents() {
        var acc = TurnAccumulator()
        let meta = ToolResultMeta(
            id: "c1", name: "write_file", resultSummary: "OK", durationMs: 12, failure: nil)
        #expect(acc.consume(.toolResult(meta)) == .toolResult(meta))
        #expect(acc.toolResults.count == 1)
        #expect(
            acc.consume(.prefillProgress(processed: 40, total: 100))
                == .prefillProgress(processed: 40, total: 100))
        #expect(acc.consume(.channel(.gpu)) == .channel(.gpu))
    }
}
