// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// EngineInference.swift. Inference execution as EnginePool extension
///
/// Contains ``doInference`` and ``_runInference``. The heavy inference
/// runners that execute off-actor in background Tasks. Split from
/// EnginePool.swift so the actor's core orchestration stays lean.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Logging
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon
import MLXVLM

#if canImport(CoreAI)
import CoreAI
#endif

/// One-shot box carrying the execution-window start `ToolRegistry.call` reports after the
/// approval decision, so a tool card's duration is the tool's time, not the human's.
/// Written once inside the awaited `call` and read only after it returns. The `await` is
/// the happens-before edge, which is the whole Sendable justification for this unchecked box.
private final class ExecStartBox: @unchecked Sendable {
    var instant: ContinuousClock.Instant?
}

// MARK: - FoundationModels integration (macOS 27+)
//
// Imports MLXFoundationModels so we can access capability gates,
// ToolCallingMode, ConfigurationResolver, and Executor logic from
// the MLXLanguageModel.respond() pipeline while preserving our
// SSE streaming, SessionPool, and MTP speculative decoding.
#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import MLXFoundationModels
import FoundationModels
#endif

/// The prompt a lane builds for itself, with this turn's instructions in front of it.
///
/// Upstream `ChatSession` keeps its `instructions` out of the message feed. They ride the
/// template render as a separate input, and these lanes filter every `system` role out of the
/// feed they build (`nonSystemMessages`) so the text can be handed to ChatSession on its
/// own. A lane that prepares its own `LMInput` around ChatSession and skips this prepend
/// feeds the conversation and drops the instructions: measured 11-01 on a resident
/// checkpoint, a plain turn whose assembled prompt was 814 tokens reported 24 and answered
/// as if no instructions had been sent, while the identical instruction placed in the user
/// turn moved the answer from `4` to `"7"`. The guided lane dropped them too while its
/// reported count still included them. The lie probe 15 §1 exists to catch. One home for
/// the rule, and `DegenerateMarginProbe` calls it as well: a reconstruction of the live
/// prompt that prepends differently cannot report `fidelity` honestly.
func promptMessagesCarryingInstructions(
    _ messages: [Chat.Message],
    instructions: String?
) -> [Chat.Message] {
    guard let instructions, !instructions.isEmpty else { return messages }
    // Never a second copy: a feed that already opens with a system turn carries them.
    guard messages.first?.role != .system else { return messages }
    return [Chat.Message(role: .system, content: instructions)] + messages
}

// Phase-probe arithmetic: Duration to milliseconds. Both components are required, and the
// remainder must be scaled to milliseconds; dividing it by 10^9 (as this line first did)
// reports nanoseconds beside a seconds term, which is how the 10-13 probe printed values
// like "421375ms" for what took 0.42 ms. Matches TimingHooks.overallMs (Profiling).
nonisolated func elapsedMs(_ d: Duration) -> Int {
    let c = d.components
    return Int(c.seconds) * 1_000 + Int(c.attoseconds / 1_000_000_000_000_000)
}

// P-S2: Fetch perception context via MainActor to bridge @MainActor PerceptionEngine into
// the nonisolated inference body. String result is trivially Sendable. Safe to capture in
// @Sendable closures. Zero captures, so it lives at file scope, not nested in the host.
func fetchPerceptionContext() async -> String {
    await MainActor.run {
        PerceptionEngine.shared.contextText()
    }
}

/// id → name from the turn's own assistant `tool_calls`, so a tool result carries
/// the name the model called even when the client sends none (Anthropic's
/// tool_result has no name field at all). A caller-supplied `name` wins; this
/// is the correlation rung below it, never a second truth.
nonisolated func toolResultNamesByID(in messages: [Message]) -> [String: String] {
    var names: [String: String] = [:]
    for message in messages where message.role == "assistant" {
        for call in message.toolCalls ?? [] {
            names[call.id] = call.function.name
        }
    }
    return names
}

/// Wire-JSON tool arguments → plain `Sendable` JSON values, the object shape the chat
/// template reads (`arguments` as an object, not a string). One home for both feeds: the
/// engine lane reaches it through ``mLXToolCall``, the count seam through
/// ``countTemplateDicts``. Unparseable input yields an empty object — a count never
/// invents tokens for bytes it cannot read.
nonisolated func sendableJSONArguments(from string: String) -> [String: any Sendable] {
    func dict(_ obj: [String: Any]) -> [String: any Sendable] {
        obj.mapValues(value)
    }
    func value(_ v: Any) -> any Sendable {
        switch v {
        case let s as String: return s
        case let d as Double: return d
        case let i as Int: return i
        case let b as Bool: return b
        case let nested as [String: Any]: return dict(nested)
        case let arr as [Any]: return arr.map(value) as [any Sendable]
        default: return "null"
        }
    }
    let data = string.data(using: .utf8) ?? Data()
    guard
        let obj = try? JSONSerialization.jsonObject(with: data, options: [])
            as? [String: Any]
    else {
        return [:]
    }
    return dict(obj)
}

/// Convert ocoreai ``ToolCall`` to upstream MLXLMCommon ``ToolCall``.
/// Top-level free function so it doesn't capture EnginePool self. Avoids
/// Canonical identity of an assistant message's tool payload for the session pool's
/// prefix ledger (``MessageHistoryKey/toolHash``). Read from the wire DTO: the arguments
/// ride as the caller's raw JSON string, so the fingerprint is byte-stable across turns
/// and processes (a reparsed dictionary would order non-deterministically). A caller
/// that echoes a delivered call back verbatim produces the identical string.
nonisolated func mlxToolCallIdentity(_ calls: [ToolCall]) -> String {
    "calls|"
        + calls.map { "\($0.id)|\($0.function.name)|\($0.function.arguments)" }
        .joined(separator: ";")
}

/// The tool-result counterpart: id correlates the call, name is rendered by templates
/// that label the result (upstream `Chat.Message.tool` carries it).
nonisolated func mlxToolResultIdentity(id: String, name: String?) -> String {
    "result|\(id)|\(name ?? "")"
}

/// Sendable taint in the inference body closure for WiredMemoryTicket.
nonisolated func mLXToolCall(from tc: ToolCall) -> MLXLMCommon.ToolCall {
    MLXLMCommon.ToolCall(
        function: MLXLMCommon.ToolCall.Function(
            name: tc.function.name,
            arguments: sendableJSONArguments(from: tc.function.arguments)
        ),
        id: tc.id
    )
}

/// The MTP lane's message list in a form that crosses the `perform` boundary.
/// `[Chat.Message]` is non-Sendable and its `Tool` metadata is unreadable outside
/// the upstream module, so a `(role, content)` snapshot re-sent tool results with
/// their `tool_call_id`/`name` and assistant turns with their `tool_calls` stripped.
/// `chatMessage` is the one place a pair becomes a message again.
nonisolated struct MTPMessagePair: Sendable {
    let role: String
    let content: String
    var toolCallID: String?
    var name: String?
    var toolCalls: [MLXLMCommon.ToolCall]?

    init(
        role: String, content: String,
        toolCallID: String? = nil, name: String? = nil,
        toolCalls: [MLXLMCommon.ToolCall]? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.name = name
        self.toolCalls = toolCalls
    }

    var chatMessage: Chat.Message {
        let messageRole = Chat.Message.Role(rawValue: role) ?? .system
        switch messageRole {
        case .tool:
            return Chat.Message.tool(content, id: toolCallID, name: name)
        case .assistant where toolCalls != nil:
            return Chat.Message.assistant(content, toolCalls: toolCalls)
        default:
            return Chat.Message(role: messageRole, content: content)
        }
    }
}

/// The wire history enters the MTP lane as pairs. Index pairing is sound because
/// `rendered` is a pure map over `wire`. The only mutation between them,
/// `attachPerceptionMedia`, adds media to an existing message, never a message.
/// Metadata reads from the wire DTO because upstream's `Chat.Message.Tool` is
/// write-only outside its module.
nonisolated func mtpMessagePairs(
    from wire: [Message], rendered: [Chat.Message], names: [String: String]
) -> [MTPMessagePair] {
    zip(wire, rendered).map { dto, msg in
        switch msg.role {
        case .tool:
            let tid = dto.toolCallID
            return MTPMessagePair(
                role: msg.role.rawValue, content: msg.content, toolCallID: tid,
                name: tid.flatMap { dto.name ?? names[$0] })
        case .assistant where dto.toolCalls?.isEmpty == false:
            return MTPMessagePair(
                role: msg.role.rawValue, content: msg.content,
                toolCalls: dto.toolCalls?.map { mLXToolCall(from: $0) })
        default:
            return MTPMessagePair(role: msg.role.rawValue, content: msg.content)
        }
    }
}

/// Upstream's ChatSession restart-loop shape (`.assistant("", toolCalls:)` ahead of the
/// first dispatched result): the assistant turn that emitted the calls enters the history
/// before any result answers them, so the next iteration's template renders paired tool blocks.
nonisolated func mtpToolBoundaryHistory(
    pairs: [MTPMessagePair],
    answerText: String,
    toolCalls: [MLXLMCommon.ToolCall]
) -> [MTPMessagePair] {
    var updated = pairs
    updated.append(
        MTPMessagePair(
            role: Chat.Message.Role.assistant.rawValue,
            content: answerText,
            toolCalls: toolCalls))
    return updated
}

/// Every tool result must answer a call an earlier assistant turn of the same history
/// made. Returns the first orphaned `tool_call_id`, nil when sound. The shape the loop
/// records so a lost calling turn cannot ride into a template silently.
nonisolated func mtpHistoryOrphan(_ pairs: [MTPMessagePair]) -> String? {
    var answered: Set<String> = []
    for pair in pairs {
        if pair.role == Chat.Message.Role.assistant.rawValue, let calls = pair.toolCalls {
            for call in calls {
                if let id = call.id { answered.insert(id) }
            }
        } else if pair.role == Chat.Message.Role.tool.rawValue {
            let id = pair.toolCallID ?? "<nil>"
            if !answered.contains(id) { return id }
        }
    }
    return nil
}

/// Terminal stop reason of the MTP tool loop. The loop leaves three ways: the model
/// stopped calling, a call stalled, or the round cap was spent with a dispatched result
/// the model never read. A cap cut the turn on the harness's authority, so its terminal is
/// the cap word (`.maxTokens` renders `finish_reason: length` / `stop_reason: max_tokens`
/// and folds into `truncatedByBudget`); reusing the last pass's natural stop would claim
/// a completion the turn was never allowed.
nonisolated func mtpLoopTerminalStopReason(
    lastStopReason: StopReason?, endedOnRoundCap: Bool
) -> StopReason {
    endedOnRoundCap ? .maxTokens : (lastStopReason ?? .maxTokens)
}

extension EnginePool {
    // MARK: - Denial honesty (tool-result contract)

    /// The text a failed/denied tool call returns to the model. A denial
    /// means the operation NEVER happened. Small models read the
    /// tool-result block as their only memory of the call and have been
    /// observed claiming completion over an empty filesystem (observed
    /// 10-08, gemma-1.5B headless: "已创建文件…遇到 hook denial"). The
    /// wording is an explicit negative instruction in both languages the
    /// model may answer in, so recovery narrates reality instead of
    /// inventing one. Prefix stays `[tool_error:` on every branch. Wire
    /// contract pinned by FMToolErrorRecoveryTests (FM path mirrors it).
    /// The one place that decides whether a tool verdict ends the turn.
    ///
    /// Kept as a pure function so both lanes and the tests ask the same question: the MTP
    /// loop owns its iteration and breaks on true; the std lane does not own upstream's
    /// `restart` loop, so there it can only be wording (see CHANGELOG `loop-stall` for
    /// what a hard stop there would still cost on the wire).
    static func isTerminalStall(_ error: Error) -> Bool {
        if case ToolError.loopStalled = error {
            return true
        }
        return false
    }

    /// The one place that stops a turn the model will not stop.
    ///
    /// A budget refusal is wording, like a stall: the model gets one round to write its closing
    /// answer, and that answer reaches the wire whole. A model that calls again right after being
    /// refused is not short of information, so the lane raises its own cancellation and the turn
    /// ends on the harness's authority — with the tool card naming the ceiling. Without this the
    /// person's Stop button is the only exit from a runaway on the std lane, which owns no loop.
    @discardableResult
    static func enforceTurnBudget(_ error: Error, cancellation: InferenceCancellation) -> Bool {
        guard case ToolError.turnBudgetExhausted(let attempts, _) = error,
            TurnBudget.stopsTurn(attempts: attempts)
        else { return false }
        cancellation.cancel()
        return true
    }

    static func toolRecoveryText(for error: Error) -> String {
        let denied: Bool
        if case ToolError.denied = error {
            denied = true
        } else {
            denied = false
        }
        let reason = error.localizedDescription
        if Self.isTerminalStall(error) {
            // A stall is not a failure to retry: the generic branch below ends in
            // "retry differently", which is the sentence that kept a real run spinning
            // for tens of identical refusals. Terminal wording, terminal instruction.
            return
                "[tool_error: \(reason)] NOT executed, and it will not run again this turn. "
                + "Do NOT call any tool again. Do NOT claim you created, wrote, ran, or read "
                + "anything you do not already have. Answer the user now with what you have, "
                + "or say plainly what you could not do."
        }
        if case ToolError.turnBudgetExhausted(let attempts, let cap) = error {
            return "[tool_error: \(reason)] " + TurnBudget.refusalLine(attempts: attempts, cap: cap)
        }
        if denied {
            return
                "[tool_error: \(reason)] NOT executed. NOTHING was created, run, or changed — nothing exists. Do NOT claim you created, wrote, ran, or did anything. Tell the user plainly it was denied, then propose a next step."
        }
        return
            "[tool_error: \(reason)] FAILED — its effects do not exist. Verify before claiming success; retry differently or tell the user what failed."
    }

    // MARK: - Entry Points (TaskGroup dispatch)

    /// Start inference, returning an ``AsyncThrowingStream`` the caller consumes.
    func doInference(
        modelId: String,
        input: [Int32],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        cancellation: InferenceCancellation = .none,
    ) -> AsyncThrowingStream<InferenceEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { [self] in
                let deadline = ContinuousClock.now + .seconds(config.inferenceTimeoutSeconds)
                // P0-2 fix: tracker, register, and cleanup inside group eliminates race window
                let tracker = Task<Void, Never> {
                    await self._runInference(
                        modelId: modelId,
                        input: input,
                        messages: nil,
                        sampling: sampling,
                        options: options,
                        metrics: metrics,
                        continuation: continuation,
                        cancellation: cancellation,
                    )
                    ()
                }
                await registerTrackedTask(tracker)
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await tracker.value
                    }
                    group.addTask {
                        // Single-shot watchdog: sleep until deadline once, then cancel.
                        // Replaces the previous 500ms polling loop which woke up 600+ times
                        // per 300s request. Pure CPU waste for a single deadline check.
                        do { try await Task.sleep(until: deadline, clock: .continuous) } catch {}
                        cancellation.cancel()
                    }
                }
                await removeTrackedTask(tracker)
            }
        }
    }

    /// MLX-specific inference entry. Accepts messages directly.
    func doInferenceMLX(
        modelId: String,
        messages: [Message],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        conversationId: String? = nil,
        cancellation: InferenceCancellation = .none,
        turnToken: String? = nil,
    ) -> AsyncThrowingStream<InferenceEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { [self] in
                let deadline = ContinuousClock.now + .seconds(config.inferenceTimeoutSeconds)
                // P0-2 fix: tracker, register, and cleanup outside group eliminates race window
                let tracker = Task<Void, Never> {
                    await self._runInferenceWithMessages(
                        modelId: modelId,
                        messages: messages,
                        sampling: sampling,
                        options: options,
                        metrics: metrics,
                        continuation: continuation,
                        conversationId: conversationId,
                        cancellation: cancellation,
                        callerTurnToken: turnToken,
                    )
                    ()
                }
                await registerTrackedTask(tracker)
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await tracker.value
                    }
                    group.addTask {
                        // Single-shot watchdog: sleep until deadline once, then cancel.
                        // Replaces the previous 500ms polling loop which woke up 600+ times
                        // per 300s request. Pure CPU waste for a single deadline check.
                        do { try await Task.sleep(until: deadline, clock: .continuous) } catch {}
                        cancellation.cancel()
                    }
                }
                await removeTrackedTask(tracker)
            }
        }
    }

    // MARK: - Internal Runners

    private func _runInference(
        modelId: String,
        input: [Int32],
        messages: [Message]?,
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        cancellation: InferenceCancellation = .none,
    ) async {
        guard let loaded = loadedModels[modelId] else {
            continuation.yield(.init(kind: .error("Model not loaded: \(modelId)")))
            continuation.finish()
            return
        }

        let tokenCount = input.count
        if tokenCount > loaded.modelConfig.maxContextLength {
            continuation.yield(
                .init(
                    kind: .error(
                        "Input \(tokenCount) exceeds max context \(loaded.modelConfig.maxContextLength)",
                    )))
            continuation.finish()
            return
        }

        metrics.promptTokenCount = tokenCount
        metrics.start()

        // Capacity, not failure: queue briefly, and only then put the busy marker on the
        // channel. The handler maps that marker to 429 + Retry-After, never a 500.
        let busyWait = EngineBusySignal.wait
        let queuedAtNs = DispatchTime.now().uptimeNanoseconds
        guard await loaded.acquireInference(waiting: busyWait) else {
            logger.warning(
                "Engine busy — refused after \(busyWait.components.seconds)s queued (queue=\(EngineBusySignal.envWait)=0 refuses immediately)"
            )
            EngineBusySignal.logRefused(face: "completions")
            continuation.yield(.init(kind: .error(EngineBusySignal.message)))
            continuation.finish()
            return
        }
        let waitedMs = Int((DispatchTime.now().uptimeNanoseconds - queuedAtNs) / 1_000_000)
        if waitedMs >= 1 {
            EngineBusySignal.logQueued(waitMs: waitedMs, face: "completions")
        }
        defer { loaded.releaseInference() }

        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *) {
            // CoreAI constrained decoding. Grammar requests stay on CoreAI path.
            // CoreAI is CoreAI, MLX is MLX, no cross-framework fallback.
            do {
                let engine = try await loaded.getCachedEngine()
                // Grammar request → route to the constrained path by ENGINE
                // CAPABILITY, aligned with upstream coreai-models
                // `CoreAILanguageModel.respondConstrained`:
                //  ConstrainedGenerationCapable (GPU pipelined, #170)
                //     → PipelinedConstrainedDecodingStrategy
                //       (xgrammar bitmask applied inside the MPSGraph sampler
                //        on GPU, no ~296KB logits CPU round-trip per token)
                //  otherwise
                //     → sequential _runConstrainedDecoding (CPU bitmask loop)
                if options.grammarSchema != nil || options.useGuidedGeneration {
                    if let pipeline = engine as? any ConstrainedGenerationCapable {
                        // GPU pipelined constrained decoding (#170). Dispatched
                        // by capability so dynamic-structure models (auto →
                        // pipelined) keep their grammar constraints.
                        await _runPipelinedConstrainedDecoding(
                            engine: pipeline,
                            modelId: modelId,
                            messages: messages,
                            input: input,
                            sampling: sampling,
                            options: options,
                            metrics: metrics,
                            continuation: continuation,
                            cancellation: cancellation
                        )
                        return
                    }
                    // Capability unavailable. Sequential constrained loop
                    // (unchanged pre-#170 behavior for non-GPU engines).
                    if let sequential = engine as? CoreAISequentialEngine {
                        await _runConstrainedDecoding(
                            engine: sequential,
                            modelId: modelId,
                            messages: messages,
                            input: input,
                            sampling: sampling,
                            options: options,
                            metrics: metrics,
                            continuation: continuation,
                            cancellation: cancellation
                        )
                        return
                    }
                    // #248 (coreai-models 3e172fb). SupportsLogits engines
                    // (static-shape etc.) that are neither GPU-capable nor
                    // Sequential get the engine-agnostic strategy:
                    // `generate(includeLogits:true) → output.logits` per step,
                    // mask → sample → accept. The in-tree
                    // `ConstrainedDecodingStrategy` (derived from coreai-models
                    // `GuidedGeneration/ConstrainedDecodingStrategy.swift`, the
                    // exact component #248 added) fulfils this on any
                    // InferenceEngine whose `generate` prefix-reuses KV state,
                    // StaticShape's `history.resolve` contract.
                    if engine.supportsLogits {
                        await _runLegacyConstrainedDecoding(
                            engine: engine,
                            modelId: modelId,
                            messages: messages,
                            input: input,
                            sampling: sampling,
                            options: options,
                            metrics: metrics,
                            continuation: continuation,
                            cancellation: cancellation
                        )
                        return
                    }
                    // Engine exposes no per-step logits. Neither the GPU-
                    // bitmask path nor the CPU-logit fallback is possible.
                    // Loud refusal only: never silently drop the grammar and
                    // present unconstrained output as constrained.
                    let unsupportedVariant = String(describing: type(of: engine))
                    logger.error(
                        "Grammar constrained request but engine \(unsupportedVariant) does not support per-step logits for constrained decoding — refusing to silently drop grammar constraints (upstream coreai-models #248 era); request aborted, not degraded to unconstrained generation."
                    )
                    continuation.yield(
                        .init(
                            kind: .error(
                                InferenceError.guidedGenerationFailed(
                                    "Engine '\(unsupportedVariant)' cannot apply this grammar constraint (per-step logits unavailable). Refusing to generate without the requested schema. Use a model on a CoreAISequentialEngine or ConstrainedGenerationCapable path, or drop the grammar schema."
                                ).errorDescription
                                    ?? "Grammar constraint not supported by this engine"
                            )))
                    continuation.finish()
                    return
                }

                // upstream CoreAILanguageModel.Executor.respondVanilla() pipeline:
                //  token stream → detokenize deltas → ThinkTagParser → ToolCallParser
                //  → .text / .reasoning / .toolCall events
                // We replicate that segmentation here so CoreAI path no longer
                // bypasses reasoning segmentation and tool-call detection.
                // Upstream: ThinkTagParser defaults to ``; open/close
                // markers come from `detectThinkingFormat(using:)`, which feeds the
                // `ThinkTagParser` the generation loop builds. Use upstream defaults
                // unless model-specific detection is available.
                // Detect primedInside: Qwen3-thinking / DeepSeek-R1 prefill the opening
                // delimiter into the prompt, so the first generated token is already
                // reasoning content. Without this, the entire thought block is misrouted
                // to .text events.
                // Upstream coreai-models `ThinkTagParser` defaults and the
                // Qwen3.5 chat template both use the short `think`/`think` markers
                // (byte-verified: 3c 74 68 69 6e 6b 3e / 3c 2f 74 68 69 6e 6b 3e).
                let openMarker = "<think" + ">"
                let closeMarker = "</think" + ">"
                let primedInside: Bool
                do {
                    let tailPrompt = try await detokenize(modelId: modelId, tokens: input)
                    primedInside = ThinkTagParser.promptEndsInsideReasoning(
                        renderedPromptTail: tailPrompt,
                        openMarker: openMarker,
                        closeMarker: closeMarker
                    )
                } catch {
                    primedInside = false
                    logger.warning(
                        "CoreAI primedInside detection failed — defaulting to false: \(error.localizedDescription)"
                    )
                }
                var thinkParser = ThinkTagParser(
                    open: openMarker,
                    close: closeMarker,
                    primedInside: primedInside
                )
                var toolParser = ToolCallParser()
                var accumulatedTokens: [Int32] = []
                // Track reasoning characters for accurate reasoningTokenCount reporting
                // (CoreAI path doesn't provide per-token reasoning boundaries.)
                var accumulatedReasoningChars = 0
                // Decode in batches to reduce detokenize overhead. Mirrors MLX path
                // batch detokenize strategy (`decodeBatchSize` in `ChatHandler`).
                let decodeBatchSize = 8
                // Native stop sequence detection, no MLX fallback needed.
                // upstream CoreAIExecutor.respondVanilla() does the same text-level check
                // after each detokenize step (StopSequences.matches on decoded span).
                let stopSequences = sampling.stopSequences ?? []

                // Generate token stream. Store in genSequence to avoid shadowing stdlib `sequence`
                let genSequence = try await engine.generate(
                    with: input,
                    samplingConfiguration: sampling,
                    inferenceOptions: options
                )

                do {
                    var streamCancelled = false
                    var effectiveStopReason: StopReason? = nil
                    do {
                        for try await output in genSequence {
                            if Task.isCancelled || cancellation.isCancelled {
                                streamCancelled = true
                                break
                            }
                            let tokenId = output.tokenId
                            accumulatedTokens.append(tokenId)
                            metrics.incrementGenerated()
                            if metrics.generatedTokenCount == 1 {
                                metrics.firstTokenMs = metrics.overallMs
                            }

                            // Decode batch when aligned
                            guard accumulatedTokens.count % decodeBatchSize == 0
                            else { continue }

                            // Detokenize batch + run through parser pipeline (inline, no local closure)
                            do {
                                let decoded: String = try await detokenize(
                                    modelId: modelId,
                                    tokens: accumulatedTokens
                                )

                                // Stop sequence detection. Check decoded text before feeding parsers
                                // (aligned with upstream StopSequences text-level check after each detokenize)
                                if let hit = Self.firstMatchStopSequence(
                                    in: decoded, sequences: stopSequences)
                                {
                                    let preStop = String(decoded[decoded.startIndex ..< hit.offset])
                                    if !preStop.isEmpty {
                                        accumulatedReasoningChars += Self.yieldParserEvents(
                                            preStop,
                                            thinkParser: &thinkParser,
                                            toolParser: &toolParser,
                                            continuation: continuation
                                        )
                                    }
                                    effectiveStopReason = .stopSequence
                                    accumulatedTokens = []
                                    break
                                }

                                accumulatedReasoningChars += Self.yieldParserEvents(
                                    decoded,
                                    thinkParser: &thinkParser,
                                    toolParser: &toolParser,
                                    continuation: continuation
                                )
                            } catch {
                                logger.warning(
                                    "CoreAI batch detokenize failed (size=\(accumulatedTokens.count)): \(error.localizedDescription)"
                                )
                            }
                            accumulatedTokens = []
                        }
                    } catch {
                        // Flush residual tokens before error
                        if !accumulatedTokens.isEmpty {
                            do {
                                let decoded = try await detokenize(
                                    modelId: modelId,
                                    tokens: accumulatedTokens
                                )
                                accumulatedReasoningChars += Self.yieldParserEvents(
                                    decoded,
                                    thinkParser: &thinkParser,
                                    toolParser: &toolParser,
                                    continuation: continuation
                                )
                            } catch {
                                logger.warning(
                                    "CoreAI residual detokenize failed: \(error.localizedDescription)"
                                )
                            }
                            accumulatedTokens = []
                        }
                        continuation.yield(
                            .init(
                                kind: .error(
                                    InferenceError.guidedGenerationFailed("generation failed")
                                        .errorDescription ?? "error")))
                        return
                    }

                    // Flush residual tokens
                    if !accumulatedTokens.isEmpty {
                        do {
                            let decoded = try await detokenize(
                                modelId: modelId,
                                tokens: accumulatedTokens
                            )
                            accumulatedReasoningChars += Self.yieldParserEvents(
                                decoded,
                                thinkParser: &thinkParser,
                                toolParser: &toolParser,
                                continuation: continuation
                            )
                        } catch {
                            logger.warning(
                                "CoreAI residual detokenize failed: \(error.localizedDescription)")
                        }
                        accumulatedTokens = []
                    }

                    // Flush parsers. Emit held-back buffers
                    for thinkEvent in thinkParser.flush() {
                        switch thinkEvent {
                        case .reasoning(let segText):
                            accumulatedReasoningChars += segText.utf8.count
                            continuation.yield(.init(kind: .reasoning(segText)))
                        case .text(let segText):
                            for toolEvent in toolParser.consume(segText) {
                                switch toolEvent {
                                case .text(let plainText):
                                    continuation.yield(.init(kind: .text(plainText)))
                                case .toolCall(let id, let name, let argsJSON):
                                    continuation.yield(
                                        .init(
                                            kind: .toolCall(
                                                ToolCall(
                                                    id: id,
                                                    type: "function",
                                                    function: ToolCallFunction(
                                                        name: name,
                                                        arguments: argsJSON
                                                    )
                                                )
                                            )))
                                }
                            }
                        }
                    }
                    // Handle residual toolCallParser events from flush. Unclosed tool call
                    // blocks at EOS are dropped (malformed JSON is not useful to surface),
                    // but plain text held back for marker matching must still be emitted.
                    for toolFlushEvent in toolParser.flush() {
                        switch toolFlushEvent {
                        case .text(let plainText):
                            continuation.yield(.init(kind: .text(plainText)))
                        case .toolCall(let id, let name, let argsJSON):
                            continuation.yield(
                                .init(
                                    kind: .toolCall(
                                        ToolCall(
                                            id: id,
                                            type: "function",
                                            function: ToolCallFunction(
                                                name: name,
                                                arguments: argsJSON
                                            )
                                        )
                                    )))
                        }
                    }

                    if streamCancelled {
                        // Drain remaining tokens to free CoreAI GPU memory
                        // (upstream #113 fix: pipelined sequence retains output until consumed)
                        logger.debug("CoreAI stream cancelled — draining remaining output")
                        do {
                            for try await _ in genSequence {}
                        } catch {
                            logger.debug("CoreAI drain error: \(error.localizedDescription)")
                        }
                    }

                    let stopReason: StopReason
                    if streamCancelled {
                        stopReason = .cancelled
                    } else if effectiveStopReason == .stopSequence {
                        stopReason = .stopSequence
                    } else {
                        stopReason = genSequence.stopReason?.stopReason ?? .maxTokens
                    }
                    // Estimate prompt throughput from inference start overhead
                    // (tokenization + warmup share the prefix of overallMs with inference;
                    // using overallMs as denominator yields a conservative lower bound)
                    let promptTokPerSec: Double? =
                        metrics.promptTokenCount > 0 && Double(metrics.overallMs) > 0
                        ? Double(metrics.promptTokenCount) / (Double(metrics.overallMs) / 1000.0)
                        : nil
                    // Estimate reasoning token count from reasoning character count
                    // (CoreAI path lacks per-token reasoning boundaries; ~3.5 chars/token heuristic)
                    let reasoningTokenCount: Int? =
                        accumulatedReasoningChars > 0
                        ? Int(Double(accumulatedReasoningChars) / 3.5)
                        : nil
                    continuation.yield(
                        .init(
                            kind: .done(
                                stopReason,
                                tokenCount: metrics.generatedTokenCount,
                                promptTokenCount: metrics.promptTokenCount,
                                tokPerSec: metrics.generatedTokenCount > 0
                                    ? Double(metrics.generatedTokenCount)
                                        / (Double(metrics.overallMs) / 1000.0)
                                    : nil,
                                promptTokPerSec: promptTokPerSec,
                                reasoningTokenCount: reasoningTokenCount)))
                }

                // CoreAI 34f0db3: no per-turn reset. KV cache persists across turns;
                // TokenHistory.resolve manages prefix reuse and divergence rewind.
                // Explicit reset only on model switch or hard error.

            } catch {
                continuation.yield(
                    .init(
                        kind: .error(
                            InferenceError.standardPathFailed("CoreAI generation failed")
                                .errorDescription ?? "error")))
            }
        } else {
            // macOS 26 SDK: CoreAI headers are present but runtime is < 27.0
            // → fall back to MLX ChatSession path (detokenize → _runInferenceWithMessages)
            // This is the same fallback as the #else branch below, duplicated because
            // the #else cannot be reached when canImport(CoreAI) is true.
            logger.info(
                "CoreAI SDK present but macOS < 27.0 — falling back to MLX for model \(modelId)")
            let promptText: String
            do {
                promptText = try await detokenize(modelId: modelId, tokens: input)
            } catch {
                logger.warning(
                    "Detokenize failed for CoreAI→MLX runtime fallback: \(error.localizedDescription)"
                )
                continuation.yield(
                    .init(kind: .error("Detokenization failed — inference cannot proceed")))
                continuation.finish()
                return
            }
            let mlxMessages: [Message] = [.init(role: "user", content: promptText)]
            await _runInferenceWithMessages(
                modelId: modelId,
                messages: mlxMessages,
                sampling: sampling,
                options: options,
                metrics: metrics,
                continuation: continuation,
                conversationId: nil,
                cancellation: cancellation,
                skipLock: true
            )
        }
        #else
        // [KNOWN LIMITATION] MLXLLM ChatSession only accepts [Chat.Message], not raw tokens.
        // Detokenize → Message → re-tokenize path drops special control tokens
        // (e.g. <|begin_of_thought|>, <|eot_id|>). Track upstream for promptTokens API:
        // https://github.com/ml-explore/mlx-swift-examples/issues
        // Mitigation: log warning when input may contain non-text tokens.
        let promptText: String
        do {
            promptText = try await detokenize(modelId: modelId, tokens: input)
        } catch {
            logger.warning("Detokenize failed in #else fallback: \(error.localizedDescription)")
            continuation.yield(
                .init(kind: .error("Detokenization failed — inference cannot proceed")))
            continuation.finish()
            return
        }

        // Check for reasoning control tokens that will be lost in
        // detokenize→retokenize roundtrip. Qwen3: 151645/151646; other families
        // (DeepSeek, Gemma) use different IDs. Text-level fallback catches all.
        // removed universal ASCII control chars (newline=198, ESC=27),
        // they fire on every request and flood the log.
        let hasReasoningMarkers =
            promptText.contains("< thinking>") || promptText.contains("</ thinking>")
            || promptText.contains("<think") || promptText.contains("</think")
        if hasReasoningMarkers || input.contains(where: { $0 == 151645 || $0 == 151646 }) {
            logger.warning("MLX token→text→token path may drop control tokens for model \(modelId)")
        }

        let mlxMessages: [Message] = [.init(role: "user", content: promptText)]
        await _runInferenceWithMessages(
            modelId: modelId,
            messages: mlxMessages,
            sampling: sampling,
            options: options,
            metrics: metrics,
            continuation: continuation,
            conversationId: nil,
            cancellation: cancellation,
            skipLock: true,  // caller (_runInference) already holds inference guard
        )
        #endif

        metrics.inferenceMs = metrics.overallMs
        continuation.finish()
    }

    // MARK: - CoreAI Constrained Decoding

    #if canImport(CoreAI)
    /// GPU pipelined grammar-constrained decoding (#170).
    ///
    /// Dispatch companion to `_runConstrainedDecoding`: same request context,
    /// but the decode loop runs on the GPU pipelined engine. The xgrammar
    /// bitmask is applied inside the MPSGraph sampler (no ~296KB logits CPU
    /// round-trip per token). Aligned with upstream coreai-models
    /// `CoreAILanguageModel.respondConstrained`, which routes to
    /// `PipelinedConstrainedDecodingStrategy` when the engine is
    /// `ConstrainedGenerationCapable`.
    ///
    /// Text segmentation (ThinkTagParser → ToolCallParser) reuses the same
    /// helpers as the other CoreAI paths (`.text` / `.reasoning` / `.toolCall`).
    @available(macOS 27.0, iOS 27.0, *)
    private func _runPipelinedConstrainedDecoding(
        engine: any ConstrainedGenerationCapable,
        modelId: String,
        messages: [Message]?,
        input: [Int32],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        cancellation: InferenceCancellation
    ) async {
        _ = messages
        defer { continuation.finish() }

        // Tokenizer. CoreAI-native path: swift-transformers tokenizer
        // registered via TokenizerManager (same provider the sequential loop uses).
        guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
            continuation.yield(
                .init(
                    kind: .error(
                        InferenceError.standardPathFailed(
                            "No tokenizer registered for model: \(modelId)"
                        )
                        .errorDescription ?? "error")))
            return
        }
        let tokenizer = provider.underlying

        let jsonSchema = options.grammarSchema ?? jsonObjectSchema

        let stopSequences = StopSequences(
            for: tokenizer,
            additionalSequences: (sampling.stopSequences ?? []).map {
                Array(provider.underlying.encode(text: $0).map(Int32.init))
            },
            additionalEosTokenIds: [Int32(0)]
        )

        let maxTokens = options.maxTokens ?? 4096

        // Same think/tool parser setup + primedInside detection as the
        // sequential constrained loop (upstream ThinkTagParser defaults).
        // Upstream coreai-models + Qwen3.5 chat template use the short
        // `think`/`think` markers (byte-verified: 3c 74 68 69 6e 6b 3e).
        let openMarker = "<think" + ">"
        let closeMarker = "</think" + ">"
        let primedInside: Bool
        do {
            let tailPrompt = try await detokenize(modelId: modelId, tokens: input)
            primedInside = ThinkTagParser.promptEndsInsideReasoning(
                renderedPromptTail: tailPrompt,
                openMarker: openMarker,
                closeMarker: closeMarker
            )
        } catch {
            primedInside = false
            logger.warning(
                "Pipelined constrained primedInside detection failed: \(error.localizedDescription)"
            )
        }
        var thinkParser = ThinkTagParser(
            open: openMarker, close: closeMarker, primedInside: primedInside)
        var toolParser = ToolCallParser()
        var accumulatedReasoningChars = 0

        do {
            // Strategy: capability-selected per upstream respondConstrained,
            // the engine conforms to ConstrainedGenerationCapable, so the
            // decoded sequence is a GPU pipelined one.
            let sequence: PipelinedConstrainedSequence =
                try await PipelinedConstrainedDecodingStrategy(
                    jsonSchema: jsonSchema
                ).decode(
                    from: .tokens(Array(input.map { Int($0) })),
                    tokenizer: tokenizer,
                    inferenceEngine: engine,
                    samplingConfiguration: sampling,
                    options: InferenceOptions(maxTokens: maxTokens),
                    stopSequences: stopSequences
                )

            for try await result in sequence {
                if Task.isCancelled || cancellation.isCancelled { break }

                metrics.incrementGenerated()
                if metrics.generatedTokenCount == 1 {
                    metrics.firstTokenMs = metrics.overallMs
                }

                let text = result.text
                guard !text.isEmpty else { continue }

                for thinkEvent in thinkParser.consume(text) {
                    switch thinkEvent {
                    case .reasoning(let segText):
                        accumulatedReasoningChars += segText.utf8.count
                        continuation.yield(.init(kind: .reasoning(segText)))
                    case .text(let segText):
                        for toolEvent in toolParser.consume(segText) {
                            switch toolEvent {
                            case .text(let plainText):
                                continuation.yield(.init(kind: .text(plainText)))
                            case .toolCall(let id, let name, let argsJSON):
                                continuation.yield(
                                    .init(
                                        kind: .toolCall(
                                            ToolCall(
                                                id: id,
                                                type: "function",
                                                function: ToolCallFunction(
                                                    name: name,
                                                    arguments: argsJSON
                                                )
                                            )
                                        )))
                            }
                        }
                    }
                }
            }

            // The strategy owns decoding, so `result.text` above already is the
            // complete stream and no token residual belongs here: upstream's
            // `CoreAILanguageModel.respondConstrained` sends exactly that and
            // keeps no accumulator. This call is the parsers' held tail and the
            // `.done` frame.
            var undecodedTokens: [Int32] = []
            await self._flushResidualTokensAsync(
                &undecodedTokens,
                modelId: modelId,
                thinkParser: &thinkParser,
                toolParser: &toolParser,
                continuation: continuation,
                metrics: metrics,
                logger: self.logger,
                stopReason: .eos,
                tokenCount: metrics.generatedTokenCount,
                reasoningTokenCount: accumulatedReasoningChars
            )
        } catch {
            continuation.yield(
                .init(
                    kind: .error(
                        InferenceError.standardPathFailed(
                            "Pipelined constrained decoding failed: \(error.localizedDescription)"
                        )
                        .errorDescription ?? "error")))
        }
    }

    /// Engine-agnostic grammar constrained decoding (#248 legacy path).
    ///
    /// Capability-selected between the GPU pipelined loop and the Sequential
    /// CPU-feed loop: a `supportsLogits` engine that is neither
    /// `ConstrainedGenerationCapable` nor a `CoreAISequentialEngine` (e.g. a
    /// static-shape engine whose `generate` prefix-reuses KV state) drives the
    /// in-tree `ConstrainedDecodingStrategy`, `generate(includeLogits:true)`
    /// per token, xgrammar bitmask applied on the CPU logits, greedy/sample,
    /// accept. Aligned with upstream coreai-models `3e172fb` (#248), which
    /// added exactly this `ConstrainedDecodingStrategy` (in-tree derived) to
    /// route non-GPU `supportsLogits` engines to constrained decoding instead
    /// of silently dropping the grammar.
    ///
    /// Think/tool segmentation + residual flush reuse the pipelined loop's
    /// helpers (`.text` / `.reasoning` / `.toolCall` event shape).
    @available(macOS 27.0, iOS 27.0, *)
    private func _runLegacyConstrainedDecoding(
        engine: any InferenceEngine,
        modelId: String,
        messages: [Message]?,
        input: [Int32],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        cancellation: InferenceCancellation
    ) async {
        _ = messages
        _ = cancellation
        defer { continuation.finish() }

        guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
            continuation.yield(
                .init(
                    kind: .error(
                        InferenceError.standardPathFailed(
                            "No tokenizer registered for model: \(modelId)"
                        )
                        .errorDescription ?? "error")))
            return
        }
        let tokenizer = provider.underlying

        let jsonSchema = options.grammarSchema ?? jsonObjectSchema

        let stopSequences = StopSequences(
            for: tokenizer,
            additionalSequences: (sampling.stopSequences ?? []).map {
                Array(provider.underlying.encode(text: $0).map(Int32.init))
            },
            additionalEosTokenIds: [Int32(0)]
        )

        let maxTokens = options.maxTokens ?? 4096

        let openMarker = "<think" + ">"
        let closeMarker = "</think" + ">"
        let primedInside: Bool
        do {
            let tailPrompt = try await detokenize(modelId: modelId, tokens: input)
            primedInside = ThinkTagParser.promptEndsInsideReasoning(
                renderedPromptTail: tailPrompt,
                openMarker: openMarker,
                closeMarker: closeMarker
            )
        } catch {
            primedInside = false
            logger.warning(
                "Legacy constrained primedInside detection failed: \(error.localizedDescription)"
            )
        }
        var thinkParser = ThinkTagParser(
            open: openMarker, close: closeMarker, primedInside: primedInside)
        var toolParser = ToolCallParser()
        var accumulatedReasoningChars = 0

        do {
            // Engine-agnostic: any InferenceEngine exposing per-step logits
            // (StaticShape's `generate` prefix-reuses KV via history.resolve,
            // the `generate(includeLogits:true)` contract the strategy needs).
            let sequence: ConstrainedDecodingStrategy.ConstrainedDecodedSequence =
                try await ConstrainedDecodingStrategy(
                    jsonSchema: jsonSchema
                ).decode(
                    from: .tokens(Array(input.map { Int($0) })),
                    tokenizer: tokenizer,
                    inferenceEngine: engine,
                    samplingConfiguration: sampling,
                    options: InferenceOptions(maxTokens: maxTokens, includeLogits: true),
                    stopSequences: stopSequences
                )

            for try await result in sequence {
                if Task.isCancelled || cancellation.isCancelled { break }

                metrics.incrementGenerated()
                if metrics.generatedTokenCount == 1 {
                    metrics.firstTokenMs = metrics.overallMs
                }

                let text = result.text
                guard !text.isEmpty else { continue }

                for thinkEvent in thinkParser.consume(text) {
                    switch thinkEvent {
                    case .reasoning(let segText):
                        accumulatedReasoningChars += segText.utf8.count
                        continuation.yield(.init(kind: .reasoning(segText)))
                    case .text(let segText):
                        for toolEvent in toolParser.consume(segText) {
                            switch toolEvent {
                            case .text(let plainText):
                                continuation.yield(.init(kind: .text(plainText)))
                            case .toolCall(let id, let name, let argsJSON):
                                continuation.yield(
                                    .init(
                                        kind: .toolCall(
                                            ToolCall(
                                                id: id, type: "function",
                                                function: ToolCallFunction(
                                                    name: name, arguments: argsJSON))))
                                )
                            }
                        }
                    }
                }
            }

            // No token residual: see the pipelined runner's note — the strategy
            // decodes, so re-feeding its tokens would reach the parsers twice.
            var undecodedTokens: [Int32] = []
            await self._flushResidualTokensAsync(
                &undecodedTokens,
                modelId: modelId,
                thinkParser: &thinkParser,
                toolParser: &toolParser,
                continuation: continuation,
                metrics: metrics,
                logger: self.logger,
                stopReason: .eos,
                tokenCount: metrics.generatedTokenCount,
                reasoningTokenCount: accumulatedReasoningChars
            )
        } catch {
            continuation.yield(
                .init(
                    kind: .error(
                        InferenceError.standardPathFailed(
                            "Legacy constrained decoding failed: \(error.localizedDescription)"
                        )
                        .errorDescription ?? "error")))
        }
    }

    /// CoreAI-native grammar constrained decoding loop.
    ///
    /// Architecture: CoreAI is CoreAI, MLX is MLX, no cross-framework fallback.
    /// This loop runs entirely within the CoreAI engine's inference context.
    ///
    /// Pipeline: prefill → [logits → grammar bitmask mask → CompositeSampler.sample
    /// → GrammarConstraint.accept → detokenize batch → parser yield] × maxTokens
    ///
    /// Aligned with upstream ConstrainedGenerationSession.applyMask() pattern:
    /// each decode step gets raw logits from SequentialEngine, applies xgrammar
    /// bitmask via _applyBitmask, then samples through CompositeSampler.
    @available(macOS 27.0, iOS 27.0, *)
    private func _runConstrainedDecoding(
        engine: CoreAISequentialEngine,
        modelId: String,
        messages: [Message]?,
        input: [Int32],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        cancellation: InferenceCancellation
    ) async {
        guard let loaded = loadedModels[modelId] else {
            continuation.yield(.init(kind: .error("Model not loaded: \(modelId)")))
            continuation.finish()
            return
        }

        let stopSequences = sampling.stopSequences ?? []
        let maxTokens = options.maxTokens ?? loaded.modelConfig.maxContextLength

        // ThinkTagParser + ToolCallParser. Same as standard CoreAI path
        // Upstream coreai-models + Qwen3.5 chat template use the short
        // `think`/`think` markers (byte-verified: 3c 74 68 69 6e 6b 3e).
        let openMarker = "<think" + ">"
        let closeMarker = "</think" + ">"
        let primedInside: Bool
        do {
            let tailPrompt = try await detokenize(modelId: modelId, tokens: input)
            primedInside = ThinkTagParser.promptEndsInsideReasoning(
                renderedPromptTail: tailPrompt,
                openMarker: openMarker,
                closeMarker: closeMarker
            )
        } catch {
            primedInside = false
            logger.warning(
                "Constrained decoding primedInside detection failed: \(error.localizedDescription)"
            )
        }
        var thinkParser = ThinkTagParser(
            open: openMarker, close: closeMarker, primedInside: primedInside)
        var toolParser = ToolCallParser()

        // Grammar constraint setup,
        // CoreAI-native tokenizer path: CoreAI models have no `mlxModelHandle`,
        // so the constraint is built from the CoreAI-side swift-transformers
        // tokenizer (registered via TokenizerManager), bridged through
        // `TokenizersMLXTokenizerAdapter`. `GrammarTokenizer`/`GrammarConstraint`
        // are xgrammar-backed (MLXCXGrammar C++ shim), no MLX tensor
        // dependencies. fastForward is disabled because the adapter's
        // applyChatTemplate is conformance-only.
        do {
            guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
                continuation.yield(
                    .init(
                        kind: .error(
                            InferenceError.standardPathFailed(
                                "No tokenizer registered for model: \(modelId)"
                            )
                            .errorDescription ?? "error")))
                continuation.finish()
                return
            }
            let host = TokenizersMLXTokenizerAdapter(base: provider.underlying)
            let grammarTokenizer = try loaded.getOrCreateGrammarTokenizer(from: host)
            let constraint = try loaded.getOrCreateConstraint(
                grammarTokenizer: grammarTokenizer,
                hostTokenizer: host,
                constraintJSON: options.grammarSchema ?? jsonObjectSchema,
                fastForward: false
            )

            // Constrained decode loop,
            var accumulatedTokens: [Int32] = []
            var accumulatedReasoningChars = 0
            var grammarTerminated = false
            var effectiveStopReason: StopReason? = nil
            let decodeBatchSize = 8

            // Phase 1: Prefill. Let engine process all input tokens
            // startConstrainedDecoding returns DecodeStepLogits on first call
            // (logits for position 0 post-prefill) or nil if prefill complete.
            let initLogits = try await engine.startConstrainedDecoding(
                with: input,
                maxTokens: maxTokens
            )

            // Phase 2: Per-token decode loop
            // The loop: logits → grammar mask → sample → commit → feed to engine
            // First iteration uses initLogits from prefill; subsequent iterations
            // get logits from feedToken().
            var nextLogits: CoreAISequentialEngine.DecodeStepLogits? = initLogits
            for step in 0 ..< maxTokens {
                if Task.isCancelled || cancellation.isCancelled {
                    await self._flushResidualTokensAsync(
                        &accumulatedTokens,
                        modelId: modelId,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation,
                        metrics: metrics,
                        logger: self.logger,
                        stopReason: .cancelled,
                        tokenCount: metrics.generatedTokenCount,
                        reasoningTokenCount: accumulatedReasoningChars
                    )
                    return
                }

                // Need logits for this step
                guard let logitsBundle = nextLogits, !logitsBundle.logits.isEmpty
                else {
                    // Engine exhausted (no more decode positions)
                    await self._flushResidualTokensAsync(
                        &accumulatedTokens,
                        modelId: modelId,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation,
                        metrics: metrics,
                        logger: self.logger,
                        stopReason: .maxTokens,
                        tokenCount: metrics.generatedTokenCount,
                        reasoningTokenCount: accumulatedReasoningChars
                    )
                    return
                }

                // Clone logits. Grammar constraint mutates in-place
                var logits: [LogitsScalarType] = logitsBundle.logits
                nextLogits = nil

                // Grammar mask: disallowed tokens → -inf (upstream ConstrainedGen pattern)
                if !grammarTerminated {
                    do {
                        let maskResult = try constraint.computeMask()
                        if maskResult.needsApply {
                            maskResult.mask.withUnsafeBufferPointer { maskBuf in
                                var f32logits = logits.map { Float($0) }
                                Self._applyBitmask(
                                    &f32logits,
                                    mask: maskBuf,
                                    vocabSize: maskResult.mask.count * 32
                                )
                                logits = f32logits.map { LogitsScalarType($0) }
                            }
                        }
                        if maskResult.isTerminated {
                            grammarTerminated = true
                        }
                    } catch {
                        logger.warning(
                            "Constrained mask compute failed (step \(step)): \(error.localizedDescription)"
                        )
                    }
                }

                // Sample token from masked logits (routed through `seed` when set. #265)
                let tokenId = sampling.sampleToken(from: &logits, step: step)

                // Commit token to grammar state (may fast-forward)
                do {
                    let commitResult = try constraint.commitToken(tokenId)
                    // Emit fast-forward tokens if any (structural grammar tokens)
                    for ffToken in commitResult.tokens {
                        accumulatedTokens.append(ffToken)
                        metrics.incrementGenerated()
                        if step == 0 && accumulatedTokens.count == 1 {
                            metrics.firstTokenMs = metrics.overallMs
                        }
                    }
                    if commitResult.isTerminated {
                        grammarTerminated = true
                    }
                } catch {
                    logger.warning(
                        "Constrained commit failed (step \(step) token \(tokenId)): \(error.localizedDescription)"
                    )
                }

                // Check EOS
                if tokenId == engine.config.eosTokenId {
                    accumulatedTokens.append(tokenId)
                    metrics.incrementGenerated()
                    await self._flushResidualTokensAsync(
                        &accumulatedTokens,
                        modelId: modelId,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation,
                        metrics: metrics,
                        logger: self.logger,
                        stopReason: .eos,
                        tokenCount: metrics.generatedTokenCount,
                        reasoningTokenCount: accumulatedReasoningChars
                    )
                    return
                }

                // Grammar terminated
                if grammarTerminated {
                    accumulatedTokens.append(tokenId)
                    metrics.incrementGenerated()
                    await self._flushResidualTokensAsync(
                        &accumulatedTokens,
                        modelId: modelId,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation,
                        metrics: metrics,
                        logger: self.logger,
                        stopReason: .maxTokens,
                        tokenCount: metrics.generatedTokenCount,
                        reasoningTokenCount: accumulatedReasoningChars
                    )
                    return
                }

                accumulatedTokens.append(tokenId)
                metrics.incrementGenerated()
                if step == 0 {
                    metrics.firstTokenMs = metrics.overallMs
                }

                // Batch detokenize every decodeBatchSize tokens
                guard accumulatedTokens.count % decodeBatchSize != 0
                else {
                    await self._detokenizeAndYieldBatch(
                        &accumulatedTokens,
                        modelId: modelId,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation,
                        metrics: metrics,
                        logger: self.logger,
                        stopSequences: stopSequences,
                        effectiveStopReason: &effectiveStopReason,
                        accumulatedReasoningChars: &accumulatedReasoningChars
                    )
                    // Feed sampled token back to engine to advance decode
                    do {
                        nextLogits = try await engine.feedToken(tokenId, maxTokens: maxTokens)
                    } catch {
                        logger.warning(
                            "Constrained feedToken failed (step \(step)): \(error.localizedDescription)"
                        )
                    }
                    continue
                }

                // Feed sampled token back to engine to advance decode
                do {
                    nextLogits = try await engine.feedToken(tokenId, maxTokens: maxTokens)
                } catch {
                    logger.warning(
                        "Constrained feedToken failed (step \(step)): \(error.localizedDescription)"
                    )
                }
            }

            // Flush any remaining tokens and close
            await self._flushResidualTokensAsync(
                &accumulatedTokens,
                modelId: modelId,
                thinkParser: &thinkParser,
                toolParser: &toolParser,
                continuation: continuation,
                metrics: metrics,
                logger: self.logger,
                stopReason: effectiveStopReason ?? .maxTokens,
                tokenCount: metrics.generatedTokenCount,
                reasoningTokenCount: accumulatedReasoningChars
            )

        } catch {
            continuation.yield(
                .init(
                    kind: .error(
                        InferenceError.standardPathFailed(
                            "Constrained decoding failed: \(error.localizedDescription)"
                        )
                        .errorDescription ?? "error")))
            continuation.finish()
        }
    }

    #endif  // canImport(CoreAI)

    /// Apply xgrammar bitmask to logits. Disallowed tokens → -inf.
    /// LSB-first int32 bitmask: bit `i` of word `w` covers token `w*32+i`.
    private static func _applyBitmask(
        _ logits: inout [Float],
        mask: UnsafeBufferPointer<Int32>,
        vocabSize: Int
    ) {
        for wordIdx in 0 ..< mask.count {
            let word = mask[wordIdx]
            for bit in 0 ..< 32 {
                let tokenIdx = wordIdx * 32 + bit
                guard tokenIdx < vocabSize, tokenIdx < logits.count else { return }
                if (word & (1 << bit)) == 0 {
                    logits[tokenIdx] = Float.leastNormalMagnitude * -1
                }
            }
        }
    }

    /// Flush remaining accumulated tokens, run through parser pipeline,
    /// flush held-back parser buffers, and yield the final .done event.
    @available(macOS 27.0, iOS 27.0, *)
    private func _flushResidualTokensAsync(
        _ accumulatedTokens: inout [Int32],
        modelId: String,
        thinkParser: inout ThinkTagParser,
        toolParser: inout ToolCallParser,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        metrics: PerRequestMetrics,
        logger: Logger,
        stopReason: StopReason,
        tokenCount: Int,
        reasoningTokenCount: Int
    ) async {
        if !accumulatedTokens.isEmpty {
            do {
                let decoded = try await detokenize(modelId: modelId, tokens: accumulatedTokens)
                _ = Self.yieldParserEvents(
                    decoded,
                    thinkParser: &thinkParser,
                    toolParser: &toolParser,
                    continuation: continuation
                )
            } catch {
                logger.warning(
                    "Constrained decode residual flush failed: \(error.localizedDescription)")
            }
            accumulatedTokens = []
        }

        for thinkEvent in thinkParser.flush() {
            switch thinkEvent {
            case .reasoning(let segText):
                continuation.yield(.init(kind: .reasoning(segText)))
            case .text(let segText):
                for toolEvent in toolParser.consume(segText) {
                    switch toolEvent {
                    case .text(let plainText):
                        continuation.yield(.init(kind: .text(plainText)))
                    case .toolCall(let id, let name, let argsJSON):
                        continuation.yield(
                            .init(
                                kind: .toolCall(
                                    ToolCall(
                                        id: id, type: "function",
                                        function: ToolCallFunction(name: name, arguments: argsJSON))
                                )))
                    }
                }
            }
        }

        let tokPerSec =
            tokenCount > 0
            ? Double(tokenCount) / (Double(metrics.overallMs) / 1000.0)
            : nil
        continuation.yield(
            .init(
                kind: .done(
                    stopReason,
                    tokenCount: tokenCount,
                    tokPerSec: tokPerSec,
                    promptTokPerSec: nil,
                    reasoningTokenCount: reasoningTokenCount
                )))
        continuation.finish()
    }

    /// Detokenize a batch of tokens, check stop sequences, and yield parser events.
    /// Sets `effectiveStopReason` if a stop sequence is hit.
    @available(macOS 27.0, iOS 27.0, *)
    private func _detokenizeAndYieldBatch(
        _ accumulatedTokens: inout [Int32],
        modelId: String,
        thinkParser: inout ThinkTagParser,
        toolParser: inout ToolCallParser,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        metrics: PerRequestMetrics,
        logger: Logger,
        stopSequences: [String],
        effectiveStopReason: inout StopReason?,
        accumulatedReasoningChars: inout Int
    ) async {
        do {
            let decoded: String
            decoded = try await detokenize(modelId: modelId, tokens: accumulatedTokens)

            // Stop sequence check
            if let hit = Self.firstMatchStopSequence(in: decoded, sequences: stopSequences) {
                let preStop = String(decoded[decoded.startIndex ..< hit.offset])
                if !preStop.isEmpty {
                    accumulatedReasoningChars += Self.yieldParserEvents(
                        preStop,
                        thinkParser: &thinkParser,
                        toolParser: &toolParser,
                        continuation: continuation
                    )
                }
                effectiveStopReason = .stopSequence
                accumulatedTokens = []
                return
            }

            accumulatedReasoningChars += Self.yieldParserEvents(
                decoded,
                thinkParser: &thinkParser,
                toolParser: &toolParser,
                continuation: continuation
            )
        } catch {
            logger.warning(
                "Constrained decode batch detokenize failed: \(error.localizedDescription)")
        }
        accumulatedTokens = []
    }

    private func _runInferenceWithMessages(
        modelId: String,
        messages: [Message],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        metrics: PerRequestMetrics,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        conversationId: String?,
        cancellation: InferenceCancellation = .none,
        skipLock: Bool = false,
        callerTurnToken: String? = nil,
    ) async {
        // Query HardwareRouter for runtime compute channel decision.
        // Channel drives session pool + speculative decoding for .cpu.
        // Note: per-request device switching (GPU→CPU) is not possible. Device
        // is bound at ModelContainer load time. True CPU inference requires
        // architectural change (separate ModelContainer with CPU device).
        var computeChannel: ComputeChannel
        if let router = hardwareRouter, let tracker = memoryTracker {
            // queryWithState: the log must name the TRIGGER tier. A CPU shift
            // with an idle GPU (gpu: 0.0/x) comes from Tier-1 memory pressure
            // or Tier-2 thermal, NOT GPU saturation. Printing only the GPU
            // fraction misattributed the cause (observed: cost hours of
            // chasing a non-existent router bug on a 119/128GB box).
            let (channel, hwState) = router.queryWithState(
                gpuActiveBytes: await tracker.gpuActiveMemoryBytes(),
                gpuBudgetBytes: await tracker.getBudget(),
                priority: .chat
            )
            computeChannel = channel
            let gpuGB = String(
                format: "%.1f", Double(await tracker.gpuActiveMemoryBytes()) / 1_073_741_824.0)
            let budgetGB = String(
                format: "%.1f", Double(await tracker.getBudget()) / 1_073_741_824.0)

            switch computeChannel {
            case .gpu:
                logger.debug("HardwareRouter → GPU for \(modelId) (gpu: \(gpuGB)/\(budgetGB) GB)")
            case .cpu:
                // Honest label: the compute device does not change here. The Metal
                // device is bound when the ModelContainer loads (note above this
                // switch). What this lane actually costs is prefix-cache reuse and
                // speculation, so say that instead of naming a device.
                logger.warning(
                    "Memory guard for \(modelId): prefix-cache reuse + speculation disabled (device unchanged — Metal GPU; ours \(gpuGB)/\(budgetGB) GB, \(hwState.description))"
                )
            case .ane:
                #if canImport(CoreAI)
                logger.info("HardwareRouter → ANE for \(modelId) (gpu: \(gpuGB)/\(budgetGB) GB)")
                #else
                logger.warning(
                    "HardwareRouter → ANE for \(modelId) but CoreAI unavailable, falling back to GPU (gpu: \(gpuGB)/\(budgetGB) GB)"
                )
                computeChannel = .gpu
                #endif
            }
        } else {
            computeChannel = .gpu
            logger.debug("HardwareRouter not initialized, defaulting to GPU for \(modelId)")
        }

        guard let loaded = loadedModels[modelId] else {
            continuation.yield(.init(kind: .error("Model not loaded: \(modelId)")))
            continuation.finish()
            return
        }

        // CoreAI-only assets (specialized ANE model, no MLX handle) can EXCLUSIVELY
        // run the ANE lane. If HardwareRouter routed them to GPU/CPU, the MLX branch
        // would hit the nil `mlxModelHandle` at EngineInference:1710 and fail with
        // "MLX model handle not loaded". Override to ANE unconditionally.
        // The `mlxModelHandle == nil` guard ensures this doesn't accidentally grab
        // dual-lane MLX models that DO support GPU/CPU fallback.
        #if canImport(CoreAI)
        if PlatformHelpers.isCoreAIRuntimeAvailable,
            loaded.mlxModelHandle == nil,
            loaded.isCoreAIAsset
        {
            computeChannel = .ane
        }
        #endif

        // Vision capability guard: reject multimodal input for LLM-only models.
        // Aligns with the `.vision` capability guard in upstream `MLXLanguageModel` respond. The adapter
        // is the only place that can enforce .vision before loading any weights.
        if !loaded.isVlm, messages.contains(where: \.hasMediaPart) {
            continuation.yield(
                .init(
                    kind: .error(
                        "Model \(modelId) does not support multimodal input — images, videos, or audio require a VLM"
                    )))
            continuation.finish()
            return
        }

        // Validate ANE runtime availability and content compatibility
        // before emitting channel event. On macOS/iOS < 27 with canImport(CoreAI) compiled,
        // _runInference falls back to MLX GPU via the #available guard below,
        // without this check, downstream (UI/SSE) receives .ane event while actual
        // inference runs on GPU.
        // X6-fix: Also check multimodal content. The ANE branch below
        // (tokenize → text-only `generate(with: [Int32])`) still has NO
        // multimodal-message consumption: `contentToString()` in
        // EnginePool.tokenize() silently drops images/videos/audio, producing
        // text-only output for VLM requests.
        //
        // 09-17 status: the pure assembly layer now EXISTS,
        // `VLMTokenAssembly.assembleVLMPrompt`(placeholder expansion +
        // fallback prompt, upstream llm-runner `buildVLMPromptFromChatTemplate`
        // 1:1, 8 precise-value tests live and green), but it is NOT yet wired
        // into the ANE branch. Wiring would require a live VLM
        // `.aimodelc` bundle to verify `encodeImage` → `scatterMerge` end-to-end
        // (placeholder count must match the vision encoder's per-image token
        // count; no live VLM asset on this host). So with any media present we
        // still fall back to GPU (the MLX lane does consume media correctly)
        // rather than risk silently text-only ANE output.
        // b3: perception media. Same consumer gap.
        // Gate both BEFORE badge emit so the badge reflects the actual accelerator.
        #if canImport(CoreAI)
        if computeChannel == .ane {
            let perceptionMediaParts = await PerceptionEngine.shared.mediaContentParts()
            let perceptionMediaPresent = loaded.isVlm && !perceptionMediaParts.isEmpty
            let hasMedia = messages.contains(where: \.hasMediaPart) || perceptionMediaPresent

            // 09-17: the ANE branch below is text-only (tokenize →
            // generate(with: [Int32])). It does NOT yet consume media. The
            // pure assembly layer (`VLMTokenAssembly.assembleVLMPrompt`, 8
            // precise-value tests green) exists but is not wired into the ANE
            // branch, and wiring it needs a live VLM `.aimodelc` bundle to
            // verify `encodeImage` → `scatterMerge` end-to-end (placeholder
            // count must match the vision encoder's per-image token count).
            // So any media-carrying ANE request falls back to GPU (the MLX
            // lane consumes media correctly) instead of risking silently
            // text-only ANE output.
            let gate =
                PlatformHelpers.isCoreAIRuntimeAvailable
                && (!hasMedia)
                && ({
                    if #available(macOS 27.0, iOS 27.0, *) {
                        return PreparedModel.hasCoreAIAsset(at: loaded.modelURL)
                    }
                    return false
                }())
            if !PlatformHelpers.isCoreAIRuntimeAvailable {
                logger.warning(
                    "HardwareRouter → ANE but CoreAI runtime unavailable, falling back to GPU for \(modelId)"
                )
                computeChannel = .gpu
            } else if !gate {
                // A Hub/MLX model dir (HF safetensors…) has no `.aimodel`/`.aimodelc`;
                // the CoreAI lane would fail at `AIModel(contentsOf:)` and an
                // ANE-selected request would error instead of running.
                if !hasMedia {
                    logger.info(
                        "ANE selected but \(modelId) has no .aimodel/.aimodelc asset, falling back to GPU"
                    )
                } else {
                    logger.info(
                        "ANE selected but \(modelId) carries media — the ANE branch is text-only (media assembly not yet wired), falling back to GPU"
                    )
                }
                computeChannel = .gpu
            }
        }
        #endif

        // Emit channel identification event. Tells downstream (UI, diagnostics)
        // which inference pipeline produced the response: FM/Metal GPU, CPU, or CoreAI ANE.
        continuation.yield(.init(kind: .channel(computeChannel)))

        #if canImport(CoreAI)
        if computeChannel == .ane {
            logger.info("ANE channel: routing model \(modelId) through CoreAI engine")
            do {
                let tokens = try await tokenize(modelId: modelId, messages: messages)
                let count = tokens.count
                if count > loaded.modelConfig.maxContextLength {
                    continuation.yield(
                        .init(
                            kind: .error(
                                "Input \(count) exceeds max context \(loaded.modelConfig.maxContextLength)"
                            )))
                    continuation.finish()
                    return
                }
                metrics.promptTokenCount = count
                metrics.start()
                await _runInference(
                    modelId: modelId,
                    input: tokens,
                    messages: messages,
                    sampling: sampling,
                    options: options,
                    metrics: metrics,
                    continuation: continuation,
                    cancellation: cancellation
                )
            } catch {
                continuation.yield(
                    .init(
                        kind: .error(
                            InferenceError.standardPathFailed("MTP/standard inference failed")
                                .errorDescription ?? "error")))
                continuation.finish()
                return
            }
            return
        }
        #endif

        let tokenCount: Int
        do {
            let tokens = try await tokenize(modelId: modelId, messages: messages)
            tokenCount = tokens.count
            if tokenCount > loaded.modelConfig.maxContextLength {
                continuation.yield(
                    .init(
                        kind: .error(
                            "Input \(tokenCount) exceeds max context \(loaded.modelConfig.maxContextLength)",
                        )))
                continuation.finish()
                return
            }
        } catch {
            logger.warning(
                "Tokenization failed, using heuristic estimate for metrics — \(error.localizedDescription)"
            )
            tokenCount = TokenEstimate.promptTokens(messages)
        }

        metrics.promptTokenCount = tokenCount
        metrics.start()

        // skipLock: caller already holds inference guard (e.g. _runInference delegate path)
        var lockHeldByUs = false
        if !skipLock {
            let guardStart = DispatchTime.now().uptimeNanoseconds
            guard await loaded.acquireInference(waiting: EngineBusySignal.wait) else {
                EngineBusySignal.logRefused(face: "chat")
                continuation.yield(.init(kind: .error(EngineBusySignal.message)))
                continuation.finish()
                return
            }
            lockHeldByUs = true
            let guardWaitMs = Int((DispatchTime.now().uptimeNanoseconds - guardStart) / 1_000_000)
            if guardWaitMs >= 1 {
                EngineBusySignal.logQueued(waitMs: guardWaitMs, face: "chat")
            }
        }
        defer { if lockHeldByUs { loaded.releaseInference() } }

        guard let mlxHandle = loaded.mlxModelHandle else {
            continuation.yield(.init(kind: .error("MLX model handle not loaded: \(modelId)")))
            continuation.finish()
            return
        }

        // Convert messages to MLX format, collecting the media-spool files this turn hands
        // to the model. Audio and video that arrived as `data:` URLs.
        //
        // These are deliberately NOT deleted when the request ends. Upstream ChatSession
        // keeps the message it was given, with the resolved media URL inside it, and
        // re-feeds that whole transcript to `processor.prepare` on every later turn of the
        // conversation, `templateMessages = leadingMessages +
        // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift templateMessages = leadingMessages
        // currentConversation.messages` (the anchor carries the number). Bytes deleted here therefore cost the
        // conversation its own history: measured 10-16, a clip posted as a data URL was
        // answered correctly on turn 1 ("Red", +79 prompt tokens) and every turn after it
        // failed with `500 … The operation could not be completed`, permanently, while the
        // identical clip posted as a `file://` URL kept working and was recalled on the
        // follow-up. Ownership passes to the session pool at release; ``MediaSpool``
        // collects what no live session cites.
        var spooledMedia: [URL] = []
        // Video parts this turn actually handed to the model. Counted here, at the
        // seam that decides whether the model gets frames, because that is the fact
        // `/v1/models` is allowed to publish (see VideoDeliveryLedger).
        var videoInputCount = 0
        // Nothing may collect these bytes while this request is handing them to the
        // model. An eviction or sweep on another request's thread that deleted one would
        // kill this turn over a file it wrote itself. The defer reads `spooledMedia` when
        // the scope exits, so parts appended below are covered too.
        defer { MediaSpool.unpin(spooledMedia) }

        // Extract system prompt for ChatSession's instructions: channel.
        // Upstream prepends instructions itself (`leadingMessages.append(.system(instructions))`)
        // Passing the same text via `messages:` too puts it in the rendered prompt twice.
        //
        // P-S1 fix: Append perception context to system instructions so
        // multimodal environment awareness flows through the correct path
        // (system context, not user message parts).
        var systemInstructions: String? =
            switch messages.first(where: { $0.role == "system" })?.content {
            case .text(let t): t
            case .parts(let p): p.first(where: { $0.text != nil })?.text
            case nil: nil
            }

        // Inject perception context as system augmentation
        let perceptionContext = await PerceptionEngine.shared.contextText()
        if !perceptionContext.isEmpty {
            systemInstructions =
                (systemInstructions ?? "") + (systemInstructions?.isEmpty == false ? "\n" : "")
                + perceptionContext
        }

        let nonSystemMessages = messages.filter { $0.role != "system" }
        let toolNamesByID = toolResultNamesByID(in: nonSystemMessages)

        // Each message comes with its tool-payload identity (nil for content-only
        // messages), index-matched to `mlxMessages`, so the session pool's ledger keys
        // name tool turns with the exact strings this conversion feeds upstream.
        // `attachPerceptionMedia` below mutates in place (appends media to an existing
        // message, never a message), so the pairing stays sound to the key mapping.
        let mlxPairs: [(message: Chat.Message, toolPayload: String?)] = nonSystemMessages.map {
            msg in
            let role: Chat.Message.Role =
                switch msg.role {
                case "assistant": .assistant
                case "tool": .tool
                default: .user
                }

            // Assistant with tool calls. Use factory with toolCalls param. The caller's
            // visible content rides with the calls (an OpenAI turn may carry both);
            // upstream drops only an EMPTY text part for a tool-call assistant.
            if let tcs = msg.toolCalls, !tcs.isEmpty {
                let mlxTCs = tcs.map { mLXToolCall(from: $0) }
                return (
                    Chat.Message.assistant(contentToString(msg.content).0, toolCalls: mlxTCs),
                    mlxToolCallIdentity(tcs),
                )
            }

            // Tool result. Id correlates the call; name tells the model WHICH tool
            // answered (upstream `Chat.Message.tool` carries it into the rendered
            // message, and an unlabelled result reads as noise on multi-call turns).
            // A result without an id cannot be correlated: it reaches the ledger under a
            // constant payload identity, never content-only equality (every HTTP face
            // refuses an uncorrelated result upstream of here; the constant keeps the
            // pool honest regardless of which face a future lane reaches it from).
            if msg.role == "tool" {
                let contentStr = contentToString(msg.content).0
                if let tid = msg.toolCallID {
                    let name = msg.name ?? toolNamesByID[tid]
                    return (
                        Chat.Message.tool(contentStr, id: tid, name: name),
                        mlxToolResultIdentity(id: tid, name: name),
                    )
                }
                return (Chat.Message(role: .tool, content: contentStr), "result|no-id")
            }

            // Default: content-based construction via general init
            switch msg.content {
            case .text(let text):
                return (Chat.Message(role: role, content: text), nil)
            case .parts(let parts):
                var textParts: [String] = []
                var images: [MLXLMCommon.UserInput.Image] = []
                var videos: [MLXLMCommon.UserInput.Video] = []
                var audios: [MLXLMCommon.UserInput.Audio] = []
                for part in parts {
                    if let text = part.text {
                        textParts.append(text)
                    }
                    if let img = part.imageUrl, let image = makeMLXImage(from: img.url) {
                        images.append(image)
                    }
                    if let video = part.videoUrl {
                        // Video URL into VLM. Upstream processes frames via Gemma4Processor.
                        // data: URLs must hit makeMLXVideo (temp file). A raw .url(dataURL)
                        // is unreadable by AVAsset (the video is dropped, zero video tokens).
                        let result = makeMLXVideo(from: video.url)
                        if let videoInput = result.video {
                            videos.append(videoInput)
                        }
                        if result.video != nil {
                            videoInputCount += 1
                        }
                        if let spoolFile = result.spooledURL {
                            spooledMedia.append(spoolFile)
                        }
                    }
                    if let audio = part.audioURL {
                        // Data URLs are decoded to temp .caf files via makeMLXAudio helper
                        let result = makeMLXAudio(from: audio.url)
                        if let audioInput = result.audio {
                            audios.append(audioInput)
                        }
                        if let spoolFile = result.spooledURL {
                            spooledMedia.append(spoolFile)
                        }
                    }
                }
                return (
                    Chat.Message(
                        role: role,
                        content: textParts.joined(separator: " "),
                        images: images,
                        videos: videos,
                        audios: audios,
                    ),
                    nil,
                )
            case nil:
                return (Chat.Message(role: role, content: ""), nil)
            }
        }
        var mlxMessages: [Chat.Message] = mlxPairs.map(\.message)
        let toolPayloads: [String?] = mlxPairs.map(\.toolPayload)

        // Delivery of perception media (image bytes/audio). Attach to the last user
        // message so VLMs receive actual pixels/audio. `hasMultimodalContent` already
        // refuses LLM-only turns, and perception media is injected only for VLMs
        // (loaded.isVlm), so the same guarantee holds here. Text/OCR frames stay on the system
        // path via contextText(). See mediaContentParts() doc.
        if loaded.isVlm {
            let perceptionMedia = await MainActor.run {
                PerceptionEngine.shared.mediaContentParts()
            }
            if !perceptionMedia.isEmpty {
                let perceptionSpooled = attachPerceptionMedia(
                    &mlxMessages,
                    mediaParts: perceptionMedia,
                    makeImage: makeMLXImage,
                    makeAudio: makeMLXAudio
                )
                spooledMedia.append(contentsOf: perceptionSpooled)
            }
        }

        // Pin what this turn cites before anything can go looking for files to collect
        // (the session pool sweeps at acquire, and eviction can arrive from another
        // request's thread at any point up to the release below).
        MediaSpool.pin(spooledMedia)

        let genParams = makeGenerateParameters(
            from: sampling,
            maxTokens: options.maxTokens,
            kvCacheQuant: config.kvCacheQuantization,
            progressHandler: { processed, total in
                continuation.yield(
                    .init(kind: .prefillProgress(processed: processed, total: total))
                )
            },
        )
        // The other half of the `max_tokens` audit: the handler line says what the client
        // asked (`wireMaxTokens=`), this one says what generation was actually handed. When
        // the two disagree, the drop is between them; when they agree and the response still
        // overshoots, the budget came in beside the call. On the pooled session this turn
        // reused. Measured 10-19 exactly that way (asked 8, spent 64, both lines said 8);
        // `MLXSessionPool.acquire` now refreshes the reused session's parameters and logs the
        // override, and probe 14 §7 fails the run if a turn spends more than it asked for.
        let engineMaxTokens: String = genParams.maxTokens.map { String($0) } ?? "unlimited"
        let optionsMaxTokens: String = options.maxTokens.map { String($0) } ?? "nil"
        let guidedThisTurn: String = options.grammarSchema == nil ? "no" : "yes"
        logger.info(
            "Generation budget: maxTokens=\(engineMaxTokens) optionsMaxTokens=\(optionsMaxTokens) guided=\(guidedThisTurn)"
        )

        // Build speculative decoding config once before inference body.
        // CPU channel: disable session pool + speculative decoding (no shared memory, no Metal kernel).
        let specConfig: MLXLMCommon.SpeculativeDecodingConfig?
        if computeChannel == .cpu {
            specConfig = nil
        } else {
            specConfig = loaded.createSpeculativeConfig()
        }

        // Request-level stop sequences. Pull out before inference body to avoid self-capture
        let requestStopSequences = (sampling.stopSequences ?? []).filter { !$0.isEmpty }

        // Hoist sessionPool, mlxHandle, logger before creating inference closure.
        // CPU channel: bypass session pool (KV cache not reusable across device boundaries).
        let poolRef: MLXSessionPool?
        if computeChannel == .cpu {
            poolRef = nil
        } else {
            poolRef = sessionPool
        }
        let handleRef = mlxHandle
        let log = self.logger

        // runInferenceBody: session acquisition → generation → pool release
        /// When useGuidedGeneration is true, routes through GuidedGenerationLoop
        /// for grammar-constrained output (tool calls, JSON schema).
        /// Otherwise uses upstream ChatSession.streamDetails for standard generation.
        ///
        /// Bridge: when tools are registered, we pass them to ChatSession along with
        /// a toolDispatch closure that routes ToolCall → ToolRegistry.call() and back.
        /// This activates ChatSession's own tool-dispatch agent loop instead of relying
        /// solely on the local AgentLoop coordinator.
        func runInferenceBody(wiredMemoryTicket: MLX.WiredMemoryTicket?) async throws {
            // Phase timing for the stretch a client waits before generation even
            // starts. Live probe (10-13) measured the first request of every fresh
            // process at ~120s while the model, tokenizer, grammar and prewarm were
            // all ready within 7s, with nothing in the log to attribute it. Two
            // numbers separate the suspects: time spent inside pool.acquire (engine /
            // session side) versus everything before it (prompt build, perception,
            // tool surface, memory). Only logged when it actually hurts.
            let preAcquireStart = ContinuousClock.now
            // elapsedMs / fetchPerceptionContext: zero-capture helpers, promoted to file
            // scope (next to promptMessagesCarryingInstructions) in the decomposition pass.
            // A caller that sends no conversation id (any OpenAI-compatible client)
            // must not collapse onto one shared session: a ChatSession carries its KV
            // and transcript, so a single "ephemeral" key made independent requests
            // answer from each other's context. Derive the identity from the
            // conversation's own leading user message instead. Stable across the
            // turns a stateless client resends (prefix reuse keeps working) and
            // distinct across conversations (no shared session, no shared snapshot).
            let convKey: String =
                conversationId
                ?? "\(modelId):anon:\(ConversationIdentity.seed(messages: mlxMessages))"
            // One identity for this agent turn, handed to the registry so its
            // zero-new-information ladder resets at the turn boundary instead of counting
            // across every turn the conversation ever has (codex counts per turn). Fresh
            // per invocation: this function runs once per user-visible turn on both lanes.
            // A wire handler that owns an audit of this turn (Models/ClaimVsAudit.swift)
            // mints the key itself and hands it down, so the audit and the dispatches carry
            // one identity; every other caller keeps the engine-minted token.
            let turnToken = callerTurnToken ?? UUID().uuidString
            // Say out loud who owns the bytes this turn cited. If this turn never reaches
            // the pool (CPU channel, guided/MTP paths that close their own session), the
            // idle sweep is what eventually collects them. A fact worth naming in the log
            // rather than leaving to a disk walk.
            if !spooledMedia.isEmpty {
                log.info(
                    "Turn cites \(spooledMedia.count) spooled media file(s) for \(convKey) — kept while this session holds its pool slot, swept once no live session cites them"
                )
            }
            var chatSession: ChatSession?
            /// Full pooled session wrapper (carries message history for prefix matching).
            /// Used by releasePoolSlot to return the session with its history intact.
            var pooledSession: PooledChatSession?
            /// Collected assistant text from Standard reasoning/ChatSession path.
            /// Used to build MessageHistoryKey for pool message history before final release.
            var stdAccumulated: String?
            /// Whether upstream's ChatSession recorded this turn's final assistant message —
            /// the release site's only premise for booking a ledger key. Mirrors upstream
            /// `shouldRecord` (its tool-call term lives on the tool-payload route): content
            /// or produced reasoning, with no rejection and no consumer termination.
            var stdAssistantTurnRecorded = false
            /// Upstream's input-token count for this turn, kept until release so the
            /// video claim published on `/v1/models` can carry the prompt size it was
            /// earned with (nil when upstream reported no `.info`).
            var stdPromptTokenCount: Int?
            var registeredToolSpecs: [ToolSpec]?
            /// Names inside the surface that THIS server can execute. Every other
            /// declared name belongs to the caller: a call for it goes back on the
            /// wire as `tool_calls` instead of reaching `registry.call` (10-18,
            /// see `resolveToolSurface`).
            var locallyExecutableToolNames: Set<String> = []

            // Bridge ToolRegistry → ChatSession tools + toolDispatch
            // Upstream ToolCallingModeResolution.resolve("disallowed") →
            // enabledToolDefinitions = [] → !isEmpty check fails → skip tool path.
            // We must honor the same contract: when user explicitly sets "disallowed",
            // treat the tool table as empty regardless of what ToolRegistry provides.
            // Registry specs are an input to the surface, not its precondition:
            // with no registry (or none matching) the caller's own declarations
            // still describe this turn (`options.declaredToolSpecs`).
            let registrySpecs: [ToolSpec]
            if let registry = toolRegistry {
                registrySpecs = await registry.toToolSpecs()
            } else {
                registrySpecs = []
            }
            // P0-3 + 10-06 flip: the surface is resolved by ONE choke
            // (`resolveToolSurface`). nil (client declared nothing) is no
            // longer "full registry convenience". It is ZERO tools
            // (OpenAI wire semantics). Live evidence for the flip: a
            // no-tools "count to ten" request got the full 39-tool
            // surface, hallucinated a truncated tool call, and the
            // corrective echo shipped as the assistant answer.
            let (surface, localToolNames, route) = resolveToolSurface(
                specs: registrySpecs,
                declaredNames: options.declaredToolNames,
                declaredSpecsJSON: options.declaredToolSpecsJSON,
                callerOwnsDeclaredTools: options.callerOwnsDeclaredTools)
            log.info(
                "Tool surface [\(route)]: \(surface.count)/\(registrySpecs.count) injected")
            if !surface.isEmpty,
                options.toolCallingMode?.lowercased() != "disallowed"
            {
                registeredToolSpecs = surface
                locallyExecutableToolNames = localToolNames
                if localToolNames.isEmpty {
                    log.info(
                        "Declared tools are caller-owned — any call returns as tool_calls (no local dispatch)"
                    )
                }
            }

            // MARK: - macOS 27: LanguageModelSession bridge
            // LanguageModelSession → Executor.respond() → ToolCallingModeResolution
            // + Think-then-Call + AllowedToolOutputRouter + CompletionReserve
            // All activated by passing full tools/transcript/context options.
            #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
            // Vision carve-out: a request carrying image
            // content must NOT enter the FM bridge. The bridge rebuilds Chat
            // messages from the FoundationModels Transcript via
            // TranscriptConverter, whose only image route is
            // Segment.attachment(Transcript.ImageAttachment); the macOS 27 SDK
            // exposes NO public init for Transcript.ImageAttachment (interface
            // surface: `==`, `url`, `cgImage`, `ciImage`. Getters only), so
            // FMTranscriptHelpers drops every image on entry (documented at the
            // drop site) and generation runs blind. Live evidence: 64×64 red
            // square → gemma-4-e2b (VLM, VLMModelFactory) answered "I need an
            // image… provide a file path", 200 OK, prompt_tokens=187 (zero
            // vision tokens). Silent drop, confident wrong answer.
            // The else path feeds ChatSession the Chat.Message array directly
            // (images intact). The upstream MLX-VLM input surface, so a vision
            // request there keeps pixels reaching the model. Intentional
            // trade-off: a vision request yields the FM tools/reasoning
            // pipeline in exchange for vision actually working. The silent
            // blind-fallback is the regression being fixed.
            //
            // Audio parity (same structural blind spot as image): the check
            // above covered images only. An audio request (audios non-empty,
            // images empty) still enters the FM text path where its audio_url
            // bytes are silently dropped. Widen the gate to ALL media kinds:
            // any message with images/videos/audios routes to the else-path
            // ChatSession (`streamDetails(to: newMessages)`), which carries
            // ChatMessageMedia.audios through upstream respond() intact.
            let hasMediaContent = mlxMessages.contains {
                !$0.images.isEmpty || !$0.videos.isEmpty || !$0.audios.isEmpty
            }
            // Native tool calls (request.tools present) route OUT
            // of the one-shot FM guided path and INTO the ChatSession
            // toolDispatch agent loop. The FM path's
            // `streamResponse(to:schema:).collect()` executes the tool and
            // records the result in the transcript but does
            // NOT continue. The final model answer stays empty and
            // `full.content` is a THROWing
            // init. The ChatSession path (`chatSession.toolDispatch = toolDispatchClosure`)
            // IS the loop that restarts on tool calls. MLXLMCommon owns it.
            // json_schema (no tools) stays on FM guided: schema-constrained
            // single-shot output is guided's real job.
            let hasNativeTools = options.hasNativeTools
            if #available(macOS 27.0, iOS 27.0, *), let mlxLM = loaded.mlxLanguageModel,
                !hasMediaContent, !hasNativeTools
            {
                log.info("Using LanguageModelSession (macOS 27 SDK path)")

                // Observe: FM path declares .reasoning for all models (generic runtime).
                // Executor.respond() requires BOTH declaresReasoning AND
                // resolved.reasoningConfig; when reasoningConfig is nil the pipeline
                // naturally falls through to standard generation. Log the state so
                // debugging matches between declares and actual factory-injected config.
                let hasReasoningConfig =
                    (await handleRef.modelContainer.configuration.reasoningConfig) != nil
                log.debug(
                    "FM path reasoning capability: declared=true, factory_injected=\(hasReasoningConfig)"
                )

                // --- Build FM Tool array from ToolRegistry ---
                // tools: [] is the #1 degradation vector. It short-circuits
                // Executor.respond()'s entire tool-calling pipeline.
                var fmTools: [any FoundationModels.Tool]? = nil
                if let registry = toolRegistry {
                    // P0-3 + 10-06 flip: same single choke as the MLX path,
                    // nil (client declared nothing) = ZERO tools, never the
                    // implicit full surface. Agentic callers declare explicitly.
                    let specs = await registry.toToolSpecs()
                    // FM proxies wrap registry entries, so this path asks the
                    // choke for the registry-resolved set and keeps only the
                    // names it can back with a proxy: a caller-owned tool has no
                    // FoundationModels.Tool to build, and inventing one would be
                    // an unverified promise on a macOS 27-only path.
                    let (surface, _, route) = resolveToolSurface(
                        specs: specs,
                        declaredNames: options.declaredToolNames)
                    if !surface.isEmpty {
                        let fmToolsArray = FMToolProxy.tools(
                            from: registry, toolSpecs: surface, log: log,
                            headless: options.headless, turnToken: turnToken,
                            workspaceDirectory: options.workspaceDirectory)
                        fmTools = fmToolsArray
                        log.info(
                            "Injected \(fmToolsArray.count) tools into FM session [\(route)]")
                    }
                }

                // --- Build transcript with full conversation history ---
                // Previously only last user message text was passed. Now we
                // send system instructions + full message pairs + tool definitions
                // so Executor.respond() has correct KV cache context.
                let sdkInstructions: String? =
                    (systemInstructions?.isEmpty == false)
                    ? systemInstructions
                    : nil
                let transcript = FMTranscriptHelpers.build(
                    systemInstructions: sdkInstructions,
                    messages: mlxMessages,
                    tools: fmTools
                )

                // Create session with tools + transcript (not just instructions)
                let langSession = LanguageModelSession(
                    model: mlxLM,
                    tools: fmTools ?? [],
                    transcript: transcript
                )

                // --- GenerationOptions: sampling params ---
                // Resolution extracted to FMOptionResolver (verbatim).
                let samplingMode: GenerationOptions.SamplingMode? =
                    FMOptionResolver.samplingMode(from: sampling)
                // toolCalling mode must match actual tool state.
                // Resolution extracted to FMOptionResolver (rationale lives there).
                let tcMode: FoundationModels.GenerationOptions.ToolCallingMode =
                    FMOptionResolver.toolCallingMode(
                        toolsPresent: fmTools?.isEmpty == false,
                        explicitToolChoice: options.toolCallingMode)
                let genOpts: GenerationOptions = GenerationOptions(
                    samplingMode: samplingMode,
                    temperature: sampling.temperature,
                    maximumResponseTokens: options.maxTokens,
                    toolCallingMode: tcMode
                )

                // --- ContextOptions: reasoning level ---
                // Resolution extracted to FMOptionResolver (rationale lives there).
                let ctxOpts: ContextOptions = FMOptionResolver.contextOptions(
                    explicitReasoningLevel: options.reasoningLevel,
                    enableReasoning: options.enableReasoning,
                    log: log)

                // --- Guided generation: when grammarSchema is present,
                // use FM's schema-constrained streamResponse overload.
                // ResponseStream<GeneratedContent> yields GeneratedContent which
                // conforms to ConvertibleFromGeneratedContent. Use String.init
                // to extract text from the schema-validated output.
                // GenerationSchema 的 Codable 是 canonical 形状
                // （必须带 x-order/title），grammarSchema 是标准 JSON Schema →
                // 走 DynamicGenerationSchema 树（与 FMToolBridge 同路），不 decode。
                // Resolution extracted to FMOptionResolver (verbatim).
                let fmGuidedSchema: FoundationModels.GenerationSchema? =
                    FMOptionResolver.guidedSchema(from: options.grammarSchema)

                // use actual user prompt text instead of empty string.
                // streamResponse(to:) forwards to Executor.respond() which calls
                // TranscriptConverter.mlxMessages(). When the transcript contains
                // only instructions + empty response pairs (no prompt entry),
                // mlxMessages returns [] and upstream crashes at L943 with
                // "Cannot respond with empty messages". Extract the last user
                // message from mlxMessages to provide the actual input.
                let fmPromptText = FMTranscriptHelpers.lastUserPromptText(
                    from: mlxMessages as [MLXLMCommon.Chat.Message])

                do {
                    // Reasoning routing + stop sequence for FM path.
                    // Both guided and regular branches previously emitted .text only,
                    // bypassing ReasoningEventEmitter (no reasoning segmentation) and
                    // not checking requestStopSequences. Wire same patterns as MTP/standard.
                    let fmReasoningConfig = await handleRef.modelContainer.configuration
                        .reasoningConfig
                    var fmEmitter: ReasoningEventEmitter?
                    if let rc = fmReasoningConfig {
                        let primed =
                            switch rc.promptStrategy {
                            case .alwaysOn: true
                            case .templateFlag(_, let defaultOn): defaultOn
                            case .none: false
                            }
                        fmEmitter = ReasoningEventEmitter(config: rc, primedInside: primed)
                    }
                    var fmAccumulated = ""
                    // 无显式 level → 上游 thinkingEnabled(nil) 落到模型模板默认（Qwen3.5
                    // enable_thinking 默认 ON）→ thinking-only 输出时 SDK 的 String 投影
                    // content 合法地为空，token 全在 reasoning。上游 MLXLanguageModel
                    // 把 thinking/response 作为独立 channel 事件（destination .reasoning /
                    //  .response），SDK 对应产出
                    // Transcript.Entry.reasoning（macOS 27）+ usage.output.reasoningTokenCount。
                    // 三仓（coreai-models / mlx-swift-lm / codex）消费面共识：thinking 是
                    // 独立事件流，不丢弃、不默认关。ocoreai 非 FM 路也 emit .reasoning。
                    // FM 路按同一语义补齐。
                    var fmUsageTotal: Int?
                    var fmUsageReasoning: Int?
                    // Reasoning entries already emitted across incremental snapshots.
                    // The same reasoning entry appears in every subsequent snapshot's
                    // `transcriptEntries` (cumulative transcript); without this dedup
                    // a thinking block would be yielded once per snapshot.
                    var fmSeenReasoning: Set<String> = []

                    // thinking → .reasoning 事件（SDK 已按 Entry 分段），response → .text
                    // （无推理配置时同），stop-sequence 语义同 MTP/standard 路。
                    // 返回 true 表示命中 stop 序列（checkStopSequence 已 yield .done）。
                    //
                    // 参数语义（与 checkStopSequence 对齐）：
                    //  fullText。当前累计 response 文本（`accumulated` 面：用于 hasSuffix 检 stop）
                    //  deltaText。本次新增片段（`segment`   面：emit 给客户端/送 emitter 的增量）
                    // ReasoningEventEmitter 是有状态扫描器（pendingPrefix / inside /
                    // hasClosedReasoning，见 mlx-swift-lm ReasoningEventEmitter.swift 头注释
                    // "feed it each decoded chunk via process(_:)"）；必须喂 delta，重喂 fullText
                    // 会把已 emit 的片段重复路由 → 丢字 / 重复 reasoning。非 FM 路径
                    // (L3540 区) 喂 delta 即此语义的既有参照。
                    func fmEmit(
                        fullText: String,
                        deltaText: String,
                        entries: some Sequence<FoundationModels.Transcript.Entry>
                    ) -> Bool {
                        var hit = false
                        // Enclosing scope (L2396) already guarantees macOS 27 / iOS 27,
                        // the inner `#available(macOS 27.0, *)` was a redundant check.
                        for entry in entries {
                            guard case .reasoning(let r) = entry else { continue }
                            // Dedup across incremental snapshots: reasoning entry 在快照
                            // 间复用同一 identity（Equatable → 取 debugDescription 做稳定键，
                            // 不依赖具体 id 字段）；首次看到才 emit / stop-check。
                            let key = String(reflecting: r)
                            if fmSeenReasoning.contains(key) { continue }
                            fmSeenReasoning.insert(key)
                            var reasonText = ""
                            for seg in r.segments {
                                if case .text(let t) = seg {
                                    reasonText += t.content
                                }
                            }
                            if !reasonText.isEmpty,
                                checkStopSequence(
                                    segment: reasonText,
                                    accumulated: fullText,
                                    eventKind: { .reasoning($0) },
                                    tokenCount: nil,
                                    tokenFallback: 0,
                                    requestStopSequences: requestStopSequences,
                                    continuation: continuation,
                                    metrics: metrics,
                                ).0
                            {
                                hit = true
                                break
                            }
                        }
                        if hit || deltaText.isEmpty {
                            if !deltaText.isEmpty { fmAccumulated = fullText }
                            return hit
                        }
                        fmAccumulated = fullText
                        if let e = fmEmitter {
                            var emitter = e
                            for segment in emitter.process(deltaText) {
                                switch segment {
                                case .reasoning(let segText):
                                    if checkStopSequence(
                                        segment: segText,
                                        accumulated: fmAccumulated,
                                        eventKind: { .reasoning($0) },
                                        tokenCount: nil,
                                        tokenFallback: 0,
                                        requestStopSequences: requestStopSequences,
                                        continuation: continuation,
                                        metrics: metrics,
                                    ).0 {
                                        hit = true
                                        break
                                    }
                                case .response(let segText):
                                    if checkStopSequence(
                                        segment: segText,
                                        accumulated: fmAccumulated,
                                        eventKind: { .text($0) },
                                        tokenCount: nil,
                                        tokenFallback: 0,
                                        requestStopSequences: requestStopSequences,
                                        continuation: continuation,
                                        metrics: metrics,
                                    ).0 {
                                        hit = true
                                        break
                                    }
                                }
                            }
                            // Stateful scanner: process(_:) 推进 inside/pendingPrefix/
                            // hasClosedReasoning，值语义必须写回，否则下个 snapshot 丢失
                            // 分词状态（跨 chunk 的 <tool_call> 前缀 pending 会重扫/重复路由）。
                            fmEmitter = .init(emitter)
                        } else if checkStopSequence(
                            segment: deltaText,
                            accumulated: fmAccumulated,
                            eventKind: { .text($0) },
                            tokenCount: nil,
                            tokenFallback: 0,
                            requestStopSequences: requestStopSequences,
                            continuation: continuation,
                            metrics: metrics,
                        ).0 {
                            hit = true
                        }
                        return hit
                    }

                    func fmFinishFinal(_ reason: StopReason) {
                        continuation.yield(
                            .init(
                                kind: .done(
                                    reason,
                                    tokenCount: fmUsageTotal,
                                    tokPerSec: nil,
                                    promptTokPerSec: nil,
                                    reasoningTokenCount: fmUsageReasoning
                                )
                            ))
                        continuation.finish()
                    }

                    if let guidedSchema = fmGuidedSchema {
                        log.info("FM path: guided generation with schema constraints")
                        // consume via collect()（SDK AsyncIterator 本环境不产出）
                        let full = try await langSession.streamResponse(
                            to: fmPromptText,
                            schema: guidedSchema,
                            options: genOpts,
                            contextOptions: ctxOpts
                        ).collect()
                        if full.usage.output.totalTokenCount > 0 {
                            fmUsageTotal = full.usage.output.totalTokenCount
                        }
                        fmUsageReasoning = full.usage.output.reasoningTokenCount
                        let text = (try? String(full.content)) ?? ""
                        // collect() 一次性全量：fullText == deltaText（单快照，无增量序列）。
                        let stopHit = fmEmit(
                            fullText: text, deltaText: text, entries: full.transcriptEntries)
                        if Task.isCancelled || cancellation.isCancelled {
                            fmFinishFinal(.cancelled)
                        } else if stopHit {
                            // checkStopSequence 已 yield .done(.stopSequence)，不能再发
                            continuation.finish()
                        } else {
                            fmFinishFinal(.eos)
                        }
                        return
                    } else {
                        // 本机 macOS 27 下 SDK 的 AsyncIterator 不产出 snapshot，
                        // collect() 正常返回全量内容（上游 .swiftinterface 列为公开 API）。
                        let full = try await langSession.streamResponse(
                            to: fmPromptText,
                            options: genOpts,
                            contextOptions: ctxOpts
                        ).collect()
                        if full.usage.output.totalTokenCount > 0 {
                            fmUsageTotal = full.usage.output.totalTokenCount
                        }
                        fmUsageReasoning = full.usage.output.reasoningTokenCount
                        // collect() 一次性全量：fullText == deltaText（单快照，无增量序列）。
                        let stopHit = fmEmit(
                            fullText: full.content,
                            deltaText: full.content,
                            entries: full.transcriptEntries
                        )
                        if Task.isCancelled || cancellation.isCancelled {
                            fmFinishFinal(.cancelled)
                        } else if stopHit {
                            // checkStopSequence 已 yield .done(.stopSequence)，不能再发
                            continuation.finish()
                        } else {
                            fmFinishFinal(.eos)
                        }
                        return
                    }
                } catch {
                    // Typed surface for context exhaustion. Parity with the
                    // non-FM path (AppError.contextWindowExhausted, "start a
                    // fresh conversation"). The SDK payload carries the real
                    // `tokenCount` + `contextSize`; surface both instead of a
                    // bare `localizedDescription` so the UI can direct the
                    // user to a fresh session rather than retry-looping on a
                    // generic string.
                    let msg = FMErrorClassifier.message(for: error)
                    if let fmError = error as? FoundationModels.LanguageModelError,
                        case .contextSizeExceeded(let detail) = fmError
                    {
                        log.error(
                            "FM contextSizeExceeded: \(detail.tokenCount) tokens vs contextSize \(detail.contextSize)"
                        )
                    } else {
                        log.error("LanguageModelSession error: \(msg)")
                    }
                    continuation.yield(.init(kind: .error(msg)))
                    continuation.finish()
                    return
                }
            }
            #endif

            // Unified processing config for VLM resize. Consistent across all
            // inference paths (ChatSession, Guided gen, MTP). Value read from config
            // so users can tune per-image token overhead.
            let sessionProcessing = MLXLMCommon.UserInput.Processing(
                resize: config.vlmImageResize
            )

            // ChatSession path: acquire or create session
            // Always create chatSession. Guided path (grammarSchema) and MTP/standard path
            // all consume the shared chatSession variable below. Even when useGuidedGeneration
            // is true, the guided path may fall through (e.g., multimodal + grammar conflict)
            // and still need a valid session.
            // Hoist registry ref before closure. ToolRegistry is an actor, capture is safe
            // Tool dispatch via ChatSession's built-in restart loop (ChatSession.swift L1208).
            // When toolDispatch != nil, ChatSession collects .toolCall events internally,
            // executes them, and appends tool results as pending messages that trigger
            // another generation pass. All inside ChatSession.streamMap().
            //
            // Real-time .toolCall events:
            // - MTP path (L2437): direct event yield per iteration
            // - Std non-reasoning path (L2938): streamDetails emits .toolCall
            // - Std reasoning path: No tool calls (tools → mayRunReasoning == false)
            //
            // Double-serialization fix: removed tracker.post-hoc record + JSON roundtrip.
            // ChatSession.toolDispatch closure now calls registry directly, no intermediate
            // actor, no JSON encode/decode of MLXLMCommon.JSONValue.
            var toolDispatchClosure: (@Sendable (MLXLMCommon.ToolCall) async throws -> String)? =
                nil
            /// Immutable snapshot for the `@Sendable` closure below (a captured `var`
            /// cannot cross that boundary).
            let executableHere = locallyExecutableToolNames
            /// Installing a dispatcher tells upstream "execute every call and keep
            /// generating". True only for names this server owns. When the whole
            /// declared surface is caller-owned, no dispatcher is installed, so
            /// upstream hands each call back to us (`ChatSession.swift`: "if no
            /// toolDispatch the caller handles them via the transform") and the wire
            /// answers with `tool_calls` + `finish_reason: tool_calls`, which is the
            /// OpenAI contract: the caller executes what the caller declared.
            let dispatchesOwnedTools = registeredToolSpecs == nil || !executableHere.isEmpty
            if let registry = toolRegistry, dispatchesOwnedTools {
                // Double-serialization fix: removed tracker record + JSON roundtrip.
                // Previously: MLXLMCommon.JSONValue → JSONSerialization → String → registry.call().
                // Now: MLXLMCommon.JSONValue → direct registry.call() via .anyValue.
                toolDispatchClosure = {
                    [registry, logger = self.logger, headless = options.headless, continuation]
                    toolCall in
                    // capture headless by value (Bool = Sendable, snapshot of the
                    // request flag for this inference).
                    // MLXLMCommon.ToolCall carries JSONValue args that need JSON-string
                    // serialization for ToolRegistry.call(arguments: String).
                    // Previously this went through _InterceptedToolCallTracker (JSON roundtrip)
                    // which added post-hoc delay; now direct inline serialization.
                    let dispId = toolCall.id ?? ""
                    let dispName = toolCall.function.name
                    // Caller-owned tool: declared by the client, not registered
                    // here, so the CLIENT executes it. Hand the call back on the
                    // wire. Running `registry.call` on it could only ever yield a
                    // not-found string, which let the model narrate around a call
                    // nobody ran while the client waited for a call it never got.
                    guard executableHere.contains(dispName) else {
                        logger.info(
                            "Tool call returned to caller (declared here, owned by the client): \(dispName)"
                        )
                        continuation.yield(
                            .init(kind: .toolCall(InferenceEvent.mlxToolCall(from: toolCall))))
                        return
                            "\(ToolResultMeta.callerHandoffMarker) \(dispName) is the caller's tool — the caller executes it and sends back the result]"
                    }
                    let dispStart = ContinuousClock.now
                    let execStart = ExecStartBox()
                    let argsDict =
                        toolCall.function.arguments
                        .mapValues { $0.anyValue } as? [String: Any] ?? [:]
                    // Truthful completion event (codex `function_call_output` baseline): duration,
                    // failure and. On failure. The arguments that missed are decided in one home,
                    // `ToolResultPublisher.emit`, so the std and MTP lanes cannot diverge.
                    // The duration opens at the registry's post-approval instant when it reports
                    // one (the approval prompt is the human's time); a call refused before that
                    // report keeps the dispatch window. Denial was the whole event.
                    let emitToolResult: (String, String?) -> Void = {
                        summary, failure in
                        ToolResultPublisher.emit(
                            continuation,
                            id: dispId, name: dispName,
                            summary: summary, failure: failure,
                            startedAt: execStart.instant ?? dispStart,
                            arguments:
                                failure == nil
                                ? nil
                                : ToolResultMeta.argumentsDigest(argsDict)
                        )
                    }

                    // replace fatalError with graceful error response
                    // (tool args should always serialize, but release must not crash)
                    guard
                        let data = try? JSONSerialization.data(
                            withJSONObject: argsDict,
                            options: []
                        ),
                        let jsonArgs = String(data: data, encoding: .utf8)
                    else {
                        logger.error(
                            "Tool dispatch: args serialization failed for \(toolCall.function.name)"
                        )
                        emitToolResult("[dispatch_error: 参数序列化失败]", "参数序列化失败")
                        return
                            "[tool_dispatch_error: could not serialize arguments for \(toolCall.function.name)]"
                    }

                    // Tool-failure recovery (codex semantics): a handler-level failure
                    // (bad path, oversized read, ...) is returned to the model AS a
                    // tool-result error string so it can self-correct and retry,
                    // instead of propagating `try` and hard-aborting the whole
                    // ChatSession loop (upstream ChatSession L1411/1434: toolDispatch
                    // throw → stream terminates → 500, zero recovery path for the
                    // model). Security preflight denials still throw (before the
                    // handler), so authz behavior is unchanged.
                    let toolResult: String
                    do {
                        toolResult = try await registry.call(
                            toolCall.function.name,
                            arguments: jsonArgs,
                            caller: "mlx_engine",
                            headless: headless,
                            conversationKey: convKey,
                            turnToken: turnToken,
                            workspaceDirectory: options.workspaceDirectory,
                            onExecutionStart: { execStart.instant = $0 }
                        )
                    } catch let error as ToolError {
                        // Past the second budget refusal the turn is over, whatever upstream's
                        // restart loop would otherwise do next: this lane owns no loop of its own.
                        Self.enforceTurnBudget(error, cancellation: cancellation)
                        logger.warning(
                            "Tool call failed — surfacing to model for recovery: \(error)")
                        // Denial honesty: a denied tool NEVER executed. Small
                        // models otherwise hallucinate completion ("已创建文件"
                        // over an empty directory. Observed live 10-08 on
                        // gemma-1.5B headless). The tool-result text is the
                        // model's only memory of this call; make the non-event
                        // unambiguous in it, not just in our logs.
                        let recoveryText = Self.toolRecoveryText(for: error)
                        emitToolResult(
                            ToolResultMeta.summary(recoveryText),
                            error.localizedDescription)
                        return recoveryText
                    } catch {
                        logger.warning(
                            "Tool call failed — surfacing to model for recovery: \(error)")
                        let recoveryText = Self.toolRecoveryText(for: error)
                        emitToolResult(
                            ToolResultMeta.summary(recoveryText),
                            error.localizedDescription)
                        return recoveryText
                    }
                    // P-S2: Append fresh perception context to tool result so the model
                    // sees updated environment state on each tool dispatch iteration.
                    // Uses MainActor.run to bridge @MainActor PerceptionEngine boundary.
                    let freshContext = await fetchPerceptionContext()
                    // Mid-turn steering (non-MTP / native ChatSession path): the
                    // upstream loop owns generation internally and exposes no message
                    // seam, so steers ride the tool-result tail. The same proven
                    // injection channel P-S2 uses for perception context. The model
                    // reads it as part of this tool's outcome and course-corrects
                    // on the next iteration. Un-drained steers still reach the model
                    // via the persisted transcript on the next request (never lost).
                    let steers = SteerQueue.shared.drain(sessionKey: convKey)
                    let steerText =
                        steers.isEmpty ? "" : SteerQueue.renderAsUserText(steers)
                    if !steerText.isEmpty {
                        logger.info(
                            "Steering injected via tool-result tail: \(steers.count) message(s)"
                        )
                    }
                    if !freshContext.isEmpty {
                        emitToolResult(ToolResultMeta.summary(toolResult), nil)
                        var out = toolResult + "\n" + freshContext
                        if !steerText.isEmpty { out += "\n" + steerText }
                        return out
                    }
                    emitToolResult(ToolResultMeta.summary(toolResult), nil)
                    if !steerText.isEmpty {
                        return toolResult + "\n" + steerText
                    }
                    return toolResult
                }
            }

            // Two questions, two answers. `mayRunReasoning` asks which lane the turn runs on
            // (upstream Executor.respond()'s mayRunReasoningPath). `thinkingFlagApplies` asks
            // whether the caller's thinking preference may reach the template at all, and
            // tools were never the reason it could not: since lm #563 the decoder that parses
            // tool calls on the ChatSession lane splits reasoning too, and upstream's own
            // respond() injects the thinking key for tool-bearing turns. The MTP lane already
            // follows it (`mtpToolAwareContext`). Gating both on tools
            // silently ignored `reasoning:true` on every tool-bearing turn: probe 44 §2 measured
            // `reasoning_content` empty there. A grammar IS the pair that cannot compose with
            // thinking. The constrained loop truncates thinking tokens (the `.alwaysOn` guard
            // below), so a schema still suppresses the flag.
            // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift reasoning: modelConfiguration.reasoningConfig.map
            // A history carrying tool metadata cannot ride the reasoning lane: that lane
            // snapshots `(role, content)` pairs (below), which erases `tool_calls` and the
            // result pairing, and the template renders results only through the assistant's
            // forward-scan. Probe 57 measured a ~2 500-token result billing 5 tokens.
            // Same exclusion as media above: refuse the flat lane, render through ChatSession.
            let historyCarriesToolMetadata =
                messages.contains { $0.role == "tool" || ($0.toolCalls?.isEmpty == false) }
            let mayRunReasoning =
                (registeredToolSpecs ?? []).isEmpty
                && options.grammarSchema == nil && !historyCarriesToolMetadata
            let thinkingFlagApplies = options.grammarSchema == nil

            // Snapshot reasoningConfig once here (replaces the second actor hop at L1807
            // which repeated the same .configuration.reasoningConfig lookup).
            let reasoningConfig = await handleRef.modelContainer.configuration.reasoningConfig
            // Mirror upstream thinkingEnabled(for:) reasoning-level resolution (single
            // source of truth: ReasoningResolution.thinkingEnabled, shared with the MTP
            // path so the two cannot diverge):
            //  level set → on/off per level (disabling levels → enableReasoning ?? false)
            //  level nil → explicit `reasoning` bool, else nil (template default)
            // Upstream L1329-1349 (FM path) does the same for chat session.
            let thinkingEnabled = ReasoningResolution.thinkingEnabled(
                reasoningLevel: options.reasoningLevel,
                enableReasoning: options.enableReasoning
            )
            var baseReasoningContext: [String: any Sendable]?
            if thinkingFlagApplies,
                let rc = reasoningConfig
            {
                do {
                    baseReasoningContext = try rc.promptStrategy.additionalContext(
                        forThinkingEnabled: thinkingEnabled
                    )
                } catch {
                    if let err = error as? MLXLMCommon.ReasoningError,
                        err == .cannotDisableReasoning
                    {
                        log.warning(
                            "Model \(modelId) cannot disable reasoning — ignoring user request"
                        )
                    }
                    baseReasoningContext = nil
                }
            } else if !thinkingFlagApplies,
                reasoningConfig != nil
            {
                log.info(
                    "Thinking flag suppressed — a grammar schema is present; the constrained loop truncates thinking tokens"
                )
                baseReasoningContext = nil
            } else {
                baseReasoningContext = nil
            }
            // Wire-not-brain reasoning effort: inject the caller's raw
            // value into the jinja chat-template context. The model template
            // reads it only with thinking enabled and validates it itself
            // (Qwen3.8 raise_exception). No local mapping. The word table is
            // codex-aligned; unsupported values are the model's to reject.
            let reasoningContext: [String: any Sendable]? =
                ReasoningEffortWire.context(baseReasoningContext, rawValue: options.reasoningEffort)

            // Track which messages to feed to ChatSession. ChatSession accumulates
            // KV cache internally. On pool hits we only feed the suffix starting at
            // divergenceIndex, on pool miss / no pool we feed the full history.
            var newMessages: [Chat.Message]
            var divergenceIndex: Int = 0
            // Keep pool reference in scope beyond the if-let block so guided gen / MTP /
            // std reasoning paths (below) can return the slot early when they can't
            // reuse ChatSession's private cache.
            let poolRefForRelease = poolRef
            _ = poolRefForRelease  // used below in guided gen / MTP / std reasoning early-release

            /// Which lane will generate this turn, decided once, before the pool is asked
            /// for anything. Guided gen and MTP build their own KV cache and hand the
            /// pooled slot back before generating (`Self.reasoningSafeForConstrainedPaths`
            /// gates the guided branch; the MTP branch checks the drafter), so nothing the
            /// pooled session holds can pay for those turns.
            ///
            /// This is asked *before* acquire rather than answered after it because the pool
            /// is the site that books a divergence in `reuseRefusals` and writes the
            /// "not reusable" line: an offer the caller would have to decline would leave
            /// both of those stating something the turn did not do. Measured 10-22 (probe
            /// 27 §5) on an edited resend carrying `response_format: json_object`: the log
            /// said "Session REWOUND … instead of re-prefilling 2" and the turn then paid
            /// all 753 tokens cold through GuidedGenerationLoop.
            let turnCarriesMedia = mlxMessages.contains {
                !$0.images.isEmpty || !$0.videos.isEmpty || !$0.audios.isEmpty
            }
            let grammarLaneRequested = options.grammarSchema != nil
            // Read the model's reasoning pairing only when a grammar is actually requested:
            // it is the fact that decides whether the guided lane can run at all.
            let constrainedLaneIsSound: Bool
            if grammarLaneRequested {
                constrainedLaneIsSound = Self.reasoningSafeForConstrainedPaths(
                    await handleRef.modelContainer.configuration)
            } else {
                constrainedLaneIsSound = false
            }
            let routesAroundChatSession = Self.bypassesPooledChatSession(
                grammarSchemaPresent: grammarLaneRequested,
                constrainedLaneIsSound: constrainedLaneIsSound,
                mtpDrafterPresent: loaded.mtpDrafterContainer != nil,
                carriesMedia: turnCarriesMedia,
                messageCount: mlxMessages.count
            )
            /// Whether this turn's KV lands in the session the pool handed back.
            ///
            /// Guided gen and MTP already answer no here. The std-reasoning lane must too:
            /// it renders its own `LMInput` and calls `generateTokensTask` with `cache:`
            /// unset (upstream defaults that parameter to nil), so its prompt starts from an empty cache and
            /// anything withheld from it is simply not in the model's context. Measured
            /// 11-01, where a warm plain turn forgot a fact its cold twin answered. The same
            /// conversation on the `ChatSession` route reused 768 of 789 tokens and answered
            /// correctly, so the lane, not the pool, is what cannot skip the prefill.
            /// One flag, three consumers: what the feed carries, whether a rewind is worth
            /// offering, and whether this turn's messages may enter the pool's ledger.
            /// Offering. Mirrors the routing condition at `if mayRunReasoning, let rc = …,
            /// !turnCarriesMedia` below: a media turn rides ChatSession, and its KV lands in
            /// the pooled session like any std turn.
            // Measured 12-07: the lane ignored an explicit thinking-off, so every plain turn on
            // a reasoning-channel checkpoint bypassed the pool — 0 `Session pool HIT`, 0
            // `cached_tokens`, warm reuse dead. A thinking-off turn has nothing to segment.
            let runsOnPooledSession =
                !routesAroundChatSession
                && !(mayRunReasoning && reasoningConfig != nil && !turnCarriesMedia
                    && thinkingEnabled != false)

            /// This turn's message keys, computed once: they identify the conversation
            /// the KV cache will represent, for prefix matching at acquire and for the
            /// snapshot identity if the session is later evicted to disk. Tool payloads
            /// ride in from the conversion pass (index-paired), because upstream's
            /// `Tool` metadata is unreadable here.
            let poolPromptKeys: [MessageHistoryKey] = zip(mlxMessages, toolPayloads).map {
                MessageHistoryKey.from($0, toolPayload: $1)
            }

            if let pool = poolRef {
                let keys = poolPromptKeys
                let acquireStart = ContinuousClock.now
                let acquired = await pool.acquire(
                    from: handleRef.modelContainer,
                    modelId: modelId,
                    conversationId: convKey,
                    genParams: genParams,
                    speculativeDecoding: specConfig,
                    instructions: systemInstructions,
                    processing: sessionProcessing,
                    prefixMessages: keys,
                    laneRunsOnPooledSession: runsOnPooledSession
                )
                let readyAt = ContinuousClock.now
                let acquireMs = elapsedMs(acquireStart.duration(to: readyAt))
                let totalMs = elapsedMs(preAcquireStart.duration(to: readyAt))
                // ``TimingHooks.overallMs`` starts at request entry, so the difference
                // between it and totalMs is queueing plus handler work that ran before
                // this body. The stretch no existing log covered, and where the
                // measured ~120s first-request stall actually lands.
                let sinceRequestMs = Int(metrics.overallMs)
                if totalMs > 1_000 || sinceRequestMs > 1_000 {
                    log.info(
                        "Ready to generate \(sinceRequestMs)ms after request start for \(convKey) — \(acquireMs)ms in session-pool acquire, \(totalMs)ms inside the inference body before it, \(max(0, sinceRequestMs - totalMs))ms before the body (queue + handler prep)"
                    )
                }
                chatSession = acquired.pooled.session
                pooledSession = acquired.pooled
                divergenceIndex = acquired.divergenceIndex
                // Pool slot is released at end of inference body (below).
                // Early-release paths (guided gen / MTP / std on pool hit) release
                // via poolRefForRelease and nil out chatSession to prevent double release.
                if let rewind = acquired.rewind, rewind.historyEnd < mlxMessages.count {
                    // The pool refused this conversation but left a resumable cache behind:
                    // `fork(history:)` gives back a session that
                    // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift func fork(history
                    // holds *this* transcript and keeps only the KV rows its prompt starts
                    // with, so an edited resend stops costing a full re-prefill. The fork is
                    // caller-side by history, not by necessity: `[Chat.Message]` was not
                    // `Sendable` when the split was made, and the conformance landed upstream
                    // (#810, 11-30) inside the 12-02 bump window. Hence the split still: the
                    // pool decided soundness, this site owns the messages.
                    let forked = await rewind.source.session.fork(
                        history: Array(mlxMessages[0 ..< rewind.historyEnd]))
                    // A fork inherits the parent's configuration, and sampling lives on the
                    // session rather than the call (the anchor names `generateParameters`), so a fork that
                    // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift public var generateParameters
                    // keeps last turn's knobs answers this turn under them. The same drift
                    // `staleSamplingFields` names on the pool-hit path.
                    let overriddenFields = MLXSessionPool.staleSamplingFields(
                        before: forked.generateParameters,
                        after: genParams
                    )
                    forked.generateParameters = genParams
                    chatSession = forked
                    pooledSession = PooledChatSession(
                        session: forked,
                        lastAccessedAt: .now,
                        cacheFileURL: rewind.source.cacheFileURL,
                        instructionsHash: rewind.source.instructionsHash,
                        modelId: modelId,
                        // From here this cache represents the shared prefix and nothing else;
                        // `release` extends the ledger with what this turn actually adds.
                        messageHistory: Array(
                            rewind.source.messageHistory[0 ..< rewind.historyEnd]),
                        mediaFiles: []
                    )
                    divergenceIndex = rewind.historyEnd
                    newMessages = Array(mlxMessages[rewind.historyEnd...])
                    log.info(
                        "Session REWOUND for \(convKey): history re-sent with a change at message \(rewind.historyEnd)/\(mlxMessages.count) — forking the resident cache onto the shared prefix and feeding the last \(newMessages.count) message(s) instead of re-prefilling \(rewind.historyEnd)"
                    )
                    if !overriddenFields.isEmpty {
                        log.info(
                            "Rewound session for \(convKey) — this turn overrides the knobs it was forked with: \(overriddenFields.joined(separator: ","))"
                        )
                    }
                } else if divergenceIndex >= mlxMessages.count, mlxMessages.last?.role != .assistant
                {
                    // A turn that still has something to answer is never allowed to feed its
                    // session nothing: an empty feed makes the model emit end-of-turn at once,
                    // and the request goes out as a success carrying one token (measured 10-22,
                    // the same prompt asked twice). The pool refuses this shape at the source
                    // (`canReusePooledSession`'s coverage premise); this is the backstop for
                    // every other producer of a divergence index, and it says so in the log
                    // rather than absorbing it silently. A feed ending with the assistant's own
                    // message is a continuation request, where feeding nothing is the point.
                    log.error(
                        "Feed would be empty for \(convKey) — divergence \(divergenceIndex) covers all \(mlxMessages.count) message(s); re-prefilling the whole transcript instead"
                    )
                    newMessages = mlxMessages
                } else if divergenceIndex > 0 {
                    // info, not debug: "the feed was deduped" is the premise a truncated answer
                    // would rest on, and an explanation nobody can read at the moment it
                    // matters is not an explanation (same reasoning as the reuse-refusal line).
                    log.info(
                        "Pool reuse for \(convKey) — divergence at \(divergenceIndex)/\(mlxMessages.count), passing \(mlxMessages.count - divergenceIndex) message(s) — skipping cached prefix"
                    )
                    // Cached prefix covers messages[..<divergenceIndex]; only feed the suffix.
                    newMessages = Array(mlxMessages[divergenceIndex...])
                } else {
                    // Pool hit but no prefix match (e.g. system instructions changed)
                    // or cold miss / pool miss. Pass full history including system
                    // instructions so processor.prepare() can prefill the complete context.
                    newMessages = mlxMessages
                }
                chatSession?.additionalContext = reasoningContext
                chatSession?.tools = registeredToolSpecs
                chatSession?.toolDispatch = toolDispatchClosure
            } else {
                // No pool. Always cold start
                newMessages = mlxMessages
                let spec: MLXLMCommon.SpeculativeDecodingConfig? = specConfig
                let gp: MLXLMCommon.GenerateParameters = genParams
                /// ChatSession creation. Reasoning context injected via
                /// reasoningConfig.promptStrategy.additionalContext().
                /// Upstream reasoningConfig already has the prompt strategy baked in via
                /// LLMModelFactory._load. The ReasoningEventEmitter below parses
                /// model-rendered thinking tags (ReasoningConfig.swift:160-124).
                ///
                /// components: custom logitProcessorFactory for grammar-constrained
                /// decoding (unused here. Guided path uses GuidedGenerationLoop).
                /// Penalty enforcement is automatic via
                /// GenerateParameters.processor(), independent of components.
                chatSession = ChatSession(
                    handleRef.modelContainer,
                    instructions: systemInstructions,
                    speculativeDecoding: spec,
                    generateParameters: gp,
                    components: .init(),
                    processing: sessionProcessing,
                    additionalContext: reasoningContext,
                    tools: registeredToolSpecs,
                    toolDispatch: toolDispatchClosure
                )
            }

            // The reasoning lane's measured price, read only by the bypass branch of
            // `SessionPool.release`; a pooled turn is priced at the session itself.
            var lanePricedBytes: Int?
            var lanePricedTokens: Int?

            // releasePoolSlot: RAII helper to release the pooled ChatSession
            // and nil it out. Safe to call multiple times. PooledSession == nil
            // on subsequent calls (no-op). Used by all inference paths including
            // the catch handler to guarantee pool slot is never leaked.
            // Swift 6 strict concurrency: clear locals BEFORE await to avoid
            // "sending 'chatSession' risks causing data races". Captured `pooled`
            // stays alive for the release call.
            func releasePoolSlot() async {
                if let pool = poolRefForRelease,
                    let pooled = pooledSession
                {
                    pooledSession = nil
                    chatSession = nil
                    await pool.release(
                        pooled: pooled,
                        modelId: modelId,
                        conversationId: convKey,
                        assistantMessage: nil,
                        mediaFiles: spooledMedia,
                        laneRunsOnPooledSession: runsOnPooledSession,
                        lanePricedBytes: lanePricedBytes,
                        lanePricedTokens: lanePricedTokens
                    )
                }
            }

            // Override: release pool slot with the assistant response for message
            // history extension. Called only after standard path completes.
            // Same Swift 6 pattern: clear locals before await.
            func releasePoolSlotWithAssistant(
                _ historyKey: MessageHistoryKey?, promptTokens: Int? = nil
            ) async {
                if let pool = poolRefForRelease,
                    let pooled = pooledSession
                {
                    pooledSession = nil
                    chatSession = nil
                    await pool.release(
                        pooled: pooled,
                        modelId: modelId,
                        conversationId: convKey,
                        promptMessages: poolPromptKeys,
                        assistantMessage: historyKey,
                        mediaFiles: spooledMedia,
                        laneRunsOnPooledSession: runsOnPooledSession,
                        lanePricedBytes: lanePricedBytes,
                        lanePricedTokens: lanePricedTokens
                    )
                }
            }

            /// The one place this process may claim that a model saw video.
            ///
            /// Deliberately NOT inside ``releasePoolSlotWithAssistant``: that helper is a
            /// no-op whenever there is no pooled session. The CPU lane sets `poolRef = nil`
            /// when the HardwareRouter degrades a turn, and a pool-disabled engine has no
            /// pool at all (EnginePool.swift). Both lanes still hand every frame to the
            /// processor, so keying the claim on the pool published `not_observed` for a
            /// video this server had already answered. Invariant 2 runs both ways: call the
            /// record on the completion path, next to the release, not inside it.
            func recordVideoDelivery(promptTokens: Int?) {
                guard videoInputCount > 0 else { return }
                videoDeliveries.record(
                    modelId: modelId, items: videoInputCount, promptTokens: promptTokens)
                log.info(
                    "Video delivered for \(modelId): \(videoInputCount) part(s) in a completed turn; /v1/models now reports video_input=delivered"
                )
            }

            do {
                // State for Guided/MTP branches. Standard ChatSession manages its own
                var actualTokenCount: Int?
                var generationTokPerSec: Double?
                var promptTokPerSec: Double?
                var lastStopReason: StopReason?
                // MTP speculative decoding metrics. Thread from MTPResult to .done
                var mtpProposedDraftTokens: Int?
                var mtpAcceptedDraftTokens: Int?
                var mtpPassthroughReason: String?

                // MARK: - Guided Generation Path (grammar-constrained)
                // NOTE: Guided path uses pure-text messagePairs. Cannot carry images/videos/audios.
                // Multimodal messages with grammar schema fall through to ChatSession (full round-trip).
                // Reasoning models fall through to ChatSession (Guided lacks ReasoningEventEmitter).
                // This mirrors upstream MTP path at L925 and aligns with MLXChatExample pattern
                // where Chat.Message carries images/videos directly without loss.
                // Compute effective maxTokens for guided gen: if user didn't specify one,
                // provide a reasonable default so guided gen isn't skipped unnecessarily.
                let effectiveMaxTokens = options.maxTokens ?? 2048

                if let schema = options.grammarSchema,
                    Self.reasoningSafeForConstrainedPaths(
                        await handleRef.modelContainer.configuration),
                    mlxMessages.allSatisfy({
                        $0.images.isEmpty && $0.videos.isEmpty && $0.audios.isEmpty
                    })
                {
                    // Guided gen creates its own KV cache scope inside GuidedGenerationLoop,
                    // so it can't reuse ChatSession's cache (private, only visible to ChatSession).
                    // Return the pooled slot before inference to avoid leaking; guided gen
                    // will cold-start with full message history.
                    if chatSession != nil {
                        log.debug(
                            "Pooled session acquired but guided gen can't reuse ChatSession cache — returning slot"
                        )
                        // Swift 6: clear refs before await to avoid data-race on chatSession
                        if let pool = poolRefForRelease, let pooled = pooledSession {
                            pooledSession = nil
                            chatSession = nil
                            await pool.release(
                                pooled: pooled,
                                modelId: modelId,
                                conversationId: convKey,
                                assistantMessage: nil,
                                // Its own cache scope: a planned zero from this session states nothing.
                                laneRunsOnPooledSession: false
                            )
                        }
                    }
                    log.info("Routing through GuidedGenerationLoop with grammar constraint")
                    try await handleGuidedGeneration(
                        // Built from the wire DTOs, not off `mlxMessages`: the DTOs are
                        // Sendable and still carry the tool-call metadata, which upstream
                        // `Chat.Message` hides from every reader outside its own package.
                        messagePairs: guidedGenPairs(
                            from: nonSystemMessages, toolNamesByID: toolNamesByID),
                        instructions: systemInstructions,
                        grammarSchema: schema,
                        maxTokens: effectiveMaxTokens,
                        toolSpecs: registeredToolSpecs,
                        handleRef: handleRef,
                        loaded: loaded,
                        genParams: genParams,
                        requestStopSequences: requestStopSequences,
                        continuation: continuation,
                        cancellation: cancellation,
                        metrics: metrics,
                        log: log,
                        modelId: modelId,
                    )
                    // Guided generation served this turn end to end (text + `.done`
                    // + `finish()`), so the request is over. Returning here is the
                    // fix for a guaranteed failure: control used to continue into the
                    // standard ChatSession path below, whose pooled session had been
                    // released at the top of this branch, so it logged
                    // "Standard ChatSession path entered with nil chatSession" and
                    // emitted a spurious `.error`. Turning every successful
                    // grammar-constrained turn (`response_format: json_schema`, and
                    // tool-declared turns with grammar) into HTTP 500.
                    // Live-proven 2026-10-12 on macOS 26 before this change.
                    return
                } else if options.grammarSchema != nil {
                    // Grammar requested but multimodal content present. Guided path cannot handle it.
                    // Fall through to ChatSession below; grammar will be best-effort ignored.
                    log.warning(
                        "Dropping grammar constraint for multimodal message on model \(modelId)")
                }
                // MARK: - MTP Speculative Decoding Path
                // MTP tool dispatch loop: .toolCall detected → dispatch via toolDispatchClosure
                // → collect results → append tool/response messages → re-generate.
                // Mirrors ChatSession.swift L748 restart loop.
                // VLM requests fall through to ChatSession (MTP cannot carry images/videos/audios).
                else if loaded.mtpDrafterContainer != nil, !mlxMessages.isEmpty,
                    mlxMessages.allSatisfy({
                        $0.images.isEmpty && $0.audios.isEmpty && $0.videos.isEmpty
                    })
                {
                    // MTP creates its own TokenIterator scope. Can't reuse ChatSession's cache.
                    // Same pattern as guided gen: return the pooled slot.
                    if chatSession != nil {
                        log.debug(
                            "Pooled session acquired but MTP can't reuse ChatSession cache — returning slot"
                        )
                        // Swift 6: clear refs before await to avoid data-race on chatSession
                        if let pool = poolRefForRelease, let pooled = pooledSession {
                            pooledSession = nil
                            chatSession = nil
                            await pool.release(
                                pooled: pooled,
                                modelId: modelId,
                                conversationId: convKey,
                                assistantMessage: nil,
                                // Its own cache scope: a planned zero from this session states nothing.
                                laneRunsOnPooledSession: false
                            )
                        }
                    }
                    log.info("Routing through MTP speculative decoding")
                    let messagePairs: [MTPMessagePair] = mtpMessagePairs(
                        from: nonSystemMessages, rendered: mlxMessages,
                        names: toolNamesByID)

                    // SAFETY: an unload on another task can release the container across the
                    // await boundary since the gate above. Hoist to a local, bail gracefully.
                    guard let drafterContainer = loaded.mtpDrafterContainer else {
                        log.warning(
                            "MTP drafter released during inference — falling back to ChatSession")
                        // RAII: release pool slot before early return (pool miss case).
                        // Pool hit case already early-released and niled chatSession at L2073.
                        await releasePoolSlot()
                        return
                    }
                    let drafterWrapper: MTPDrafterModelWrapper
                    drafterWrapper = await drafterContainer.perform { drafterCtx in
                        MTPDrafterModelWrapper(model: drafterCtx.model)
                    }

                    // Snapshot toolDispatchClosure before entering nonSendable closure to avoid
                    // Swift 6 concurrency warning (var captured in concurrently-executing code).
                    let mtpToolDispatch = toolDispatchClosure

                    // Upstream ChatSession.respond() lock reduction:
                    // modelContainer.perform { } only wraps prepare() + generate() per iteration;
                    // the for-await stream consumption runs outside the lock (L1055).
                    // TokenIterator inside generate() accesses context.model,
                    // context.tokenizer, context.configuration. All immutable.
                    // thread wiredMemoryTicket through generate().

                    // Build initial messages outside lock
                    var mtpMessages: [MTPMessagePair] = messagePairs
                    // Strip trailing empty assistant message. Mirrors upstream MLXChatExample
                    if let last = mtpMessages.last,
                        last.role == Chat.Message.Role.assistant.rawValue,
                        last.content.isEmpty
                    {
                        mtpMessages.removeLast()
                    }

                    // MTP local state. Scoped outside lock
                    var localAccumulatedText = ""
                    var localFirstToken = false
                    var localTokenCount: Int?
                    var localStopReason: StopReason?
                    var localGenerationTokPerSec: Double?
                    var localPromptTokPerSec: Double?
                    var localPromptTokenCount: Int?
                    // Upstream GenerateCompletionInfo.cachedPromptTokenCount (mlx-swift-lm
                    // landed in 604fae7): prompt tokens served by a reused KV-cache prefix
                    // instead of being prefilled. nil until a .info arrives (0 = no reuse).
                    var localCachedPromptTokenCount: Int?
                    var localProposedDraftTokens: Int?
                    var localAcceptedDraftTokens: Int?
                    var localPassthroughReason: String?
                    var localStoppedBySeq = false

                    // P1-3: Think-then-call Phase 1. Upstream MLXLanguageModel.respond().
                    // Think-then-call is gated to the enable_thinking family (Qwen3/QwQ):
                    // their template renders the tool block AND honors `enable_thinking`.
                    // R1-style `.alwaysOn` models are tool-blind. They skip Phase 1.
                    let mtpReasoningConfig = await handleRef.modelContainer.configuration
                        .reasoningConfig
                    // Upstream: toolAwareContext ensures thinking key matches how
                    // generation is driven. For .templateFlag models with tools,
                    // this injects enable_thinking key: true into the prompt
                    // (mirrors upstream MLXLanguageModel.respond() L1178-1199).
                    // Without this, .templateFlag models in tool path would generate
                    // without thinking context. Degenerate decode on first tokens.
                    // Upstream L1153-1154: think-then-call gated on thinkingEnabled != false.
                    // Upstream L1184-1188: enabled = declaresReasoning ? thinkingEnabled(for:level) ?? defaultOn. False
                    // MTP path: all models declare .reasoning (L444), so declaresReasoning ≡ true.
                    // Compute thinkingEnabled by honoring reasoningLevel (like FM path L1329-1349)
                    // and falling back to defaultOn when user provides no explicit signal.
                    let mtpThinkingEnabled: Bool
                    let mtpToolAwareContext: [String: any Sendable]?
                    if let rc = mtpReasoningConfig,
                        case .templateFlag(let key, let defaultOn) = rc.promptStrategy
                    {
                        let enabled = thinkingEnabled ?? defaultOn
                        mtpThinkingEnabled = enabled
                        mtpToolAwareContext = ReasoningEffortWire.context(
                            [key: enabled], rawValue: options.reasoningEffort)
                    } else {
                        // Non-templateFlag model (alwaysOn or none). Same as upstream L1191-1193
                        // `enableReasoning` is now Bool?; a nil (no preference) maps to the old
                        // `false` default, which L3282 renders as `forThinkingEnabled: nil` (no
                        // explicit injection). Only an explicit `true` forces injection on.
                        mtpThinkingEnabled = (options.enableReasoning == true)
                        mtpToolAwareContext = nil
                    }
                    /// Upstream L1149-1157: thinkThenCallConfig is computed for ALL tool paths
                    /// (.allowed AND .required), no .required mode gate. Phase 1 thinking happens
                    /// whenever the model declares reasoning, has a templateFlag prompt strategy,
                    /// and thinking is not explicitly disabled. In .allowed mode the model freely
                    /// decides whether to reason during Phase 2 tool iterations.
                    // FIX B: Phase 1 thinking enabled for .allowed mode too (upstream alignment)
                    // Phase 1: think-then-call reasoning phase. Upstream does not require
                    // .required mode for this. It's gated on thinkThenCallConfig availability,
                    // which depends on mtpReasoningConfig + templateFlag + mtpThinkingEnabled.
                    var phase1ThinkingText: String?
                    var phase1ReasoningTokenCount: Int = 0  // Phase 1 reasoning token count
                    var phase2ReasoningTokenCount: Int = 0  // Phase 2 (tool loop) reasoning tokens
                    if let rc = mtpReasoningConfig,
                        mtpToolDispatch != nil,
                        case .templateFlag = rc.promptStrategy,
                        mtpThinkingEnabled
                    {
                        // Phase 1: all work inside perform{} to avoid Sendable boundary issues
                        do {
                            // Snapshot for the @Sendable closure below. Pairs are Sendable
                            // as they stand, so the snapshot keeps their metadata. This
                            // lane prepares its own LMInput, so its prompt owes the
                            // instructions prepend.
                            let phase1Pairs = mtpMessages
                            let phase1Instructions = systemInstructions
                            let phase1Result:
                                (thinkingText: String, closed: Bool, tokenCount: Int) =
                                    try await handleRef.modelContainer.perform { context in
                                        let reasoningCtx = try? rc.promptStrategy.additionalContext(
                                            forThinkingEnabled: mtpThinkingEnabled ? true : nil
                                        )
                                        let rebuiltPhase1Messages =
                                            promptMessagesCarryingInstructions(
                                                phase1Pairs.map(\.chatMessage),
                                                instructions: phase1Instructions
                                            )
                                        let phase1Processing = UserInput.Processing(
                                            resize: config.vlmImageResize
                                        )
                                        let phase1UserInput = UserInput(
                                            prompt: .chat(rebuiltPhase1Messages),
                                            processing: phase1Processing,
                                            additionalContext: reasoningCtx
                                        )
                                        let phase1Input = try await context.processor.prepare(
                                            input: phase1UserInput
                                        )
                                        let tokens = phase1Input.text.tokens.asArray(Int32.self)
                                        let tailText = context.tokenizer.decode(
                                            tokenIds: tokens.suffix(64).map(Int.init)
                                        )
                                        let primedInside =
                                            ReasoningEventEmitter.promptEndsInsideReasoning(
                                                renderedPromptTail: tailText,
                                                config: rc
                                            )
                                        var collector = ReasoningTokenCollector(
                                            config: rc, primedInside: primedInside,
                                            tokenizer: context.tokenizer
                                        )
                                        var phase1ThinkingAccumulated = ""
                                        let (phase1Stream, phase1Task) =
                                            try MLXLMCommon.generateTokensTask(
                                                input: phase1Input,
                                                parameters: genParams,
                                                context: context,
                                                components: .init(),
                                                wiredMemoryTicket: wiredMemoryTicket
                                            )
                                        for await generation in phase1Stream {
                                            if Task.isCancelled || cancellation.isCancelled {
                                                phase1Task.cancel()
                                                _ = await phase1Task.value
                                                break
                                            }
                                            guard case .token(let token) = generation else {
                                                continue
                                            }
                                            for segment in collector.ingest(token) {
                                                switch segment {
                                                case .reasoning(let text):
                                                    phase1ThinkingAccumulated += text
                                                case .response:
                                                    // Response tokens in Phase 1. Ignore, they're noise
                                                    break
                                                }
                                            }
                                            if collector.shouldStopAfterReasoning {
                                                break
                                            }
                                        }
                                        // Drain task. Phase 1 done, Phase 2 will use fresh generation
                                        phase1Task.cancel()
                                        _ = await phase1Task.value
                                        Stream.gpu.synchronize()
                                        for segment in collector.finalize() {
                                            switch segment {
                                            case .reasoning(let text):
                                                phase1ThinkingAccumulated += text
                                            case .response:
                                                break
                                            }
                                        }
                                        return (
                                            phase1ThinkingAccumulated,
                                            collector.shouldStopAfterReasoning,
                                            collector.reasoningTokenIDs.count
                                        )
                                    }
                            // Emit Phase 1 thinking events
                            if phase1Result.closed, !phase1Result.thinkingText.isEmpty {
                                // Re-emit phase 1 thinking as reasoning events
                                continuation.yield(
                                    .init(kind: .reasoning(phase1Result.thinkingText)))
                                phase1ThinkingText = phase1Result.thinkingText
                                phase1ReasoningTokenCount = phase1Result.tokenCount
                                log.info(
                                    "Phase 1 think-then-call completed (\(phase1Result.tokenCount) tokens)"
                                )
                            }
                        } catch {
                            log.warning(
                                "Phase 1 think-then-call failed: \(error.localizedDescription)")
                        }
                    }  // end if let rc = mtpReasoningConfig
                    // Append Phase 1 thinking as assistant message before tool dispatch
                    if let thinkingText = phase1ThinkingText {
                        mtpMessages.append(
                            MTPMessagePair(
                                role: Chat.Message.Role.assistant.rawValue,
                                content: thinkingText
                            )
                        )
                    }
                    // Tool dispatch loop: iterates until model produces no more
                    // tool calls. Mirrors ChatSession.swift L748 restart-loop.
                    // hard iteration cap (10) prevents runaway tool loops
                    var mtpToolLoopCount = 0
                    let maxMtpToolLoop = 10
                    var mtpStallDetail: String?
                    var mtpEndedOnRoundCap = false
                    mtpToolLoop: while mtpToolLoopCount < maxMtpToolLoop {
                        mtpToolLoopCount += 1
                        if Task.isCancelled || cancellation.isCancelled {
                            // Emit cancelled .done event. Same as ChatSession path (L2528-2538).
                            // Without this, the caller never receives a terminal event.
                            let cancelTokPerSec =
                                (actualTokenCount ?? 0) > 0
                                ? Double(actualTokenCount ?? 0)
                                    / (Double(metrics.overallMs) / 1000.0)
                                : nil
                            continuation.yield(
                                .init(
                                    kind: .done(
                                        StopReason.cancelled,
                                        tokenCount: actualTokenCount ?? metrics.generatedTokenCount,
                                        promptTokenCount: localPromptTokenCount,
                                        tokPerSec: cancelTokPerSec,
                                        promptTokPerSec: localPromptTokPerSec,
                                        reasoningTokenCount: min(
                                            phase1ReasoningTokenCount + phase2ReasoningTokenCount,
                                            actualTokenCount ?? metrics.generatedTokenCount) > 0
                                            ? min(
                                                phase1ReasoningTokenCount
                                                    + phase2ReasoningTokenCount,
                                                actualTokenCount ?? metrics.generatedTokenCount)
                                            : nil,
                                        cachedPromptTokens: localCachedPromptTokenCount,
                                        proposedDraftTokens: mtpProposedDraftTokens,
                                        acceptedDraftTokens: mtpAcceptedDraftTokens,
                                        passthroughReason: mtpPassthroughReason)))
                            break
                        }

                        // Mid-turn steering (Hermes-style): drain user interjections
                        // queued while this turn was streaming and append them as
                        // user-role turns BEFORE the next generation. The model
                        // sees the course-correction at the next tool boundary
                        // without the stream being killed. convKey is the same
                        // session identity the engine uses everywhere above.
                        let steers = SteerQueue.shared.drain(sessionKey: convKey)
                        if !steers.isEmpty {
                            mtpMessages.append(
                                MTPMessagePair(
                                    role: Chat.Message.Role.user.rawValue,
                                    content: SteerQueue.renderAsUserText(steers)
                                )
                            )
                            logger.info(
                                "Steering injected into MTP loop iteration \(mtpToolLoopCount): \(steers.count) message(s)"
                            )
                        }

                        // Reset per-iteration state
                        var iterationToolCalls: [MLXLMCommon.ToolCall] = []
                        var toolCallDetected = false
                        var iterationAnswerText = ""

                        // Per-iteration streaming inside a fresh perform { }. This is the
                        // short-lived lock equivalent to upstream ChatSession.respond() pattern.
                        let iterStream: AsyncStream<MLXLMCommon.Generation>
                        // Snapshot for the @Sendable closure below. The var can't be
                        // captured, but MTPMessagePair is Sendable, so the snapshot is a
                        // plain copy that keeps every pair's metadata.
                        let iterationPairs = mtpMessages
                        // Snapshot for the @Sendable closure below (same prepend as phase 1).
                        let iterationInstructions = systemInstructions
                        let snapMtpToolAwareContext = mtpToolAwareContext
                        // N1-fix: completionReserve floor on MTP phase2 per-iteration budget.
                        // Upstream MLXLanguageModel.respond() L1372-1376:
                        //  phase2MaxTokens = max(maxT. ReasoningTokenIDs.count, completionReserve)
                        // where completionReserve = maxTokens / 4 (minimum floor).
                        // Without this, long reasoning spans can consume all tokens in early
                        // iterations, leaving zero budget for tool dispatch on later iterations.
                        let mtpReasoningTotal =
                            phase1ReasoningTokenCount + phase2ReasoningTokenCount
                        let mtpRemainingBudget = (options.maxTokens ?? .max) - mtpReasoningTotal
                        let mtpCompletionReserve = (options.maxTokens ?? .max) / 4
                        // Snapshot as let to satisfy Sendable closure capture rules,
                        // GenerateParameters is a struct, so a copy is cheap.
                        let iterGenParams: GenerateParameters = {
                            var params = genParams
                            params.maxTokens = Swift.max(mtpRemainingBudget, mtpCompletionReserve)
                            return params
                        }()

                        do {
                            iterStream = try await handleRef.modelContainer.perform(
                                nonSendable: drafterWrapper
                            ) { context, wrapped in
                                let drafterModel = wrapped.model
                                // ensure MTP KV cache exists (lazy init inside the
                                // perform lock so model reference is available).
                                // Conversation-aware: each dialog gets its own cache bucket.
                                try loaded.initializeMTPKVCacheIfNeeded(
                                    conversationId: convKey,
                                    model: context.model,
                                    parameters: genParams
                                )
                                // Reconstruct Chat.Message from Sendable pairs
                                let messages = promptMessagesCarryingInstructions(
                                    iterationPairs.map(\.chatMessage),
                                    instructions: iterationInstructions
                                )
                                let mtpProcessing = UserInput.Processing(
                                    resize: config.vlmImageResize)
                                let mtpUserInput = UserInput(
                                    prompt: .chat(messages),
                                    processing: mtpProcessing,
                                    additionalContext: snapMtpToolAwareContext ?? reasoningContext
                                )
                                let mtpInput = try await context.processor.prepare(
                                    input: mtpUserInput)
                                // thread wiredMemoryTicket through MTP generate().
                                // Upstream: generate(input:cache:parameters:context:mtpDrafter:blockSize:components:wiredMemoryTicket:)
                                // Evaluate.swift L2025
                                // thread cached MTP KV cache to avoid cold-start on each
                                // generation. KVCache objects are reference types. They hold
                                // pointers to GPU memory, so the array is cheap to pass and the
                                // objects are updated in-place by upstream during generation.
                                let mtpKVCache = loaded.mtpKVCache(conversationId: convKey)
                                // The same split as the std reasoning lane, sized to this iteration's
                                // remaining budget (the reserve floor above already shrank it), and
                                // only on a turn that declared no tools: this loop dispatches tool
                                // calls too, and the ceiling there starves the payload,
                                // `ThinkingBudgetPolicy.components` carries the measurement.
                                let mtpGenComponents = ThinkingBudgetPolicy.components(
                                    reasoning: mtpReasoningConfig,
                                    tokenizer: context.tokenizer,
                                    parameters: iterGenParams,
                                    thinkingEnabled: thinkingEnabled,
                                    answerOnly: mayRunReasoning
                                )
                                let mtpGenStream = try MLXLMCommon.generate(
                                    input: mtpInput,
                                    cache: mtpKVCache,
                                    parameters: iterGenParams,
                                    context: context,
                                    mtpDrafter: drafterModel,
                                    // blockSize must be >= 2 (upstream precondition) and <= 16
                                    // (user-config via specDecoding.numDraftTokens). Upstream also
                                    // auto-clamps to narrowest sliding window at init time.
                                    blockSize: Swift.max(
                                        2, loaded.specDecodingConfig.numDraftTokens),
                                    components: mtpGenComponents,
                                    wiredMemoryTicket: wiredMemoryTicket
                                )
                                return mtpGenStream
                            }
                        } catch {
                            continuation.yield(
                                .init(
                                    kind: .error(
                                        InferenceError.standardPathFailed(
                                            "MTP generation failed: \(error.localizedDescription)"
                                        ).errorDescription ?? "error"
                                    )))
                            return
                        }

                        // Stream consumed OUTSIDE modelContainer.perform lock. No segmentation here:
                        // since lm #563 the MTP generate() decodes through upstream's own emitter,
                        // primed from the *prepared* prompt via promptPrimesReasoning, so `.reasoning`
                        // arrives split with delimiters stripped. A second emitter would scan answer
                        // text that can no longer contain a delimiter, holding back any prefix that
                        // looks like one.
                        // anchor:mlx-swift-lm Libraries/MLXLMCommon/Evaluate.swift reasoning: context.configuration.reasoningConfig.map
                        mtpGenerationLoop: for try await generation in iterStream {
                            if Task.isCancelled || cancellation.isCancelled {
                                // Inline emit .done(.cancelled). Same as std cancel path (L2379).
                                // Outer .done (L2234) is blocked by localStoppedBySeq=true,
                                // so we must emit here or the caller never gets a terminal event.
                                let mtpCancelTokPerSec =
                                    (actualTokenCount ?? 0) > 0
                                    ? Double(actualTokenCount ?? 0)
                                        / (Double(metrics.overallMs) / 1000.0)
                                    : nil
                                continuation.yield(
                                    .init(
                                        kind: .done(
                                            StopReason.cancelled,
                                            tokenCount: actualTokenCount
                                                ?? metrics.generatedTokenCount,
                                            promptTokenCount: localPromptTokenCount,
                                            tokPerSec: mtpCancelTokPerSec,
                                            promptTokPerSec: localPromptTokPerSec,
                                            reasoningTokenCount: min(
                                                phase1ReasoningTokenCount
                                                    + phase2ReasoningTokenCount,
                                                actualTokenCount
                                                    ?? metrics.generatedTokenCount) > 0
                                                ? min(
                                                    phase1ReasoningTokenCount
                                                        + phase2ReasoningTokenCount,
                                                    actualTokenCount
                                                        ?? metrics.generatedTokenCount)
                                                : nil,
                                            cachedPromptTokens: localCachedPromptTokenCount,
                                            proposedDraftTokens: mtpProposedDraftTokens,
                                            acceptedDraftTokens: mtpAcceptedDraftTokens,
                                            passthroughReason: mtpPassthroughReason)))
                                localStoppedBySeq = true
                                break
                            }
                            switch generation {
                            case .reasoning(let text):
                                if !localFirstToken {
                                    metrics.firstTokenMs = metrics.overallMs
                                    localFirstToken = true
                                }
                                metrics.incrementGenerated()
                                localAccumulatedText += text
                                let (shouldBreakR, newTextR) = checkStopSequence(
                                    segment: text,
                                    accumulated: localAccumulatedText,
                                    eventKind: { .reasoning($0) },
                                    tokenCount: localTokenCount,
                                    tokenFallback: metrics.generatedTokenCount,
                                    promptTokPerSec: localPromptTokPerSec,
                                    reasoningTokenCount: phase1ReasoningTokenCount
                                        + phase2ReasoningTokenCount,
                                    requestStopSequences: requestStopSequences,
                                    continuation: continuation,
                                    metrics: metrics,
                                )
                                if shouldBreakR {
                                    localAccumulatedText = newTextR
                                    localStoppedBySeq = true
                                    break mtpGenerationLoop
                                }
                            case .chunk(let text):
                                if !localFirstToken {
                                    metrics.firstTokenMs = metrics.overallMs
                                    localFirstToken = true
                                }
                                metrics.incrementGenerated()
                                // `.chunk` is the answer channel: reasoning never reaches it.
                                localAccumulatedText += text
                                iterationAnswerText += text
                                let (shouldBreak3, newText3) = checkStopSequence(
                                    segment: text,
                                    accumulated: localAccumulatedText,
                                    eventKind: { .text($0) },
                                    tokenCount: localTokenCount,
                                    tokenFallback: metrics.generatedTokenCount,
                                    promptTokPerSec: localPromptTokPerSec,
                                    reasoningTokenCount: phase1ReasoningTokenCount
                                        + phase2ReasoningTokenCount,
                                    requestStopSequences: requestStopSequences,
                                    continuation: continuation,
                                    metrics: metrics,
                                )
                                if shouldBreak3 {
                                    localAccumulatedText = newText3
                                    localStoppedBySeq = true
                                    break mtpGenerationLoop
                                }
                            case .info(let completionInfo):
                                // Sum, like the std lane: one .info per generate() call and
                                // the tool loop runs one per step — last-wins reported the
                                // final step only (same mechanism, measured on the std lane).
                                localTokenCount =
                                    (localTokenCount ?? 0) + completionInfo.generationTokenCount
                                // True input-token count (upstream Evaluate.swift GenerateCompletionInfo.promptTokenCount,
                                // `inputText.tokens.size`). The wire-accurate `usage.input` value on the MLX axis.
                                // Handlers currently use a bytes/3|4 heuristic (tokenize throws on MLX, no real
                                // tokenizer registered); override with this when present (`.done.promptTokenCount`).
                                localPromptTokenCount = completionInfo.promptTokenCount
                                localCachedPromptTokenCount =
                                    completionInfo.cachedPromptTokenCount > 0
                                    ? completionInfo.cachedPromptTokenCount
                                    : 0
                                accountPrefixReuse(
                                    convKey: convKey,
                                    modelId: modelId,
                                    withheldMessages: divergenceIndex,
                                    prefilled: completionInfo.promptTokenCount,
                                    cached: completionInfo.cachedPromptTokenCount,
                                    promptSeconds: completionInfo.promptTime)
                                // Capture both throughput metrics from upstream GenerateCompletionInfo
                                localPromptTokPerSec = completionInfo.promptTokensPerSecond
                                localGenerationTokPerSec = completionInfo.tokensPerSecond
                                localStopReason =
                                    switch completionInfo.stopReason {
                                    case .stop: .eos
                                    case .length: .maxTokens
                                    case .cancelled: .cancelled
                                    case .interrupted:
                                        // Upstream #798: `ChatSession.interrupt()` is the only emitter and
                                        // this lane bypasses ChatSession, so a user stop here keeps the
                                        // consumer-cancel rollback. Permanent shape, not unwired.
                                        .cancelled
                                    case .steered:
                                        // Upstream #608: the step yielded to steering and continues, so the
                                        // turn has not ended. The prior reason stands (same arm, std lane).
                                        localStopReason
                                    }
                                // Capture MTP speculative decoding metrics from upstream
                                localProposedDraftTokens = completionInfo.proposedDraftTokens
                                localAcceptedDraftTokens = completionInfo.acceptedDraftTokens
                                localPassthroughReason = completionInfo.passthroughReason
                                // Capture speculativeDecodingTelemetry (upstream Evaluate.swift:L2138)
                                _ = completionInfo.speculativeDecodingTelemetry?.roundCount ?? 0
                                // Phase 2 reasoning tokens: upstream counts them per token
                                // (MTPSpeculativeTokenIterator.reasoningTokenCount -> GenerateCompletionInfo),
                                // which replaces attributing the whole iteration to thinking when the
                                // span happened to be open at the end. The answer tokens of that
                                // iteration were being billed to reasoning.
                                phase2ReasoningTokenCount += completionInfo.reasoningTokenCount ?? 0
                            case .toolCall(let mlxTC):
                                // Collect tool calls for dispatch after iteration
                                iterationToolCalls.append(mlxTC)
                                let tc = InferenceEvent.mlxToolCall(from: mlxTC)
                                continuation.yield(.init(kind: .toolCall(tc)))
                                toolCallDetected = true
                            case .rejectedToolCall(let rejection):
                                // Upstream #512/#538 (mlx-swift-lm 7871b09): model produced
                                // tool-call-shaped output that could not be parsed/authorized.
                                // Intentionally NOT treated as a detected tool call,
                                // toolCallDetected stays false so the MTP loop does not
                                // exit to dispatch a non-executable call; the loop
                                // continues on the next iteration (model gets another
                                // chance to emit a well-formed tool call). Deliberately
                                // does not log rawTextPreview (upstream: may contain
                                // sensitive argument values). reason/toolName/detail
                                // are the safe diagnostic fields.
                                self.logger.warning(
                                    "MTP path: rejected tool call — reason=\(rejection.reason.rawValue) tool=\((rejection.toolName.map { String($0) } ?? "nil")) detail=\((rejection.detail.map { String($0) } ?? "nil"))"
                                )
                            case .steering:
                                // Upstream #608: this lane drives the token loop itself and never submits a
                                // `session.steer`, so no steering event can arrive here. The arm marks where
                                // it would land if the MTP lane moved onto upstream's ChatSession loop.
                                break
                            }
                        }

                        // If no tool calls were detected, or we hit a stop condition, exit the loop
                        //  .required mode: tools are mandatory, if model produces no tool call,
                        // this is a contract violation (upstream L1270-1272: ".required enables
                        // think-then-call reasoning phase before tool dispatch").
                        guard toolCallDetected && !localStoppedBySeq else {
                            let isRequiredMode = options.toolCallingMode?.lowercased() == "required"
                            // G4 fix: only warn on .required when the model stopped for non-normal
                            // reasons (cancelled/error) AND produced no tool call.
                            // EOS/maxTokens/stopSequence are legitimate termination, not a violation.
                            let abnormalStop =
                                localStopReason == .cancelled
                                || localStopReason == .error

                            if isRequiredMode, !toolCallDetected, abnormalStop {
                                log.warning(
                                    "MTP .required mode: model produced no tool call — tools were mandatory"
                                )
                                let errTokPerSec =
                                    (actualTokenCount ?? 0) > 0
                                    ? Double(actualTokenCount ?? 0)
                                        / (Double(metrics.overallMs) / 1000.0)
                                    : nil
                                continuation.yield(
                                    .init(
                                        kind: .done(
                                            localStopReason ?? .maxTokens,
                                            tokenCount: actualTokenCount
                                                ?? metrics.generatedTokenCount,
                                            promptTokenCount: localPromptTokenCount,
                                            tokPerSec: errTokPerSec,
                                            promptTokPerSec: localPromptTokPerSec,
                                            reasoningTokenCount: min(
                                                phase1ReasoningTokenCount
                                                    + phase2ReasoningTokenCount,
                                                actualTokenCount
                                                    ?? metrics.generatedTokenCount) > 0
                                                ? min(
                                                    phase1ReasoningTokenCount
                                                        + phase2ReasoningTokenCount,
                                                    actualTokenCount
                                                        ?? metrics.generatedTokenCount)
                                                : nil,
                                            cachedPromptTokens: localCachedPromptTokenCount,
                                            proposedDraftTokens: mtpProposedDraftTokens,
                                            acceptedDraftTokens: mtpAcceptedDraftTokens,
                                            passthroughReason: mtpPassthroughReason)))
                            }
                            break
                        }

                        // Upstream ChatSession restart-loop shape: the calling turn enters
                        // the history before any result, or the next template render sees
                        // tool blocks whose calls were erased from the history.
                        mtpMessages = mtpToolBoundaryHistory(
                            pairs: mtpMessages,
                            answerText: iterationAnswerText,
                            toolCalls: iterationToolCalls)
                        // Dispatch collected tool calls and accumulate results
                        for toolCall in iterationToolCalls {
                            // Use toolDispatchClosure if available (dispatches via ToolRegistry)
                            // Otherwise dispatch inline
                            let mtpDispStart = ContinuousClock.now
                            let mtpExecStart = ExecStartBox()
                            var result: String
                            var dispatchFailure: String?
                            do {
                                if let dispatch = mtpToolDispatch {
                                    result = try await dispatch(toolCall)
                                } else {
                                    // Build JSON arguments string for inline dispatch
                                    let argsDict = toolCall.function.arguments.mapValues {
                                        $0.anyValue
                                    }
                                    let jsonEncoded = try JSONSerialization.data(
                                        withJSONObject: argsDict
                                    )
                                    let argsString = String(
                                        decoding: jsonEncoded, as: UTF8.self)
                                    result =
                                        try await toolRegistry?.call(
                                            toolCall.function.name, arguments: argsString,
                                            conversationKey: convKey, turnToken: turnToken,
                                            workspaceDirectory: options.workspaceDirectory,
                                            onExecutionStart: { mtpExecStart.instant = $0 })
                                        ?? "[\(toolCall.function.name): tool registry not available]"
                                }
                            } catch {
                                result =
                                    "[\(toolCall.function.name): \(error.localizedDescription)]"
                                dispatchFailure = error.localizedDescription
                                log.warning(
                                    "MTP tool dispatch error for \(toolCall.function.name): \(error)"
                                )
                                // Record, do not break here: the tool message below still has to
                                // pair with the call the model emitted, or the history this turn
                                // writes is malformed. The loop ends one step later.
                                if Self.isTerminalStall(error) {
                                    mtpStallDetail = error.localizedDescription
                                }
                                Self.enforceTurnBudget(error, cancellation: cancellation)
                            }
                            // P-S2: Append fresh perception context to tool result so the model
                            // sees updated environment state on each MTP iteration.
                            // Uses MainActor.run to bridge @MainActor PerceptionEngine boundary.
                            let perception = await fetchPerceptionContext()
                            if !perception.isEmpty {
                                // Append to result string only for inline path;
                                // mtpToolDispatch already injects perception via standard path fix.
                                if mtpToolDispatch == nil {
                                    result = result + "\n" + perception
                                }
                            }
                            // Publish the outcome on the same home the std lane uses. A call handed
                            // back to the client inside the dispatch closure was never run here, so
                            // it stays unpublished rather than claiming a completed execution.
                            if !ToolResultMeta.isCallerHandoff(result) {
                                ToolResultPublisher.emit(
                                    continuation,
                                    id: toolCall.id ?? "", name: toolCall.function.name,
                                    summary: ToolResultMeta.summary(result),
                                    failure: dispatchFailure,
                                    startedAt: mtpExecStart.instant ?? mtpDispStart,
                                    arguments:
                                        dispatchFailure == nil
                                        ? nil
                                        : ToolResultMeta.argumentsDigest(
                                            toolCall.function.arguments
                                                .mapValues { $0.anyValue } as? [String: Any] ?? [:])
                                )
                            }
                            // Append tool result message for next iteration. The name is
                            // in scope here, so this lane never guesses. It rides in the
                            // pair, so the next snapshot keeps it and the model sees which
                            // tool answered.
                            mtpMessages.append(
                                MTPMessagePair(
                                    role: Chat.Message.Role.tool.rawValue,
                                    content: result,
                                    toolCallID: toolCall.id, name: toolCall.function.name)
                            )
                        }
                        if let orphan = mtpHistoryOrphan(mtpMessages) {
                            log.warning(
                                "MTP loop history unpaired at iteration \(mtpToolLoopCount): tool result \(orphan) has no assistant call"
                            )
                        }
                        // This lane owns its iteration, so a terminal stall ends it rather
                        // than trading one more refusal for one more generation round.
                        if let stall = mtpStallDetail {
                            log.warning("MTP tool loop ended on a stalled call: \(stall)")
                            break mtpToolLoop
                        }
                        // A body reaching here dispatched a call and got its answer. If that
                        // was the last permitted round, the model never read the answer: the
                        // harness cut the turn, and the terminal has to say so.
                        mtpEndedOnRoundCap = mtpToolLoopCount >= maxMtpToolLoop
                    }
                    // Sync MTP result back to outer scope
                    if let tc = localTokenCount {
                        actualTokenCount = tc
                    }
                    if let sr = localStopReason {
                        lastStopReason = sr
                    }
                    if let generationPS = localGenerationTokPerSec {
                        generationTokPerSec = generationPS
                    }
                    if let ptokPs = localPromptTokPerSec {
                        promptTokPerSec = ptokPs
                    }
                    if let proposedDraft = localProposedDraftTokens {
                        mtpProposedDraftTokens = proposedDraft
                    }
                    if let acceptedDraft = localAcceptedDraftTokens {
                        mtpAcceptedDraftTokens = acceptedDraft
                    }
                    if let passthrough = localPassthroughReason {
                        mtpPassthroughReason = passthrough
                    }
                    if !localStoppedBySeq, actualTokenCount != nil {
                        if mtpEndedOnRoundCap {
                            log.warning(
                                "MTP tool loop hit its round cap (\(maxMtpToolLoop) rounds); the last tool result was never read by the model, the terminal states the cap"
                            )
                        }
                        continuation.yield(
                            .init(
                                kind: .done(
                                    mtpLoopTerminalStopReason(
                                        lastStopReason: lastStopReason,
                                        endedOnRoundCap: mtpEndedOnRoundCap),
                                    tokenCount: actualTokenCount ?? metrics.generatedTokenCount,
                                    promptTokenCount: localPromptTokenCount,
                                    tokPerSec: generationTokPerSec,
                                    promptTokPerSec: promptTokPerSec,
                                    reasoningTokenCount: min(
                                        phase1ReasoningTokenCount
                                            + phase2ReasoningTokenCount,
                                        actualTokenCount ?? metrics.generatedTokenCount) > 0
                                        ? min(
                                            phase1ReasoningTokenCount
                                                + phase2ReasoningTokenCount,
                                            actualTokenCount ?? metrics.generatedTokenCount)
                                        : nil,
                                    cachedPromptTokens: localCachedPromptTokenCount,
                                    proposedDraftTokens: mtpProposedDraftTokens,
                                    acceptedDraftTokens: mtpAcceptedDraftTokens,
                                    passthroughReason: mtpPassthroughReason)))
                    }
                }
                // MARK: - Standard Path. Reasoning branch via generateTokens()
                /// Upstream: MLXLanguageModel.runReasoning uses generateTokens() → raw .token IDs
                /// → NaiveStreamingDetokenizer → ReasoningTokenCollector → segments.
                /// This gives true token-level reasoning count (1 .token == 1 real token).
                /// Non-reasoning path continues through ChatSession.streamDetails() below.
                struct StandardReasoningResult: Sendable {
                    let stoppedBySequence: Bool
                    let stopReason: StopReason?
                    let tokenCount: Int?
                    let reasoningTokenCount: Int
                    let genTokPerSec: Double?
                    let promptTokPerSec: Double?
                    let tokenIds: [Int]
                    // Whether generation terminated mid-thought (budget exhausted, cut-off, etc.)
                    // Upstream: runAllowedToolGeneration.result.endedInsideReasoning
                    let endedInsideReasoning: Bool
                    // MTP speculative decoding metrics (always nil on non-MTP models)
                    let proposedDraftTokens: Int?
                    let acceptedDraftTokens: Int?
                    let passthroughReason: String?
                    // Collected assistant response text for pool message history tracking
                    let accumulatedText: String?
                    // True input-token count (upstream GenerateCompletionInfo.promptTokenCount)
                    let promptTokenCount: Int?
                    // Prompt tokens served by a reused KV-cache prefix (upstream
                    // GenerateCompletionInfo.cachedPromptTokenCount, landed in 604fae7).
                    // nil = no .info before termination (e.g. early cancel).
                    let cachedPromptTokenCount: Int?
                    // The lane's cache priced before it was freed. The only measured
                    // price this traffic will ever have. nil without `.info`: no claim.
                    let laneCacheBytes: Int?
                    let laneCacheTokens: Int?
                }

                // SAFETY: [Chat.Message] is non-Sendable. Snapshot as Sendable
                // message pairs before entering @Sendable closure, exactly like
                // the MTP path (:3835) and guided gen (:2024).
                var stdMsgPairs: [(role: String, content: String)] = newMessages.map {
                    (role: $0.role.rawValue, content: $0.content)
                }
                if !stdMsgPairs.isEmpty, stdMsgPairs.last?.content.isEmpty == true,
                    stdMsgPairs.last?.role == "assistant"
                {
                    stdMsgPairs.removeLast()
                }

                // Fetch reasoning config outside closure (Sendable value)
                let reasoningConfigSnapshot = await handleRef.modelContainer.configuration
                    .reasoningConfig

                // `thinkingEnabled != false`: an explicit thinking-off rides the pooled
                // ChatSession route (see `runsOnPooledSession` above, same condition, one
                // mirror); only a turn that may think needs this lane's token-level split.
                if mayRunReasoning, let rc = reasoningConfigSnapshot, !turnCarriesMedia,
                    thinkingEnabled != false
                {
                    // Std reasoning only on the unconstrained path (no tools, no schema) and
                    // never with media: the snapshot below is `(role, content)` pairs, so a
                    // media turn rebuilt here answers without the frames it accepted
                    // (measured 11-11, probes 08/17). Media reaches the processor only through
                    // ChatSession. The fact `bypassesPooledChatSession` already states.
                    // Upstream Executor.respond() gates reasoning behind mayRunReasoningPath:
                    //  mayRunReasoningPath = enabledToolDefinitions.isEmpty && request.schema == nil
                    // When tools or grammar schema are present, the constrained/tool path handles
                    // thinking internally. Entering std reasoning here would double-inject
                    // thinking kwargs and bypass the tool-aware prompt rendering.
                    // removed early pool release. Reasoning needs token-level segmentation
                    // that ChatSession doesn't provide, but the pooled session should be returned
                    // normally downstream so subsequent std requests can reuse the KV cache.
                    log.info("Routing through reasoning path — upstream generateTokens() alignment")

                    let stdResult: StandardReasoningResult

                    do {
                        // Snapshot: stdMsgPairs is a var (mutated by continueGeneration downstream),
                        // so copy to a let before crossing the @Sendable closure boundary.
                        let msgPairsSnapshot = stdMsgPairs
                        // This lane prepares its own LMInput: the instructions ride into the
                        // prompt it renders below, and into the priming render, which must
                        // see the same prompt the turn feeds.
                        let stdInstructions = systemInstructions
                        let primed: Bool
                        do {
                            // Upstream: reasoningPrimedInside(input:, config:, tokenizer:)
                            // computes primed from rendered prompt tail tokens, not from promptStrategy switch.
                            // This prevents misrouting when model pre-fill differs from strategy defaults.
                            primed = try await Self.computeReasoningPrimedInside(
                                messages: msgPairsSnapshot,
                                instructions: stdInstructions,
                                config: rc,
                                resize: config.vlmImageResize,
                                additionalContext: reasoningContext,
                                container: handleRef.modelContainer
                            )
                        }
                        stdResult = try await handleRef.modelContainer.perform { context in
                            // Rebuild Chat.Message inside @Sendable closure to avoid
                            // cross-actor capture of non-Sendable [Chat.Message].
                            let rebuiltMessages = promptMessagesCarryingInstructions(
                                msgPairsSnapshot.map { pair in
                                    Chat.Message(
                                        role: Chat.Message.Role(rawValue: pair.role) ?? .system,
                                        content: pair.content
                                    )
                                },
                                instructions: stdInstructions
                            )

                            // Prepare LMInput inside closure for thread-safe ModelContext.
                            let stdProcessing = UserInput.Processing(resize: config.vlmImageResize)
                            let stdUserInput = UserInput(
                                prompt: .chat(rebuiltMessages),
                                processing: stdProcessing,
                                additionalContext: reasoningContext
                            )
                            let stdInput = try await context.processor.prepare(input: stdUserInput)

                            // ReasoningTokenCollector: token-level reasoning segment routing.
                            // Mirrors upstream MLXLanguageModel.runReasoning pattern.
                            var collector = ReasoningTokenCollector(
                                config: rc, primedInside: primed,
                                tokenizer: context.tokenizer)

                            var localStdAccumulated = ""
                            var localStdFirstToken = false
                            var localStdTokenCount: Int?
                            var localStdPromptTokPerSec: Double?
                            var localStdGenTokPerSec: Double?
                            var localStdStopReason: StopReason?
                            var localStdStoppedBySeq = false
                            var localStdReasoningTokenCount = 0
                            var localStdTokenIds: [Int] = []
                            // MTP speculative decoding metrics (nil on non-MTP models)
                            var localStdProposedDraftTokens: Int?
                            var localStdAcceptedDraftTokens: Int?
                            var localStdPassthroughReason: String?
                            var localPromptTokenCount: Int?
                            // Upstream GenerateCompletionInfo.cachedPromptTokenCount (mlx-swift-lm
                            // landed in 604fae7): prompt tokens served by a reused KV-cache prefix
                            // instead of being prefilled. nil until a .info arrives (0 = no reuse).
                            var localCachedPromptTokenCount: Int?

                            // Std reasoning: generateTokensTask() returns (AsyncStream, Task)
                            // This lane runs only on a turn that declared no tools and no
                            // grammar (`mayRunReasoning`), so its whole limit belongs to the
                            // thinking + answer pair, which is what makes a hard ceiling on
                            // thinking sound here (`answerOnly`).
                            let thinkingComponents = ThinkingBudgetPolicy.components(
                                reasoning: rc,
                                tokenizer: context.tokenizer,
                                parameters: genParams,
                                thinkingEnabled: thinkingEnabled,
                                answerOnly: true
                            )
                            // The identical array the iterator builds when `cache:` is nil
                            // (Evaluate.swift:995). Holding the handle makes this turn's
                            // bytes readable before the cache is freed.
                            let laneCache = try context.model.newCache(parameters: genParams)
                            let (stdTokenStream, stdTokenTask) = try MLXLMCommon.generateTokensTask(
                                input: stdInput,
                                cache: laneCache,
                                parameters: genParams,
                                context: context,
                                components: thinkingComponents,
                                wiredMemoryTicket: wiredMemoryTicket
                            )

                            stdTokenGenerationLoop: for await generation in stdTokenStream {
                                if Task.isCancelled || cancellation.isCancelled {
                                    localStdStoppedBySeq = true
                                    localStdStopReason = .cancelled
                                    continuation.yield(
                                        .init(
                                            kind: .done(
                                                .cancelled,
                                                tokenCount: localStdTokenCount
                                                    ?? metrics.generatedTokenCount,
                                                promptTokenCount: localPromptTokenCount,
                                                tokPerSec: localStdGenTokPerSec,
                                                promptTokPerSec: localStdPromptTokPerSec,
                                                reasoningTokenCount: min(
                                                    localStdReasoningTokenCount,
                                                    localStdTokenCount
                                                        ?? metrics.generatedTokenCount),
                                                cachedPromptTokens: localCachedPromptTokenCount)))
                                    // G5 fix: cancel the generation task before breaking
                                    // to release GPU kernel references and prevent handle leak
                                    stdTokenTask.cancel()
                                    break
                                }
                                switch generation {
                                case .token(let token):
                                    // True token-level processing. One .token == one real token.
                                    if !localStdFirstToken {
                                        metrics.firstTokenMs = metrics.overallMs
                                        localStdFirstToken = true
                                    }
                                    // Track reasoning token count while inside reasoning span
                                    if collector.isInsideReasoning {
                                        localStdReasoningTokenCount += 1
                                    }

                                    // Ingest token → get routed segments
                                    let segments = collector.ingest(token)
                                    localStdTokenIds.append(token)
                                    for segment in segments {
                                        switch segment {
                                        case .reasoning(let segmentText):
                                            localStdAccumulated += segmentText
                                            let (shouldBreak, newText) = checkStopSequence(
                                                segment: segmentText,
                                                accumulated: localStdAccumulated,
                                                eventKind: { .reasoning($0) },
                                                tokenCount: localStdTokenCount,
                                                tokenFallback: localStdTokenIds.count,
                                                promptTokPerSec: localStdPromptTokPerSec,
                                                reasoningTokenCount: localStdReasoningTokenCount,
                                                requestStopSequences: requestStopSequences,
                                                continuation: continuation,
                                                metrics: metrics,
                                            )
                                            if shouldBreak {
                                                localStdAccumulated = newText
                                                localStdStoppedBySeq = true
                                                localStdStopReason = .stopSequence
                                                break stdTokenGenerationLoop
                                            }
                                        case .response(let segmentText):
                                            localStdAccumulated += segmentText
                                            let (shouldBreak2, newText2) = checkStopSequence(
                                                segment: segmentText,
                                                accumulated: localStdAccumulated,
                                                eventKind: { .text($0) },
                                                tokenCount: localStdTokenCount,
                                                tokenFallback: localStdTokenIds.count,
                                                promptTokPerSec: localStdPromptTokPerSec,
                                                reasoningTokenCount: localStdReasoningTokenCount,
                                                requestStopSequences: requestStopSequences,
                                                continuation: continuation,
                                                metrics: metrics,
                                            )
                                            if shouldBreak2 {
                                                localStdAccumulated = newText2
                                                localStdStoppedBySeq = true
                                                localStdStopReason = .stopSequence
                                                break stdTokenGenerationLoop
                                            }
                                        }
                                    }
                                case .info(let info):
                                    localStdTokenCount = info.generationTokenCount
                                    localPromptTokenCount = info.promptTokenCount
                                    localCachedPromptTokenCount =
                                        info.cachedPromptTokenCount > 0
                                        ? info.cachedPromptTokenCount
                                        : 0
                                    localStdPromptTokPerSec = info.promptTokensPerSecond
                                    localStdGenTokPerSec = info.tokensPerSecond
                                    localStdStopReason =
                                        switch info.stopReason {
                                        case .stop: .eos
                                        case .length: .maxTokens
                                        case .cancelled: .cancelled
                                        case .interrupted:
                                            // Upstream #798: `ChatSession.interrupt()` is the only emitter
                                            // and this flat token route builds its own cache outside a
                                            // ChatSession response. Permanent shape, not unwired.
                                            .cancelled
                                        case .steered:
                                            // Upstream #608: a step handed off to mid-turn steering, so the
                                            // turn has not ended. The prior reason stands. This route calls
                                            // no `session.steer`; no wire word is invented for it.
                                            localStdStopReason
                                        }
                                    // MTP speculative decoding metrics (upstream Evaluate.swift)
                                    localStdProposedDraftTokens = info.proposedDraftTokens
                                    localStdAcceptedDraftTokens = info.acceptedDraftTokens
                                    localStdPassthroughReason = info.passthroughReason
                                }
                            }

                            // Flush any remaining buffered text from collector
                            // Upstream: record whether generation ended mid-thought so we can
                            // emit incompleteOutput metadata. Capture isInsideReasoning before
                            // finalize() mutates the collector state.
                            let endedInsideReasoning = collector.isInsideReasoning
                            let finalSegments = collector.finalize()
                            for segment in finalSegments {
                                switch segment {
                                case .reasoning(let segmentText):
                                    continuation.yield(.init(kind: .reasoning(segmentText)))
                                case .response(let segmentText):
                                    continuation.yield(.init(kind: .text(segmentText)))
                                }
                            }

                            // Skill pattern: deterministic cleanup after stream exhaustion
                            await stdTokenTask.value

                            // The cache holds the prompt plus every token written; `.info`
                            // named both. No `.info` (cancel, stop sequence) claims no price.
                            var laneCacheBytes: Int?
                            var laneCacheTokens: Int?
                            if let lanePromptTokens = localPromptTokenCount {
                                let laneHeld =
                                    lanePromptTokens
                                    + (localStdTokenCount ?? localStdTokenIds.count)
                                let laneStatus = KVCacheStatus(
                                    cache: laneCache,
                                    phase: .realized,
                                    processedTokenCount: laneHeld)
                                if laneStatus.memoryBytes > 0 {
                                    laneCacheBytes = laneStatus.memoryBytes
                                    laneCacheTokens = laneHeld
                                }
                            }

                            return StandardReasoningResult(
                                stoppedBySequence: localStdStoppedBySeq,
                                stopReason: localStdStopReason,
                                tokenCount: localStdTokenCount,
                                reasoningTokenCount: min(
                                    localStdReasoningTokenCount,
                                    localStdTokenCount ?? metrics.generatedTokenCount),
                                genTokPerSec: localStdGenTokPerSec,
                                promptTokPerSec: localStdPromptTokPerSec,
                                tokenIds: localStdTokenIds,
                                endedInsideReasoning: endedInsideReasoning,
                                proposedDraftTokens: localStdProposedDraftTokens,
                                acceptedDraftTokens: localStdAcceptedDraftTokens,
                                passthroughReason: localStdPassthroughReason,
                                accumulatedText: localStdAccumulated.isEmpty
                                    ? nil : localStdAccumulated,
                                promptTokenCount: localPromptTokenCount,
                                cachedPromptTokenCount: localCachedPromptTokenCount,
                                laneCacheBytes: laneCacheBytes,
                                laneCacheTokens: laneCacheTokens
                            )
                        }
                    } catch {
                        continuation.yield(
                            .init(
                                kind: .error(
                                    InferenceError.standardPathFailed(
                                        "reasoning generation failed: \(error.localizedDescription)"
                                    ).errorDescription ?? "error"
                                )
                            )
                        )
                        return
                    }

                    // Sync reasoning result back to outer scope
                    if let tc = stdResult.tokenCount {
                        actualTokenCount = tc
                    }
                    if let sr = stdResult.stopReason {
                        lastStopReason = sr
                    }
                    generationTokPerSec = stdResult.genTokPerSec
                    promptTokPerSec = stdResult.promptTokPerSec
                    metrics.generatedTokenCount += stdResult.tokenIds.count
                    // Capture assistant text for pool message history tracking
                    stdAccumulated = stdResult.accumulatedText
                    lanePricedBytes = stdResult.laneCacheBytes
                    lanePricedTokens = stdResult.laneCacheTokens

                    // Upstream: emit diagnostic metadata about generation state.
                    if !stdResult.stoppedBySequence, !Task.isCancelled {
                        // Upstream: if generation ended inside a reasoning block
                        // (budget exhausted before closing </think>), emit incompleteOutput
                        // metadata so downstream knows the thought was truncated.
                        // Mirrors runReasoning's result.endedInsideReasoning check.
                        if stdResult.endedInsideReasoning {
                            continuation.yield(
                                .init(
                                    kind: .guidedGenDiagnostic(
                                        grammarTerminated: false,
                                        incompleteOutput: true)))
                        }
                        continuation.yield(
                            .init(
                                kind: .done(
                                    lastStopReason ?? .eos,
                                    tokenCount: actualTokenCount ?? metrics.generatedTokenCount,
                                    promptTokenCount: stdResult.promptTokenCount,
                                    tokPerSec: generationTokPerSec,
                                    promptTokPerSec: promptTokPerSec,
                                    reasoningTokenCount: min(
                                        stdResult.reasoningTokenCount,
                                        actualTokenCount ?? metrics.generatedTokenCount),
                                    cachedPromptTokens: stdResult.cachedPromptTokenCount)))
                    }

                    // MARK: - Standard ChatSession Path (non-reasoning fallback)
                    /// Non-reasoning models continue through ChatSession.streamDetails()
                    /// for text + multimodal generation with tool dispatch support.
                } else {
                    var localStdAccumulated = ""
                    // MTP speculative decoding telemetry. Populated when ChatSession
                    // internal iterator is SpeculativeTokenIterator (non-reasoning MTP path).
                    // Same fields as MTP bypass path. .done carries them regardless of path.
                    var localStdProposedDraftTokens: Int?
                    var localStdAcceptedDraftTokens: Int?
                    var localStdPassthroughReason: String?
                    // Thinking tokens on this lane, read from GenerateCompletionInfo. nil until a
                    // .info arrives. The wire omits the field rather than claiming 0 unmeasured.
                    // Named apart from the reasoning lane's per-token counter above: same meaning,
                    // different authority (that one counts tokens, this one is upstream's number).
                    var streamedReasoningTokenCount: Int?
                    // True input-token count (upstream GenerateCompletionInfo.promptTokenCount),
                    // captured from this branch's .info. nil → wire keeps pre-flight estimate.
                    var localPromptTokenCount: Int?
                    // Upstream GenerateCompletionInfo.cachedPromptTokenCount (mlx-swift-lm
                    // landed in 604fae7): prompt tokens served by a reused KV-cache prefix
                    // instead of being prefilled. nil until a .info arrives (0 = no reuse).
                    var localCachedPromptTokenCount: Int?

                    // ChatSession's KV cache already holds context from previous rounds.
                    // newMessages (set above) contains only what's not yet cached:
                    //  - pool hit  → new user message only
                    //  - pool miss → full history including system instructions
                    // `chatSession` was acquired before the reasoning/fm branches; if it
                    // is nil here the FM path already consumed it. Report, don't crash.
                    // Rejected-tool-call recovery. Codex-aligned semantics (codex-rs
                    // mcp_tool_call.rs: malformed tool JSON -> surface the error and let
                    // the model retry, never hard-abort the loop). Pinned upstream
                    // (mlx-swift-lm e3d4a20, ChatSession L1390-1404): once
                    // toolDispatch != nil, a rejected tool call rolls back ONLY the
                    // failed assistant turn, persists the rolled-back cache "so the
                    // next request cannot reuse rejected output", then throws
                    // RejectedToolCallError. The caller owns recovery. ocoreai is that
                    // caller: it re-enters the SAME chatSession with a fresh corrective
                    // turn (committed user turn + any already-executed tool results are
                    // preserved upstream, so re-entry does not double-feed). Bounded at
                    // 3 attempts; on exhaustion the original error propagates to the
                    // outer `.error` handling (legacy 500 wire behavior). Unchanged.
                    //
                    // Boundary + prompt values come from `StdToolCallRecovery`
                    // (file scope). Pinned by StdToolCallRecoveryTests exact values.
                    var stdRetryMessages: [MLXLMCommon.Chat.Message] = newMessages
                    let maxStdRejectedAttempts = StdToolCallRecovery.maxAttempts
                    var interruptSubmitted = false
                    // At most one degenerate-recovery steer per request (invariant 2).
                    var degenerateSteerUsed = false
                    for stdRejectedAttempt in 1 ... maxStdRejectedAttempts {
                        // Set when this pass ends by consumer-side break, rejection, or
                        // upstream cancel — `shouldRecord`'s negative terms. Upstream keeps
                        // no assistant message for such a pass; nothing may be booked.
                        var passRolledBack = false
                        // The event mirror of upstream's `producedReasoning`: a `.reasoning`
                        // chunk arrived. The info's count is not it — it is the iterator's,
                        // nil whenever the processor does not track reasoning, however much
                        // thinking streamed (upstream `SynchronousGenerationLoopResult`).
                        var stdReasoningSeen = false
                        do {
                            guard let chatSession else {
                                logger.error(
                                    "Standard ChatSession path entered with nil chatSession")
                                continuation.yield(
                                    .init(
                                        kind: .error(
                                            "Engine internal error: no active chat session")))
                                continuation.finish()
                                return
                            }
                            streamDetailsLoop: for try await generation
                                in chatSession.streamDetails(
                                    to: stdRetryMessages
                                )
                            {
                                if Task.isCancelled || cancellation.isCancelled, !interruptSubmitted
                                {
                                    // #798 cancel half, same opt-in as the submit below: a user stop
                                    // asks upstream to end at its safe point keeping the reply, then
                                    // drains to the normal end so the release books a turn whose KV
                                    // matches its transcript. Consumer-cancel below stays the rollback.
                                    if options.midTurnSteer {
                                        do {
                                            try chatSession.interrupt()
                                            interruptSubmitted = true
                                        } catch {
                                            logger.error(
                                                "mid-turn interrupt rejected: \(error) — stop takes the rollback route"
                                            )
                                        }
                                    }
                                    if !interruptSubmitted {
                                        // The rollback half of #798: the stream is broken, so
                                        // upstream marks the turn consumer-terminated and
                                        // records nothing.
                                        passRolledBack = true
                                        let cancelTokPerSec =
                                            (actualTokenCount ?? 0) > 0
                                            ? Double(actualTokenCount ?? 0)
                                                / (Double(metrics.overallMs) / 1000.0)
                                            : nil
                                        continuation.yield(
                                            .init(
                                                kind: .done(
                                                    StopReason.cancelled,
                                                    tokenCount: actualTokenCount ?? 0,
                                                    tokPerSec: cancelTokPerSec,
                                                    promptTokPerSec: promptTokPerSec,
                                                    reasoningTokenCount: 0)))
                                        break
                                    }
                                }
                                // #608/#798 opt-in (#798 ships): queued steers enter the live
                                // session at any generation boundary, upstream applies them at
                                // its safe point; a rejection re-queues, nothing is ever dropped.
                                // A submitted stop stops accepting new input, not drains the stale queue.
                                if options.midTurnSteer, !interruptSubmitted,
                                    SteerQueue.shared.pendingCount(sessionKey: convKey) > 0
                                {
                                    let queued = SteerQueue.shared.drain(sessionKey: convKey)
                                    var requeueFrom = queued.count
                                    for (i, steer) in queued.enumerated() {
                                        do {
                                            try chatSession.steer(steer.text)
                                        } catch {
                                            requeueFrom = i
                                            logger.error(
                                                "mid-turn steer rejected: \(error)"
                                            )
                                            break
                                        }
                                    }
                                    for steer in queued[requeueFrom...] {
                                        SteerQueue.shared.enqueue(
                                            sessionKey: convKey, text: steer.text)
                                    }
                                }
                                switch generation {
                                case .chunk(let text):
                                    if actualTokenCount == nil {
                                        metrics.firstTokenMs = metrics.overallMs
                                    }
                                    metrics.incrementGenerated()
                                    localStdAccumulated += text
                                    let (shouldBreakS3, newText3) = checkStopSequence(
                                        segment: text,
                                        accumulated: localStdAccumulated,
                                        eventKind: { .text($0) },
                                        tokenCount: actualTokenCount,
                                        tokenFallback: metrics.generatedTokenCount,
                                        promptTokPerSec: promptTokPerSec,
                                        requestStopSequences: requestStopSequences,
                                        continuation: continuation,
                                        metrics: metrics,
                                    )
                                    if shouldBreakS3 {
                                        // Breaking the stream mid-generation is a consumer
                                        // termination: upstream records no assistant message
                                        // for the delivered prefix.
                                        passRolledBack = true
                                        localStdAccumulated = newText3
                                        lastStopReason = .stopSequence
                                        break streamDetailsLoop
                                    }
                                case .reasoning(let text):
                                    // Upstream #563 frames reasoning on the ChatSession lane too, so a
                                    // tools-or-schema turn on a reasoning model. The case that skips the
                                    // token-level reasoning branch below. Used to deliver its thinking
                                    // nowhere. It is a separate channel, never content: `localStdAccumulated`
                                    // becomes the pooled assistant message (L4824), so the thought is scanned
                                    // for the caller's stop sequences without being written into it.
                                    stdReasoningSeen = true
                                    if actualTokenCount == nil {
                                        metrics.firstTokenMs = metrics.overallMs
                                    }
                                    metrics.incrementGenerated()
                                    let (shouldBreakR2, _) = checkStopSequence(
                                        segment: text,
                                        accumulated: localStdAccumulated + text,
                                        eventKind: { .reasoning($0) },
                                        tokenCount: actualTokenCount,
                                        tokenFallback: metrics.generatedTokenCount,
                                        promptTokPerSec: promptTokPerSec,
                                        requestStopSequences: requestStopSequences,
                                        continuation: continuation,
                                        metrics: metrics,
                                    )
                                    if shouldBreakR2 {
                                        passRolledBack = true
                                        lastStopReason = .stopSequence
                                        break streamDetailsLoop
                                    }
                                case .info(let completionInfo):
                                    // One .info per generation step; the tool loop runs one
                                    // step per generate() call, so the turn's total is the sum
                                    // — first-wins reported step 1 only (measured 12-08: 53 vs 77 delivered).
                                    actualTokenCount =
                                        (actualTokenCount ?? 0)
                                        + completionInfo.generationTokenCount
                                    localPromptTokenCount = completionInfo.promptTokenCount
                                    stdPromptTokenCount = completionInfo.promptTokenCount
                                    localCachedPromptTokenCount =
                                        completionInfo.cachedPromptTokenCount > 0
                                        ? completionInfo.cachedPromptTokenCount
                                        : 0
                                    // Honest cache accounting: the pool deduped the feed, but
                                    // upstream is the only party that knows whether the KV cache
                                    // kept the prefix. One line per warm turn either way, and the
                                    // same pair folded into the per-model ledger behind
                                    // GET /v1/models/:model/kv-cache. Upstream's numbers only,
                                    // never inferred here.
                                    accountPrefixReuse(
                                        convKey: convKey,
                                        modelId: modelId,
                                        withheldMessages: divergenceIndex,
                                        prefilled: completionInfo.promptTokenCount,
                                        cached: completionInfo.cachedPromptTokenCount,
                                        promptSeconds: completionInfo.promptTime)
                                    // Capture both throughput metrics from upstream GenerateCompletionInfo
                                    promptTokPerSec = completionInfo.promptTokensPerSecond
                                    generationTokPerSec = completionInfo.tokensPerSecond
                                    lastStopReason =
                                        switch completionInfo.stopReason {
                                        case .stop: .eos
                                        case .length: .maxTokens
                                        case .cancelled: .cancelled
                                        case .interrupted:
                                            // Upstream #798: emitted when the cancel route above called
                                            // `interrupt()`. The reply is recorded upstream, so the split
                                            // landed as retain; on the wire it stays a user-requested stop.
                                            .cancelled
                                        case .steered:
                                            // Upstream #608: the step yielded to steering and a successor
                                            // continues the turn, so this is not the turn's end. The prior
                                            // reason stands. See the same arm in the std `.info` site above.
                                            lastStopReason
                                        }
                                    // The raw stop reason decides the ledger, not the wire
                                    // mapping above: `.interrupted` is recorded upstream
                                    // (retain, #798) while a raw `.cancelled` records nothing.
                                    passRolledBack = completionInfo.stopReason == .cancelled
                                    // MTP speculative decoding metrics. Present when ChatSession
                                    // uses SpeculativeTokenIterator internally. Nil on standard path.
                                    localStdProposedDraftTokens = completionInfo.proposedDraftTokens
                                    localStdAcceptedDraftTokens = completionInfo.acceptedDraftTokens
                                    localStdPassthroughReason = completionInfo.passthroughReason
                                    streamedReasoningTokenCount = completionInfo.reasoningTokenCount
                                case .toolCall(let mlxTC):
                                    let tc = InferenceEvent.mlxToolCall(from: mlxTC)
                                    continuation.yield(.init(kind: .toolCall(tc)))
                                case .rejectedToolCall(let rejection):
                                    // Upstream #512/#538 (mlx-swift-lm 7871b09): no-tools
                                    // standard ChatSession path. A rejection here is a
                                    // protocol anomaly, not a dispatchable event. Matches
                                    // upstream own convention (MLXLanguageModel logs it on
                                    // the non-throwing decoder path). Deliberately does not
                                    // log rawTextPreview (upstream: may contain sensitive
                                    // argument values). reason/toolName/detail are the safe
                                    // diagnostic fields.
                                    // A rejected call on a completing pass keeps upstream's
                                    // `shouldRecord` false: the turn's message is not recorded.
                                    passRolledBack = true
                                    self.logger.warning(
                                        "Standard ChatSession path: rejected tool call — reason=\(rejection.reason.rawValue) tool=\((rejection.toolName.map { String($0) } ?? "nil")) detail=\((rejection.detail.map { String($0) } ?? "nil"))"
                                    )
                                case .steering(let event):
                                    // Reachable now via the `options.midTurnSteer` submission:
                                    // applied is silence (the model has it), failed re-queues the
                                    // verbatim text so the loop-end flush returns it to the user.
                                    if case .failed(let failure) = event {
                                        for text in failure.instructions {
                                            SteerQueue.shared.enqueue(
                                                sessionKey: convKey, text: text)
                                        }
                                        logger.error(
                                            "mid-turn steer not applied (\(failure.reason)), returned to composer path"
                                        )
                                    }
                                }
                            }

                            // Invariant 2: a turn that delivered at most one token under a budget that
                            // asked for more is not an answer. Compute the shape here, BEFORE the
                            // terminal .done, so a tool-declaring (agent) turn gets one bounded
                            // recovery steer below instead of leaving as a plain-success .done.
                            let degenerateSuspected = DegenerateTurn.isSuspected(
                                tokenCount: actualTokenCount ?? metrics.generatedTokenCount,
                                stopReason: lastStopReason,
                                requestedMaxTokens: genParams.maxTokens
                            )
                            let willSteerDegenerate = DegenerateTurn.shouldSteer(
                                suspected: degenerateSuspected,
                                toolsDeclared: registeredToolSpecs?.isEmpty == false,
                                alreadySteered: degenerateSteerUsed,
                                attemptsRemain: stdRejectedAttempt < maxStdRejectedAttempts
                            )
                            // Emit final .done event with prompt throughput + MTP telemetry. Suppressed
                            // on the steer iteration so the wire never sees two .done. The recovery
                            // re-entry below emits the single authoritative one.
                            if !Task.isCancelled, !willSteerDegenerate {
                                continuation.yield(
                                    .init(
                                        kind: .done(
                                            lastStopReason ?? .eos,
                                            tokenCount: actualTokenCount
                                                ?? metrics.generatedTokenCount,
                                            promptTokenCount: localPromptTokenCount,
                                            tokPerSec: generationTokPerSec,
                                            promptTokPerSec: promptTokPerSec,
                                            reasoningTokenCount: streamedReasoningTokenCount,
                                            cachedPromptTokens: localCachedPromptTokenCount,
                                            proposedDraftTokens: localStdProposedDraftTokens,
                                            acceptedDraftTokens: localStdAcceptedDraftTokens,
                                            passthroughReason: localStdPassthroughReason)))
                            }
                            logger.info(
                                "StdTurn: \(convKey) fed=\(newMessages.count) of \(mlxMessages.count) divergence=\(divergenceIndex) tokens=\(actualTokenCount ?? metrics.generatedTokenCount) reason=\(String(describing: lastStopReason)) upstreamPrompt=\(String(describing: localPromptTokenCount)) upstreamCached=\(String(describing: localCachedPromptTokenCount)) firstTokenMs=\(metrics.firstTokenMs) overallMs=\(metrics.overallMs)"
                            )
                            if degenerateSuspected {
                                // Invariant 2: a turn that delivered at most one token under a budget that
                                // asked for more is not an answer, and it must not leave the process as a
                                // plain success. The cost story that used to live here is retired twice over:
                                // "the turn never forwarded its prompt" died to a measured prefill cost
                                // (CHANGELOG 10-22(11)), and the numbers that buried it were themselves
                                // mislabelled, `firstTokenMs` is stamped at the first output chunk
                                // (`EngineInference.swift:4635`), and this path emits that chunk when the
                                // generation completes (a healthy 200-token turn reported
                                // firstTokenMs=4671.26 at overallMs=4672.66), so it is whole-turn latency.
                                // Two points at one 713-token prompt, 1 token ≈147 ms, 200 tokens ≈4672 ms,
                                // give fixed ≈124 ms and ≈44 tok/s, which is why the line now reports
                                // `wholeTurnMs` and stops reporting a first-token time it cannot mean, and
                                // why it names the instrument that *does* answer "why" instead of
                                // gesturing at prefill (Engine/DegenerateMarginProbe.swift).
                                logger.error(
                                    "Degenerate generation for \(convKey) — tokens=\(actualTokenCount ?? metrics.generatedTokenCount) reason=eos under max_tokens=\(genParams.maxTokens ?? -1), wholeTurnMs=\(String(format: "%.1f", metrics.overallMs)) promptTokens=\(localPromptTokenCount ?? -1): this turn completed as a success carrying one token — the model chose EOS where the task asked for more, and the cost is consistent with a prefill that ran; why it stopped is not measured on this path (OCOREAI_MARGIN_PROBE=1 reads the terminating step's margin) — not an answer"
                                )
                            }
                            // The shape is detected above; the number that says *why* is
                            // measured here. Opt-in because it costs one extra short generation
                            // on a turn that already failed. Healthy turns stay untouched, and
                            // the chat face cannot carry logprobabilities at all (ChatSession has no
                            // probability path; see DegenerateMarginProbe.swift header).
                            // The caller owns the gate: collapse-only by default (healthy turns pay
                            // nothing); `=all` measures every turn, so a margin can be paired with an
                            // outcome instead of only with a collapse.
                            if DegenerateMarginProbe.isEnabled,
                                degenerateSuspected || DegenerateMarginProbe.runsOnEveryTurn
                            {
                                let marginPairs = stdRetryMessages.map {
                                    DegenerateMarginProbe.MessagePair(
                                        role: $0.role.rawValue, content: $0.content)
                                }
                                let marginHasMedia = stdRetryMessages.contains {
                                    !$0.images.isEmpty || !$0.videos.isEmpty || !$0.audios.isEmpty
                                }
                                _ = await DegenerateMarginProbe.run(
                                    container: handleRef.modelContainer,
                                    instructions: systemInstructions,
                                    messagePairs: marginPairs,
                                    hasMedia: marginHasMedia,
                                    tools: registeredToolSpecs,
                                    expectedPromptTokens: localPromptTokenCount,
                                    steps: 4,
                                    baseParameters: genParams,
                                    logger: logger)
                            }
                            if willSteerDegenerate {
                                // Recover, don't launder: the collapsed turn's accumulation and
                                // accounting are cleared so the recovery turn's output is the
                                // authoritative answer, not concatenated onto the one-token stop, and
                                // its suppressed .done is emitted by this re-entry. Mirror of the
                                // rejected-tool-call corrective (`stdRetryMessages = [corrective]`,
                                // pinned by StdToolCallRecoveryTests). The session already holds the
                                // committed user turn, so re-entering with only the steer does not
                                // double-feed.
                                degenerateSteerUsed = true
                                localStdAccumulated = ""
                                lastStopReason = nil
                                actualTokenCount = nil
                                localPromptTokenCount = nil
                                localCachedPromptTokenCount = nil
                                logger.warning(
                                    "Degenerate tool turn on \(convKey) — re-entering once with a recovery steer instead of returning a one-token success (invariant 2)"
                                )
                                stdRetryMessages = [
                                    MLXLMCommon.Chat.Message.user(DegenerateTurn.recoveryText)
                                ]
                                continue
                            }
                            // Capture assistant text for pool message history tracking
                            if !localStdAccumulated.isEmpty {
                                stdAccumulated = localStdAccumulated
                            }
                            // `shouldRecord`'s positive terms read from this side: content,
                            // or produced reasoning (the thinking-only turn upstream records
                            // as an empty assistant message). With the pass unrolled, that
                            // is the whole condition; the release site books that message.
                            stdAssistantTurnRecorded =
                                !passRolledBack
                                && (stdAccumulated != nil || stdReasoningSeen)
                            // Generation completed without rejection. Exit the bounded
                            // recovery loop; the rejected path re-enters from catch below.
                            break
                        } catch let rejection as MLXLMCommon.RejectedToolCallError {
                            logger.warning(
                                "Standard ChatSession path: rejected tool call — attempt \(stdRejectedAttempt)/\(maxStdRejectedAttempts) reason=\(rejection.rejection.reason.rawValue) tool=\((rejection.rejection.toolName.map { String($0) } ?? "nil"))"
                            )
                            if StdToolCallRecovery.decide(attempt: stdRejectedAttempt) == .abort {
                                logger.error(
                                    "Standard ChatSession path: rejected-tool-call retry exhausted after \(maxStdRejectedAttempts) attempts — refusing by name (\(rejection.rejection.reason.rawValue))"
                                )
                                throw AppError.toolCallRetryExhausted(
                                    attempts: stdRejectedAttempt,
                                    reason: rejection.rejection.reason.rawValue,
                                    toolName: rejection.rejection.toolName.map { String($0) }
                                )
                            }
                            // Reset partial accumulation from the rolled-back pass so
                            // the retry's output is not concatenated onto rejected text.
                            localStdAccumulated = ""
                            lastStopReason = nil
                            // Reason-aware corrective (09-21 live-evidence: the pinned
                            // prompt says "malformed". Blind to undeclared-tool rejections
                            // where naming the real surface is what converges recovery).
                            stdRetryMessages = [
                                StdToolCallRecovery.correctiveMessage(
                                    reasonCode:
                                        rejection.rejection.reason.rawValue,
                                    availableTools: (registeredToolSpecs ?? []).compactMap { spec in
                                        let f = spec["function"] as? [String: any Sendable]
                                        return f?["name"] as? String
                                    },
                                )
                            ]
                        }
                    }
                }

            } catch let error {
                // RAII: guarantee pool slot release on any inference exception.
                await releasePoolSlot()
                throw error
            }

            // Normal completion: release pool slot if still held.
            // Early-return paths (guided gen / MTP on pool hit) already released and niled chatSession,
            // so subsequent calls to releasePoolSlot are no-ops.
            //
            // Set lastAssistantMessage for pooled session history extension:
            // - Standard reasoning path: localStdAccumulated (from reasoning TokenCollector)
            // - Standard ChatSession path: localStdAccumulated (from streamDetails)
            // FM path accumulates in fmAccumulated, MTP in mtpAccumulated. Both are local
            // to their respective blocks and released before this point via early-release.
            // At this scope, localStdAccumulated holds the assistant response text.
            // The booking decision is one pure home, exact-value tested there
            // (`MLXSessionPool.ledgerAssistantKey`): book what upstream recorded, nothing
            // more. A turn that ran off the pool or that upstream rolled back books nothing.
            // `release` still decides whether the ledger can describe the feed.
            let ledgerKey = MLXSessionPool.ledgerAssistantKey(
                answeredText: stdAccumulated,
                runsOnPooledSession: runsOnPooledSession,
                recordedByUpstream: stdAssistantTurnRecorded)
            if let ledgerKey {
                await releasePoolSlotWithAssistant(
                    ledgerKey, promptTokens: stdPromptTokenCount)
            } else {
                await releasePoolSlot()
            }
            // Video delivery is claimed only for a turn that answered with text: "delivered"
            // means the turn both took frames and answered, and an empty (thinking-only) turn
            // is the honest direction to under-claim, not a fact to publish.
            if stdAccumulated != nil {
                recordVideoDelivery(promptTokens: stdPromptTokenCount)
            }
        }

        // Layer 0: Wired memory GPU hard-isolation + GPU telemetry
        // Scopes wired limit to this inference request. Auto-released on completion/error.
        // Policy: WiredMaxPolicy when config.wiredMemory.policy == "max", else WiredSumPolicy.
        let logRef = self.logger
        if config.wiredMemory.enabled {
            // Estimate ticket size: per-request GPU memory delta (KV cache + activations).
            // Weights are already resident in the LoadedModel's GPU memory. They are NOT
            // per-request overhead and must not be counted here: prev formula included
            // vocabSize*8 which double-counted resident weights, causing admission gate to
            // under-estimate per-request headroom and over-accept requests that could OOM).
            //
            // KV cache per-token estimate for 4bit quantized models:
            //  ~2 KiB/token (covers K+V across all layers at 4-bit quantization).
            // For context lengths L: ticket ≈ L * 2048 bytes.
            // bytesOverride from config takes priority when set.
            let ticketSize: Int
            if config.wiredMemory.bytesOverride > 0 {
                ticketSize = Int(config.wiredMemory.bytesOverride)
            } else {
                ticketSize = Int(loaded.modelConfig.maxContextLength) * 2048
            }

            // FIXED: Hashable policies derive stable identity from their value (cap), not UUID.
            // Custom ID broke WiredMemoryManager's grouping/hysteresis logic.
            // Aligns with upstream WiredMemoryPolicies.swift, 4 policies supported:
            //  sum → WiredSumPolicy, max → WiredMaxPolicy,
            //  budget → WiredBudgetPolicy, fixed → WiredFixedPolicy.
            let wmPolicy: any WiredMemoryPolicy =
                switch config.wiredMemory.policy {
                case "sum":
                    WiredSumPolicy(cap: nil)
                case "budget":
                    WiredBudgetPolicy(
                        baseBytes: config.wiredMemory.budgetBaseBytes,
                        cap: config.wiredMemory.budgetCap
                    )
                case "fixed":
                    WiredFixedPolicy(limit: max(1, config.wiredMemory.fixedLimit))
                default:
                    WiredMaxPolicy()
                }

            let ticket = WiredMemoryTicket(
                size: ticketSize,
                policy: wmPolicy,
                manager: .shared,
                kind: WiredMemoryTicketKind.active,
            )

            // GPU telemetry: pre-inference snapshot
            let preSnapshot = Memory.snapshot()
            logRef.debug(
                "GPU pre-inference [\(modelId)] active: \(preSnapshot.activeMemory / 1_048_576)MB, cache: \(preSnapshot.cacheMemory / 1_048_576)MB, peak: \(preSnapshot.peakMemory / 1_048_576)MB"
            )
            _ = await self.memoryTracker?.reportGPUActiveBytes(UInt64(preSnapshot.activeMemory))

            // Acquire wired limit, run inference, then release
            _ = await ticket.start()
            let caughtError: (any Error)?
            do {
                try await runInferenceBody(wiredMemoryTicket: ticket)
                caughtError = nil
            } catch {
                caughtError = error
            }
            _ = await ticket.end()

            // GPU telemetry: post-inference snapshot
            let postSnapshot = Memory.snapshot()
            let gpuDelta = preSnapshot.delta(postSnapshot)
            logRef.debug(
                "GPU post-inference delta [\(modelId)] active: \(gpuDelta.activeMemory / 1_048_576)MB, cache: \(gpuDelta.cacheMemory / 1_048_576)MB"
            )

            // Propagate error if caught. Preserve the underlying cause (aligned
            // with the catch in `_runPipelinedConstrainedDecoding`: a generic "inference failed" loses
            // the GuidedGenerationError/OOM/timeout distinction clients need).
            if let caughtError {
                continuation.yield(
                    .init(kind: .error(inferenceTopLevelFailedMessage(for: caughtError))))
            }

            metrics.inferenceMs = metrics.overallMs
            continuation.finish()
            return
        }

        // Execute inference body without wired memory scoping
        do {
            try await runInferenceBody(wiredMemoryTicket: nil)
        } catch {
            continuation.yield(.init(kind: .error(inferenceTopLevelFailedMessage(for: error))))
        }

        metrics.inferenceMs = metrics.overallMs
        continuation.finish()
    }

    // extract stop-sequence matching into shared helper (all five lanes).
    // Previously duplicated 5× inside runInferenceBody (MTP reasoning/response,
    // MTP no-reasoning, standard reasoning/response, standard no-reasoning).
    // Returns (shouldBreak: Bool, updatedAccumulated: String).
    // `segment` = the chunk arriving now; `accumulated` = the whole reply INCLUDING it
    // (every caller appends before calling), so what the client already holds is
    // `accumulated.count - segment.count`.
    // Contract (OpenAI/vllm: the stop text is NOT part of the returned content):
    // cut at the EARLIEST occurrence anywhere in the reply, hand over only the text
    // that is both new and precedes the cut, then report `.stopSequence`.
    // Extra .done fields (promptTokPerSec, reasoningTokenCount, draft metrics) propagated
    // with nil defaults so callers that don't track them still compile.
    // nonisolated on purpose: the lanes call this from inside `modelContainer.perform`
    // closures where actor isolation cannot follow, so the three request-level values it
    // used to capture (sequences, continuation, metrics) travel as parameters.
    nonisolated func checkStopSequence(
        segment: String,
        accumulated: String,
        eventKind: @escaping @Sendable (String) -> InferenceEvent.Kind,
        tokenCount: Int?,
        tokenFallback: Int,
        promptTokPerSec: Double? = nil,
        reasoningTokenCount: Int? = nil,
        requestStopSequences: [String],
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation,
        metrics: PerRequestMetrics
    ) -> (Bool, String) {
        if requestStopSequences.isEmpty {
            continuation.yield(.init(kind: eventKind(segment)))
            return (false, accumulated)
        }
        let alreadyEmitted = max(0, accumulated.count - segment.count)
        guard
            let hit = Self.firstStopOccurrence(
                in: accumulated, sequences: requestStopSequences)
        else {
            continuation.yield(.init(kind: eventKind(segment)))
            return (false, accumulated)
        }
        let kept = String(accumulated[..<hit.range.lowerBound])
        if kept.count > alreadyEmitted {
            let fresh = String(kept.dropFirst(alreadyEmitted))
            if !fresh.isEmpty {
                continuation.yield(.init(kind: eventKind(fresh)))
            }
        }
        let tc = tokenCount ?? tokenFallback
        let tokPerSec: Double? =
            tc > 0 ? Double(tc) / (Double(metrics.overallMs) / 1000.0) : nil
        continuation.yield(
            .init(
                kind: .done(
                    StopReason.stopSequence,
                    tokenCount: tc,
                    tokPerSec: tokPerSec,
                    promptTokPerSec: promptTokPerSec,
                    reasoningTokenCount: reasoningTokenCount)))
        return (true, kept)
    }

    // MARK: - Static helpers (CoreAI path)

    /// Check decoded text for any stop sequence. Returns the earliest match offset.
    /// Aligned with upstream `StopSequences.matches` but at text level.
    /// Earliest occurrence of any stop sequence in `text`, plus the sequence that matched.
    ///
    /// Searches the WHOLE reply, not just its end. A stop sequence that arrives in the
    /// middle of a decoded chunk is still a stop. The suffix-only test this replaces
    /// (measured 10-18, live) missed those and also dropped a whole chunk when the match
    /// landed at offset 0: `stop:["2"]` returned the full count 1…20, and
    /// `stop:["banana"]` returned four bananas where the same prompt with no stop returned
    /// five. The surface delivered text the client had asked to be cut, and lost a token it
    /// should have kept. Gate: `StopSequenceDeliveryTests`.
    nonisolated static func firstStopOccurrence(
        in text: String, sequences: [String]
    ) -> (range: Range<String.Index>, sequence: String)? {
        var best: (range: Range<String.Index>, sequence: String)?
        for seq in sequences where !seq.isEmpty {
            guard let found = text.range(of: seq) else { continue }
            if let current = best {
                if found.lowerBound < current.range.lowerBound {
                    best = (found, seq)
                }
            } else {
                best = (found, seq)
            }
        }
        return best
    }

    private struct StopMatch { let offset: String.Index }
    private static func firstMatchStopSequence(in text: String, sequences: [String]) -> StopMatch? {
        var bestEarly: StopMatch? = nil
        for seq in sequences where !seq.isEmpty {
            if let range = text.range(of: seq) {
                if let current = bestEarly {
                    if range.lowerBound < current.offset {
                        bestEarly = StopMatch(offset: range.lowerBound)
                    }
                } else {
                    bestEarly = StopMatch(offset: range.lowerBound)
                }
            }
        }
        return bestEarly
    }

    /// Yield ThinkTagParser + ToolCallParser events for a decoded text segment.
    /// Extracted to avoid duplicating the switch chain across 3 call sites.
    /// Returns the number of reasoning characters emitted (for reasoningTokenCount estimation).
    nonisolated private static func yieldParserEvents(
        _ decoded: String,
        thinkParser: inout ThinkTagParser,
        toolParser: inout ToolCallParser,
        continuation: AsyncThrowingStream<InferenceEvent, Error>.Continuation
    ) -> Int {
        var reasoningChars = 0
        for thinkEvent in thinkParser.consume(decoded) {
            switch thinkEvent {
            case .reasoning(let segText):
                reasoningChars += segText.utf8.count
                continuation.yield(.init(kind: .reasoning(segText)))
            case .text(let segText):
                for toolEvent in toolParser.consume(segText) {
                    switch toolEvent {
                    case .text(let plainText):
                        continuation.yield(.init(kind: .text(plainText)))
                    case .toolCall(let id, let name, let argsJSON):
                        continuation.yield(
                            .init(
                                kind: .toolCall(
                                    ToolCall(
                                        id: id,
                                        type: "function",
                                        function: ToolCallFunction(
                                            name: name,
                                            arguments: argsJSON
                                        )
                                    )
                                )))
                    }
                }
            }
        }
        return reasoningChars
    }
}

// MARK: - Reasoning Primed Detection (EnginePool helper)

extension EnginePool {
    /// Compute reasoning primed inside from rendered prompt tail, mirroring
    /// upstream `MLXLanguageModel.reasoningPrimedInside(input:config:tokenizer:)`.
    ///
    /// Upstream approach: prepare input → grab last 64 tokens → decode to text →
    /// `ReasoningEventEmitter.promptEndsInsideReasoning(tail:config:)`.
    /// This is more accurate than `switch promptStrategy` because it checks the
    /// actual rendered prompt tail rather than the strategy default.
    private static func computeReasoningPrimedInside(
        messages: [(role: String, content: String)],
        instructions: String?,
        config: ReasoningConfig,
        resize: CGSize,
        additionalContext: [String: any Sendable]?,
        container: ModelContainer
    ) async throws -> Bool {
        // Rebuild Chat.Message for processor
        // …with the instructions, so priming reads the tail of the prompt the turn actually
        // feeds rather than of a prompt missing its leading system turn.
        let rebuiltMessages = promptMessagesCarryingInstructions(
            messages.map { pair in
                Chat.Message(
                    role: Chat.Message.Role(rawValue: pair.role) ?? .system,
                    content: pair.content
                )
            },
            instructions: instructions
        )

        // Prepare input to get tokenized prompt
        let processing = UserInput.Processing(resize: resize)
        let userInput = UserInput(
            prompt: .chat(rebuiltMessages),
            processing: processing,
            additionalContext: additionalContext
        )
        let input = try await container.processor.prepare(input: userInput)

        // Decode last 64 tokens as rendered tail (same as upstream)
        let tokens = input.text.tokens.asArray(Int.self)
        let tailTokenCount = Swift.min(64, tokens.count)
        let tailTokens = Array(tokens.suffix(tailTokenCount))
        let renderedTail = await container.tokenizer.decode(tokenIds: tailTokens)

        return ReasoningEventEmitter.promptEndsInsideReasoning(
            renderedPromptTail: renderedTail,
            config: config
        )
    }

    /// P1-1 fix: .alwaysOn reasoning model protection for guided gen / MTP paths.
    ///
    /// Upstream MLXLanguageModel.respond() (L1060-L1072) prevents models whose
    /// promptStrategy is .alwaysOn from being routed through grammar-constrained
    /// paths. The grammar would truncate thinking tokens, producing broken output.
    ///
    /// Returns true when safe to use guided gen / MTP (reasoning absent or suppressible).
    /// Returns false when the model has an .alwaysOn reasoning config that cannot
    /// be disabled, in which case the request must fall through to ChatSession
    /// where ReasoningEventEmitter handles thinking segmentation correctly.
    /// Whether this turn generates *around* the pooled `ChatSession`.
    ///
    /// Both lanes below build their own KV cache (`GuidedGenerationLoop`, and
    /// `loaded.mtpKVCache(conversationId:)` for MTP) and release the pooled slot before
    /// generating, so a session rewind applied for them is work nobody spends, and a log
    /// line claiming one is the surface stating more than the engine delivered (AGENTS.md
    /// invariant 2). Media puts the turn back on `ChatSession` (neither lane carries media),
    /// which is why `carriesMedia` outranks both, and an unsafe grammar pairing falls through
    /// to the standard path rather than staying a bypass.
    ///
    /// One home for the routing fact; the two lanes keep their own guards because they bind
    /// values (`if let schema`, `guard let drafterContainer`) that this predicate cannot carry.
    nonisolated static func bypassesPooledChatSession(
        grammarSchemaPresent: Bool,
        constrainedLaneIsSound: Bool,
        mtpDrafterPresent: Bool,
        carriesMedia: Bool,
        messageCount: Int
    ) -> Bool {
        if carriesMedia { return false }
        if grammarSchemaPresent && constrainedLaneIsSound { return true }
        return mtpDrafterPresent && messageCount > 0
    }

    private static func reasoningSafeForConstrainedPaths(
        _ configuration: ModelConfiguration
    ) -> Bool {
        guard let rc = configuration.reasoningConfig else { return true }
        //  .alwaysOn models cannot disable thinking. Grammar would truncate reasoning
        do {
            _ = try rc.promptStrategy.additionalContext(forThinkingEnabled: false)
            return true
        } catch {
            return false
        }
    }
}
