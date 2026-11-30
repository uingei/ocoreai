// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// DegenerateMarginProbe.swift. Measure *why* a collapsed turn answers EOS.
///
/// `DegenerateTurn` detects the shape (1 token + `.eos` under a budget that asked for more);
/// this probes the log-probability margin between the chosen EOS and the best non-EOS candidate
/// at the collapse step. The measurement record — regimes, corrections, retractions — lives in
/// `CHANGELOG.md` (arm E, 10-23) and the dead mechanism stories in probe 30; quote from there.
///
/// It cannot ride the chat face: `ChatSession` has no `logProbabilities` path at the pinned
/// revision, so that knob would be a silent no-op. It re-enters upstream's observability seam
/// instead — `TokenIterator` + `generateLoopTask` inside `LogProbabilityTokenLoopHandler`, with
/// `includeStopToken: true` (the terminating step is otherwise structurally invisible).
///
/// Contract:
/// - Re-prepares the prompt the way `ChatSession` does — instructions on the leading `.system`
///   message, plus the same `[ToolSpec]`s the failed turn carried — and checks `fidelity` against
///   the turn's own `promptTokenCount`. `fidelity=UNVERIFIED` ⇒ its margins read as nothing.
/// - Prints `toolsCarried=N` so a schema-carrying `promptHash` is tellable from a blind one.
///   Media-bearing turns are skipped, not half-reconstructed.
/// - `OCOREAI_MARGIN_PROBE=1` fires it on already-degenerate turns; `all` fires it every std
///   turn, the only mode that can read a margin against a healthy outcome.
/// - Reconstruction ≠ live turn: no session KV, so the step-1 *regime* across boots is the
///   number worth chasing, never one margin.

import Foundation
import Logging
import MLX
import MLXLMCommon

enum DegenerateMarginProbe {
    /// Opt-in switch: the probe re-runs a generation, so it stays off unless a diagnostician
    /// (or `scripts/collapse-discriminators.sh`) asks for it explicitly.
    static var isEnabled: Bool {
        let mode = ProcessInfo.processInfo.environment["OCOREAI_MARGIN_PROBE"]
        return mode == "1" || mode == "all"
    }

    /// `OCOREAI_MARGIN_PROBE=all`. Measure healthy turns too, so margins can be paired with
    /// outcomes instead of only with collapses.
    static var runsOnEveryTurn: Bool {
        ProcessInfo.processInfo.environment["OCOREAI_MARGIN_PROBE"] == "all"
    }

    /// Sendable transport for the conversation the failed turn delivered.
    ///
    /// `Chat.Message` carries media arrays and is not `Sendable`, so it cannot cross into
    /// `ModelContainer.perform { }` (measured: `#RegionIsolation::SendingRisksDataRace`). This
    /// is the same snapshot trick the std path uses at `EngineInference.swift:4288`
    /// (`msgPairsSnapshot` → rebuild inside the closure).
    struct MessagePair: Sendable {
        let role: String
        let content: String
    }

    /// One generated step, reduced to what discriminates.
    struct Step: Sendable {
        let index: Int
        let chosenID: Int
        let chosenText: String
        let chosenLogProb: Double
        /// Best candidate that is not the chosen one (`nil` when the model offered no rival).
        let runnerUpID: Int?
        let runnerUpText: String?
        let margin: Double?
        /// Log-probability of this model's EOS token at this step, when it was in the top set.
        let eosLogProb: Double?
        let eosIsChosen: Bool
    }

    struct Report: Sendable {
        var attempted = false
        var promptTokens = -1
        var expectedPromptTokens = -1
        var fidelityMatched = false
        /// FNV-1a over the token ids actually fed to the model. `fidelity` compares a *count*,
        /// and a count cannot tell "identical bytes, different numerics" from "different bytes that
        /// happen to tokenize to the same length". The two have opposite fixes, and every margin
        /// number read so far was ambiguous between them (AGENTS.md invariant 2).
        var promptHash = "-"
        /// How many `ToolSpec` dictionaries went into `UserInput.tools` for this reconstruction.
        /// A count, not a boolean: the size of the set is what decides whether schema bytes are
        /// inside `promptHash`. Before this field existed, a tool turn and a bare turn emitted the
        /// same kind of hash and the difference between them was invisible rather than measured.
        var toolsCarried = 0
        /// Decoded prompt, kept only to be written out by `OCOREAI_MARGIN_DUMP=<dir>`. A hash
        /// says *that* boots differ; only the bytes say *where*, and measured 10-23 the same
        /// "identical" prompt produced four different hashes across ten cold boots.
        var promptText: String? = nil
        var steps: [Step] = []
        var failure: String? = nil
    }

    /// Runs `steps` greedy tokens over the same chat assembly the failed turn used.
    ///
    /// Media turns are skipped: reconstructing an `LMInput` with images/videos would need the
    /// processor path this probe does not own, and a half-reconstructed multimodal prompt would
    /// produce margins that describe nothing.
    static func run(
        container: MLXLMCommon.ModelContainer,
        instructions: String?,
        messagePairs: [MessagePair],
        hasMedia: Bool,
        /// The turn's declared tool surface, exactly as the std path handed it to `ChatSession`
        /// (`EngineInference.swift:3281`). Without it the reconstruction omits every schema byte,
        /// so `promptHash` cannot discriminate two requests that differ only in `tools[]`, which
        /// is exactly the question probe 32 asks. `[String: any Sendable]` is Sendable, so the
        /// array crosses into `container.perform` unchanged: no JSON round-trip, no re-keying, and
        /// therefore no chance of the probe sorting bytes that the live turn left unsorted.
        tools: [MLXLMCommon.ToolSpec]?,
        expectedPromptTokens: Int?,
        steps stepLimit: Int,
        baseParameters: MLXLMCommon.GenerateParameters,
        logger: Logger
    ) async -> Report {
        var report = Report()
        report.expectedPromptTokens = expectedPromptTokens ?? -1
        report.toolsCarried = tools?.count ?? 0
        if hasMedia {
            report.failure = "skipped: turn carried media, prompt reconstruction not owned here"
            return report
        }

        // Built once and frozen: the `perform` body runs on another executor, and Swift 6 rejects
        // a captured `var` there (measured: `#SendableClosureCaptures`).
        // Parity with the failed turn: start from the engine's own GenerateParameters, so the
        // KV-cache scheme, penalties, min_p and seed are the ones that actually ran, not the
        // defaults of a fresh struct. Two deliberate deltas: a short budget, and logprob
        // reporting (0 would report only the chosen token; the discriminator needs the rival).
        // `OCOREAI_MARGIN_NO_KV=1` drops the KV-cache configuration as the control arm.
        var mutableParameters = baseParameters
        mutableParameters.maxTokens = max(1, stepLimit)
        mutableParameters.temperature = 0
        mutableParameters.logProbabilities = 8
        if ProcessInfo.processInfo.environment["OCOREAI_MARGIN_NO_KV"] == "1" {
            mutableParameters.kvCache = nil
        }
        let parameters = mutableParameters
        let instructionsSnapshot = instructions
        let toolsSnapshot = tools

        do {
            let (stream, task, promptTokens, promptHash, promptText) = try await container.perform {
                context -> (
                    AsyncStream<MLXLMCommon.LogProbabilityGeneration<MLXLMCommon.Generation>>,
                    Task<Void, Never>, Int, String, String
                ) in
                // Rebuild the conversation inside the closure, with the instructions on a
                // leading .system message. What ChatSession does with its `instructions:`
                // channel, which this probe has to reproduce because it bypasses ChatSession
                // (see file header). Shared with the inference lanes, so a reconstruction and
                // a live prompt cannot drift apart and call the result `fidelity`.
                let rebuiltMessages = promptMessagesCarryingInstructions(
                    messagePairs.map { pair in
                        MLXLMCommon.Chat.Message(
                            role: MLXLMCommon.Chat.Message.Role(rawValue: pair.role) ?? .user,
                            content: pair.content)
                    },
                    instructions: instructionsSnapshot
                )

                let prepared = try await context.processor.prepare(
                    input: MLXLMCommon.UserInput(
                        prompt: .chat(rebuiltMessages),
                        processing: .init(),
                        tools: toolsSnapshot,
                        additionalContext: nil))
                let count = prepared.text.tokens.size
                let iterator = try MLXLMCommon.TokenIterator(
                    input: prepared,
                    model: context.model,
                    cache: nil,
                    state: nil,
                    parameters: parameters,
                    components: .init())
                let (innerStream, innerTask) = MLXLMCommon.generateLoopTask(
                    promptTokenCount: count,
                    modelConfiguration: context.configuration,
                    tokenizer: context.tokenizer,
                    iterator: iterator,
                    // The step that *ends* the turn is the step this probe exists to read, and it
                    // is off by default: upstream delivers a terminating stop token to the handler
                    // only on request, and hands it that step's log probabilities only under the
                    // same flag.
                    // anchor:mlx-swift-lm Libraries/MLXLMCommon/Evaluate.swift handler.receivesStopTokens
                    // anchor:mlx-swift-lm Libraries/MLXLMCommon/Evaluate.swift logProbabilities: includeStopToken
                    // anchor:mlx-swift-lm Libraries/MLXLMCommon/TokenLoopHandler.swift receivesStopTokens
                    // Left at default a collapsed reconstruction stops after step 1 and the
                    // terminating EOS carries no number. Measured 10-23: 25 of 95 probe turns
                    // reported exactly one step, and every one of them was a collapse.
                    includeStopToken: true,
                    handler: MLXLMCommon.LogProbabilityTokenLoopHandler(
                        MLXLMCommon.TextToolTokenLoopHandler(
                            tokenizer: context.tokenizer,
                            stopStrings: context.configuration.effectiveStopStrings,
                            format: context.configuration.toolCallFormat ?? .json)))
                // Identity of what was actually fed, not of what was asked for: this is the array
                // handed to `TokenIterator`, so a byte difference the accounting hides still shows.
                let fedIds = prepared.text.tokens.asArray(Int32.self)
                return (
                    innerStream, innerTask, count, Self.hash(fedIds),
                    context.tokenizer.decode(tokenIds: fedIds.map { Int($0) })
                )
            }

            report.attempted = true
            report.promptTokens = promptTokens
            report.promptHash = promptHash
            report.promptText = promptText
            if let dumpDir = ProcessInfo.processInfo.environment["OCOREAI_MARGIN_DUMP"],
                !dumpDir.isEmpty,
                let text = report.promptText
            {
                // One file per distinct prompt, so a run leaves exactly the set of variants it
                // actually produced and `diff` between two files names the varying lines.
                try? FileManager.default.createDirectory(
                    atPath: dumpDir, withIntermediateDirectories: true)
                let url = URL(fileURLWithPath: dumpDir).appendingPathComponent(
                    "prompt-\(promptHash).txt")
                if !FileManager.default.fileExists(atPath: url.path) {
                    try? text.write(to: url, atomically: true, encoding: .utf8)
                }
            }
            report.fidelityMatched =
                expectedPromptTokens != nil && expectedPromptTokens == promptTokens

            let tokenizer = await container.tokenizer
            var eosIDs = Set<Int>()
            for id in await container.configuration.eosTokenIds { eosIDs.insert(id) }
            if let eos = tokenizer.eosTokenId { eosIDs.insert(eos) }

            var stepIndex = 0
            for await event in stream {
                guard case .probability(let probabilities) = event else { continue }
                stepIndex += 1
                let chosen = probabilities.chosen
                let rival = probabilities.topLogProbabilities.first { $0.token != chosen.token }
                let eosEntry = probabilities.topLogProbabilities.first { eosIDs.contains($0.token) }
                report.steps.append(
                    Step(
                        index: stepIndex,
                        chosenID: chosen.token,
                        chosenText: decode(tokenizer: tokenizer, id: chosen.token),
                        chosenLogProb: Double(chosen.logProbability),
                        runnerUpID: rival?.token,
                        runnerUpText: rival.map { decode(tokenizer: tokenizer, id: $0.token) },
                        margin: rival.map { Double(chosen.logProbability - $0.logProbability) },
                        eosLogProb: eosEntry.map { Double($0.logProbability) },
                        eosIsChosen: eosIDs.contains(chosen.token)))
            }
            _ = await task.value
            log(report, convKey: "margin", logger: logger)
        } catch {
            report.failure = String(describing: error)
            logger.warning(
                "Degenerate margin probe failed — \(report.failure ?? "?") (the collapse stays unexplained; nothing here was measured)"
            )
        }
        return report
    }

    private static func decode(tokenizer: MLXLMCommon.Tokenizer, id: Int) -> String {
        tokenizer.decode(tokenIds: [id])
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\"", with: "'")
    }

    /// One line, so a probe can grep it and a human can read the discriminator without a parser.
    ///
    /// Built as a pure function of the report rather than inline in `log`: `toolsCarried` is the
    /// field that tells a reader whether `promptHash` covers schema bytes at all, and a value that
    /// decides how the rest of the line must be read has to be gated where it is published, not
    /// only consumed by the probe that greps it (AGENTS.md invariant 1). Factoring the format out
    /// costs a signature and buys a test that needs no GPU.
    static func logLine(_ report: Report, convKey: String) -> String {
        let fidelity =
            report.fidelityMatched
            ? "match" : "UNVERIFIED(\(report.promptTokens) vs \(report.expectedPromptTokens))"
        let steps = report.steps.map { step in
            let rival = step.runnerUpText.map { "'\($0)' id=\(step.runnerUpID ?? -1)" } ?? "none"
            let margin = step.margin.map { String(format: "%.4f", $0) } ?? "-"
            let eos = step.eosLogProb.map { String(format: "%.3f", $0) } ?? "out-of-top"
            return
                "step\(step.index) chose '\(step.chosenText)' id=\(step.chosenID) lp=\(String(format: "%.4f", step.chosenLogProb)) rival=\(rival) margin=\(margin) eos=\(eos) eosChosen=\(step.eosIsChosen)"
        }.joined(separator: " | ")
        return
            "Degenerate margin probe [\(convKey)] promptTokens=\(report.promptTokens) fidelity=\(fidelity) promptHash=\(report.promptHash) toolsCarried=\(report.toolsCarried) temperature=0 :: \(steps)"
    }

    static func log(_ report: Report, convKey: String, logger: Logger) {
        guard report.attempted else { return }
        let line = logLine(report, convKey: convKey)
        logger.info("\(line)")
    }

    /// FNV-1a (64-bit) over token ids. Cheap, allocation-free, and stable across processes, so
    /// boots that fed identical bytes share a hash and boots that did not can never collide into
    /// the same group by accident of length.
    static func hash(_ ids: [Int32]) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for id in ids {
            var v = UInt64(bitPattern: Int64(id))
            for _ in 0 ..< 8 {
                h ^= v & 0xff
                h = h &* 0x100_0000_01b3
                v >>= 8
            }
        }
        return String(format: "%016llx", h)
    }
}
