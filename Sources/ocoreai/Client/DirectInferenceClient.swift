// Copyright © 2022-2026 uingei@163.com.
// Licensed under MIT.
/// DirectInferenceClient.swift. SwiftUI → EnginePool Fast Path
///
/// Direct bridge between SwiftUI views and the inference engine.
/// Bypasses HTTP entirely. Uses native `AsyncStream` for streaming
/// and typed `Message` objects for zero-serialization data flow.
///
/// ### Flow:
/// 1. UI sends ``InferenceRequest`` → 2. MessageBuilder assembles context
///    → 3. Scheduler submit (OOMGuard) → 4. EnginePool.acquire()
///    → 5. generateFromMessages() → 6. AsyncStream<InferenceEvent>
///    → 7. SwiftUI views consume text deltas in real-time

import Foundation

// MARK: - Inference Request

/// Single shared key for sessionless (nil `sessionId`) inference calls.
///
/// The calibration read path (``MessageBuilder`` → ``ComplexityAnalyzer``/
/// ``ThinkingBudget``) and the write path (``ThinkingTelemetry``) must agree on
/// the key or the adaptive loop is a silent no-op. A shared constant (rather than
/// a fresh ``UUID`` per call) keeps sessionless traffic on ONE bounded key and
/// guarantees read/write alignment.
private let _sessionlessKey = "sessionless"

struct InferenceRequest {
    let modelId: String
    let messages: [Message]
    let systemPrompt: String?
    let tools: [ToolDef]?
    let sessionId: String?

    /// Sampling parameters (Double to match EnginePool / SamplingConfiguration)
    let temperature: Double?
    /// Stop sequences for generation control (from ChatCompletionRequest `.stop`)
    let stopSequences: [String]?
    let topP: Double?
    let topK: Int?
    let maxTokens: Int?

    /// Cancellation token for mid-stream interrupt support.
    /// When nil (default), the request is non-cancellable.
    let cancellation: InferenceCancellation?

    /// Enable reasoning/chain-of-thought mode. Three-state:
    /// `nil` = no preference (model template default), `true` = force on,
    /// `false` = force off. Aligned with upstream `thinkingEnabled: Bool?`.
    let reasoning: Bool?

    /// Reasoning level for FM backend (light/moderate/deep). Nil defaults to reasoning bool.
    let reasoningLevel: String?

    /// Reasoning effort (codex-aligned words) for model chat templates (e.g. Qwen3.8).
    let reasoningEffort: String?

    /// Opt-in mid-turn steering for this turn (see `InferenceOptions.midTurnSteer`).
    let midTurnSteer: Bool

    init(
        modelId: String,
        messages: [Message],
        systemPrompt: String? = nil,
        tools: [ToolDef]? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        maxTokens: Int? = nil,
        stopSequences: [String]? = nil,
        sessionId: String? = nil,
        cancellation: InferenceCancellation? = nil,
        reasoning: Bool? = nil,
        reasoningLevel: String? = nil,
        reasoningEffort: String? = nil,
        midTurnSteer: Bool = false,
    ) {
        self.modelId = modelId
        self.messages = messages
        self.systemPrompt = systemPrompt
        self.tools = tools
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.maxTokens = maxTokens
        self.stopSequences = stopSequences
        self.sessionId = sessionId
        self.cancellation = cancellation
        self.reasoning = reasoning
        self.reasoningLevel = reasoningLevel
        self.reasoningEffort = reasoningEffort
        self.midTurnSteer = midTurnSteer
    }
}

// MARK: - Per-model context-window parity (compact, then 400 wall)

/// Enforce the per-model `maxContextWindow` cap on the Fast Path with FULL
/// wire-path semantics (``ChatHandler`` Phase 3.5, omlx `max_context_window`).
///
/// Historical gap: the Fast Path used a bare 400 backstop here while the wire
/// path first ran a rule-based compaction pass. The same prompt survived over
/// HTTP (auto-compacted) but died in the native UI with "Shorten the input".
/// This closes that behavioral branch: compact FIRST, throw the identical 400
/// only if the transcript still exceeds the cap after compaction.
///
/// Steps (mirrors ChatHandler Phase 3.5 exactly):
/// 1. estimate prompt tokens (same estimator as ``ConversationCompaction``)
/// 2. if over cap → PreCompact hooks; a veto aborts with a 400
///    (codex `PreCompactHookOutcome::Stopped` → turn aborted)
/// 3. ``ConversationCompaction/compact``. LLM-free, oldest-turn-first,
///    tool-call units atomic
/// 4. PostCompact observation (fire-and-await)
/// 5. re-estimate → adopt the compacted transcript if it now fits
/// 6. 400 wall on the final estimate (identical message to the wire path)
/// 7. ``ContextStatusStore`` reflects the effective prompt/window
///    (parity: `get_context_remaining` reads real values on both routes)
///
/// - Parameter hookRunner: compact-event hooks. Call sites pass
///   `enginePool.toolRegistry?.hookRunner`; tests inject a ``ToolHookRunner``
///   directly (thin seam, no EnginePool needed).
/// - Parameter store: where the effective prompt/window lands. Production
///   keeps ``ContextStatusStore/shared`` (so `get_context_remaining` reads
///   real values); tests inject a private store so concurrent suites in the
///   shared test process never last-writer-wins over each other.
func enforceContextWindow(
    cap: Int?,
    messages: [Message],
    hookRunner: ToolHookRunner? = nil,
    sessionId: String?,
    store: ContextStatusStore = .shared
) async throws -> (messages: [Message], removedCount: Int) {
    var transcript = messages
    let startTokens = ConversationCompaction.estimatePromptTokens(transcript)
    if !promptExceedsContextWindow(promptTokens: startTokens, maxContextWindow: cap) {
        await store.set(usedTokens: startTokens, windowLimit: cap)
        return (transcript, 0)
    }

    let preVerdict =
        await hookRunner?.evaluatePreCompact(
            reason: "context-window-exceeded",
            sessionId: sessionId
        ) ?? .allow
    if !preVerdict.isAllow {
        throw AppError.invalidRequest(
            "Compaction was vetoed by a PreCompact hook and the transcript still exceeds the context window. "
                + "Shorten the input, lower `reserveTokens`, or allow compaction for this request."
        )
    }

    let compacted = ConversationCompaction.compact(transcript, .init(maxPromptTokens: cap))
    if compacted.removedCount > 0 {
        _ = await hookRunner?.firePostCompact(
            reason: "context-window-exceeded",
            removedCount: compacted.removedCount,
            sessionId: sessionId
        )
        // Re-estimate the compacted transcript. If it now fits, Phase 4
        // proceeds on the compacted transcript (mirrors ChatHandler :505).
        if compacted.estimatedTokens <= (cap ?? 0) {
            transcript = compacted.messages
        }
    }

    let finalTokens = ConversationCompaction.estimatePromptTokens(transcript)
    await store.set(usedTokens: finalTokens, windowLimit: cap)
    if promptExceedsContextWindow(promptTokens: finalTokens, maxContextWindow: cap) {
        // Typed exhaustion (parity with ChatHandler Phase 3.5 wall; hermes-agent
        // #106260): compaction already removed every removable unit. The native
        // UI catches this as the typed error (not a string) and can direct the
        // user to a fresh session instead of retrying.
        //
        // `postTokens` = the POST-compaction floor (`compacted.estimatedTokens`),
        // i.e. the smallest transcript compaction can produce (protected prefix +
        // suffix + note). That is the number that *proves* exhaustion. "even
        // with zero removable messages left it is still X > cap". It equals the
        // original estimate when `removedCount == 0` (no-op), so one expression
        // is correct in both cases. (Using the original `finalTokens` here would
        // make "post_tokens"/"after compaction" a lie.)
        throw AppError.contextWindowExhausted(postTokens: compacted.estimatedTokens, cap: cap ?? 0)
    }
    return (transcript, compacted.removedCount)
}

// MARK: - Direct Inference Client

@MainActor
final class DirectInferenceClient {
    static let shared = DirectInferenceClient()

    private init() {}

    /// Strip MLX/Metal/framework internals from engine error messages before surfacing to UI.
    /// Returns a user-safe description that still preserves the root cause category.
    @MainActor private static func sanitizeEngineError(_ raw: String) -> String {
        var msg = raw
        // Strip Metal device names
        if let range = msg.range(of: #"; device = .*?"#, options: .regularExpression) {
            msg.removeSubrange(range)
        }
        // Strip framework-internal stack info
        if let range = msg.range(of: #"mlx\.|#MLX|#mlx\.swift"#, options: .regularExpression) {
            msg.replaceSubrange(range, with: "engine")
        }
        // Truncate excessively long messages (token IDs, hex dumps, etc.)
        if msg.count > 200 {
            msg = String(msg.prefix(197)) + "..."
        }
        return msg
    }

    /// Stream inference results directly from EnginePool.
    func stream(request: InferenceRequest) async throws -> AsyncStream<DirectChatChunk> {
        guard let engine = OcoreaiEngine.shared.activeEnginePool else {
            throw DirectInferenceError.engineNotReady
        }
        guard let messageBuilder = OcoreaiEngine.shared.activeMessageBuilder else {
            throw DirectInferenceError.messageBuilderNotReady
        }
        guard let scheduler = OcoreaiEngine.shared.activeScheduler else {
            throw DirectInferenceError.schedulerNotReady
        }

        // Safety check: filter harmful input before scheduling
        if let contentGuard = OcoreaiEngine.shared.activeContentGuard {
            let messageText = request.messages.map { $0.textContent() }.joined(separator: " ")
            let result = await contentGuard.checkInput(messageText)
            if result.isBlocked {
                throw DirectInferenceError.contentBlocked(
                    result.rejectionReason ?? "Content safety violation")
            }
        }

        return AsyncStream(DirectChatChunk.self) { continuation in
            Task {
                do {
                    try await self.doStreamInference(
                        request: request,
                        enginePool: engine,
                        scheduler: scheduler,
                        messageBuilder: messageBuilder,
                        continuation: continuation,
                    )
                } catch {
                    // FIX: emit a terminal chunk so the caller knows the stream ended.
                    // Without this, the caller's for-await exits cleanly but responseText
                    // is never persisted (isComplete was never true).
                    // D1 fix: sanitize error message. Strip MLX/Metal internals before UI
                    let msg = DirectInferenceClient.sanitizeEngineError(error.localizedDescription)
                    continuation.yield(
                        .init(
                            text: "",
                            isComplete: true,
                            stopReason: "error",
                            outputTokens: 0,
                            error: msg,
                        ))
                    continuation.finish()
                }
            }
        }
    }

    /// Non-streaming inference. Returns complete result.
    func complete(request: InferenceRequest) async throws -> DirectInferenceResult {
        guard let engine = OcoreaiEngine.shared.activeEnginePool else {
            throw DirectInferenceError.engineNotReady
        }
        guard let messageBuilder = OcoreaiEngine.shared.activeMessageBuilder else {
            throw DirectInferenceError.messageBuilderNotReady
        }
        guard let scheduler = OcoreaiEngine.shared.activeScheduler else {
            throw DirectInferenceError.schedulerNotReady
        }

        return try await doCompleteInference(
            request: request,
            enginePool: engine,
            scheduler: scheduler,
            messageBuilder: messageBuilder,
        )
    }
}

// MARK: - Streaming Implementation

extension DirectInferenceClient {
    private func doStreamInference(
        request: InferenceRequest,
        enginePool: EnginePool,
        scheduler: SchedulerActor,
        messageBuilder: MessageBuilder,
        continuation: AsyncStream<DirectChatChunk>.Continuation,
    ) async throws {
        // Phase 1: Build message context
        let context = MessageBuilderContext(
            modelId: request.modelId,
            rawMessages: request.messages,
            userSystemPrompt: request.systemPrompt,
            tools: request.tools,
            sessionId: request.sessionId ?? _sessionlessKey,
            // Fast Path is the same operator's setting as the wire lanes: one seat, both faces.
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            // This lane IS this server's agent (the GUI, and ACP over it), so it carries the
            // workspace chain the wire lanes no longer do: the person at the box chose the
            // directory, and relative paths anchor there (`WorkspaceContext` 10-22 measurement).
            workspaceContextEnabled: true,
        )
        let fullMessages = try await messageBuilder.buildMessages(context: context)

        // Enforce per-model context window cap (omlx max_context_window parity).
        // Wire-path semantics (ChatHandler Phase 3.5): compact FIRST (LLM-free,
        // Pre/PostCompact hooks honored), the identical 400 wall only if the
        // compacted transcript still exceeds the cap. The Fast Path must never
        // be a bare 400 backstop. The same prompt must survive over HTTP.
        // Cap = EFFECTIVE window (human override → model-declared → unknown), so a
        // model that declares its own window budgets without any manual configuration
        // Parity with the wire path, which resolves the same way.
        let contextCap = await enginePool.effectiveContextWindow(modelId: request.modelId)
            .tokens
        let capResult = try await enforceContextWindow(
            cap: contextCap,
            messages: fullMessages,
            hookRunner: enginePool.toolRegistry?.hookRunner,
            sessionId: request.sessionId
        )
        let workingMessages = capResult.messages
        let compactedRemoved = capResult.removedCount

        // Phase 2: Submit to scheduler + dispatch (streaming)
        let schedulingRequest = SchedulingRequest(
            id: "req-\(UUID().uuidString.prefix(8))",
            priority: .chat,
            modelId: request.modelId,
            prompt: request.messages.first?.textContent() ?? "",
            tokenBudget: request.maxTokens ?? 4096,
        )
        do {
            _ = try await scheduler.submitAndDispatch(schedulingRequest)
        } catch let e as SchedulerError {
            await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
            switch e {
            case .admissionRefused:
                throw AppError.engineUnavailable
            case .oomRefused(let used, let budget):
                throw AppError.memoryExhausted(usedGB: used, budgetGB: budget)
            case .queueFull:
                throw AppError.poolExhausted(0)
            default:
                throw AppError.engineUnavailable
            }
        }

        // Phase 3: Acquire engine handle
        let handle: EngineHandle
        do {
            handle = try await enginePool.acquire(model: request.modelId)
        } catch let e as AppError {
            await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
            throw e
        } catch {
            await scheduler.fail(schedulingRequest.id, with: error.localizedDescription)
            throw AppError.engineUnavailable
        }
        // 1. Release handle. Fire-and-forget is intentional: the inference stream
        //    already exited, so we only need handle.release() to decref, not to block
        //    on the finalizer. Placing it in a Task avoids holding the actor mailbox
        //    while the stream unwinds.
        defer {
            Task {
                await handle.release()
            }
        }

        // 2. Release the scheduler reservation when this scope exits. Fire-and-forget
        //    on purpose: a defer cannot await, and the unwind must not hold the actor
        //    mailbox. It is NOT cleared "immediately" — a submit racing right behind
        //    may briefly see the old reservation, which is conservative (it can
        //    refuse, never over-admit) and self-heals once the task runs.
        defer {
            Task {
                await scheduler.complete(schedulingRequest.id)
            }
        }

        // Phase 4: Build sampling config
        let runtimeDefaults = await enginePool.getSamplingConfig(modelId: request.modelId)
        let effectiveTemp = request.temperature ?? Double(runtimeDefaults.temperature)
        let effectiveTopP = request.topP ?? Double(runtimeDefaults.topP ?? 1.0)
        let effectiveTopK = request.topK ?? runtimeDefaults.topK
        let effectiveMaxTokens = request.maxTokens ?? runtimeDefaults.maxTokens

        let sampling = SamplingConfiguration(
            temperature: effectiveTemp,
            topP: effectiveTopP,
            topK: effectiveTopK,
            stopSequences: request.stopSequences,
        )
        .fastPathDefaults(runtimeDefaults)
        .normalized()

        let toolRouting = InferenceOptions.toolRouting(from: request.tools)
        // The GUI cannot express a demand, so this face must not install a calls-only
        // grammar: keying it off `tools` presence made every plain message resolve into
        // a tool call. One rule, one home, `shouldConstrainOutput`, shared with the
        // wire path (see `ChatHandler`).
        let constrainOutput = shouldConstrainOutput(
            declaredTools: request.tools,
            responseFormat: nil,
            toolChoice: nil)
        let inferenceOpts = InferenceOptions(
            maxTokens: effectiveMaxTokens,
            includeLogits: false,
            useGuidedGeneration: constrainOutput,
            grammarSchema: constrainOutput
                ? request.tools.flatMap { buildGrammarSchema(from: $0) }
                : nil,
            hasNativeTools: toolRouting.hasNativeTools,
            enableReasoning: request.reasoning,
            reasoningLevel: request.reasoningLevel,
            reasoningEffort: request.reasoningEffort,
            declaredToolNames: toolRouting.declaredToolNames,
            declaredToolSpecsJSON: toolRouting.declaredToolSpecsJSON,
            midTurnSteer: request.midTurnSteer,
        )

        // Phase 5: Dispatch inference
        await handle.markActive()

        // Emit preparing phase so UI shows "preparing model" instead of a blank spinner
        continuation.yield(.init(text: nil, isComplete: false, phase: .preparing))

        // Compaction visibility (codex #42319 "live compaction status"): the wall
        // above auto-compacted the transcript to fit the per-model window. Emit a
        // structured note so the UI surfaces it (transcript part on the assistant
        // message). The user's context WAS pruned; they deserve to see it.
        if compactedRemoved > 0 {
            continuation.yield(
                .init(
                    text: nil, isComplete: false,
                    metadata: .compactionNote(removedCount: compactedRemoved)))
        }

        // Pass cancellation token to propagate UI cancel signal to the inference layer
        let cancellation = request.cancellation ?? .none

        let tokenStream = handle.generateFromMessages(
            messages: workingMessages,
            sampling: sampling,
            options: inferenceOpts,
            conversationId: request.sessionId,
            cancellation: cancellation,
        )

        // Use the token count from .done event. Per-event counting is wrong
        // because a single .text event can contain multiple tokens.
        var outputTokens: Int? = nil
        var accumulatedText = ""
        var finishReason: String? = nil

        // Real-time metrics tracking, so the UI can show TTFT during streaming.
        //
        // IMPORTANT (fix: real tok/s): the MLX backend emits `.text` chunks where a
        // single chunk may encode one-or-more tokens, so chunk count is NOT a token
        // count. We therefore do NOT estimate tok/s from chunk count (that produced a
        // fake, systematically-inflated speed). Instead we surface the REAL TTFT as
        // soon as the first chunk arrives, and only compute the accurate tok/s once
        // the stream completes. Using the genuine `outputTokens` from the `.done`
        // event (actualTokenCount ?? metrics.generatedTokenCount from MLXLMCommon).
        var firstChunkTime: ContinuousClock.Instant?
        let streamStartTime = ContinuousClock.now

        // Streaming output safety guard
        let streamGuard = OcoreaiEngine.shared.activeContentGuard

        // Capture prompt throughput from engine layer. Populated when .info fires
        var enginePromptTokPerSec: Double?
        var engineTokPerSec: Double?
        // GAP-3/4: capture reasoning token count + MTP telemetry from .done
        var capturedReasoningTokenCount: Int?
        var capturedProposedDraftTokens: Int?
        var capturedAcceptedDraftTokens: Int?
        var capturedPassthroughReason: String?
        // GAP-4: track incomplete/budget-truncated signal
        var capturedTruncatedByBudget = false
        // The post-stream quality signal calibrates the thinking budget, so it has to count what
        // this stream actually did: tool calls were forwarded to the UI but never counted, and the
        // signal claimed zero tool calls on turns that had run several.
        var toolCallCount = 0
        // Phase tracking: emit .generating once on the first content delta
        var didEmitGeneratingPhase = false

        func currentMetrics() -> (ttftMs: Double?, tokPerSec: Double?, promptTokPerSec: Double?) {
            guard let ttft = firstChunkTime else { return (nil, nil, nil) }
            // TTFT: duration from stream start to first chunk (genuine prefill/init time)
            let ttftDuration = streamStartTime.duration(to: ttft)
            let ttftMs =
                Double(ttftDuration.components.seconds) * 1000
                + Double(ttftDuration.components.attoseconds) / 1e15
            // tok/s is intentionally nil during streaming. See note above. The UI
            // shows only TTFT until the accurate final tok/s is yielded at completion.
            return (ttftMs, nil, nil)
        }

        do {
            for try await event in tokenStream {
                switch event.kind {
                case .token:
                    // Individual token events. Text will arrive in .text events
                    break
                case .prefillProgress(let processed, let total):
                    // Prefill progress. Emit to UI so long-context prefill
                    // shows progress instead of a blank spinner.
                    continuation.yield(
                        .init(
                            text: nil,
                            isComplete: false,
                            phase: .prefilling(processed: processed, total: total)
                        ))
                case .text(let text):
                    // Safety check: filter harmful output
                    if let contentGuard = streamGuard {
                        let checkResult = await contentGuard.checkOutput(text)
                        if !checkResult.passed {
                            continuation.yield(
                                .init(
                                    text:
                                        "[Safety Filter: \(checkResult.rejectionReason ?? "Content safety violation")]",
                                    isComplete: true))
                            continuation.finish()
                            return
                        }
                    }
                    // TTFT: record on first text chunk
                    if firstChunkTime == nil {
                        firstChunkTime = ContinuousClock.now
                    }
                    accumulatedText += text
                    // Streaming metrics: report the REAL TTFT only (tokPerSec stays nil
                    // until completion. See note on currentMetrics()).
                    let (ttftMs, _, _) = currentMetrics()
                    // Emit phase on first content delta so UI transitions from prefill → generating
                    let generatingPhase: DirectChatChunk.InferencePhase? =
                        (didEmitGeneratingPhase ? nil : { .generating }())
                    if generatingPhase != nil { didEmitGeneratingPhase = true }
                    continuation.yield(
                        .init(
                            text: text, isComplete: false, ttftMs: ttftMs, tokPerSec: nil,
                            phase: generatingPhase))
                case .reasoning(let reasoningText):
                    // Reasoning chunk from ReasoningEventEmitter. Emit as reasoning content delta
                    if firstChunkTime == nil {
                        firstChunkTime = ContinuousClock.now
                    }
                    accumulatedText += reasoningText
                    let reasoningPhase: DirectChatChunk.InferencePhase? =
                        (didEmitGeneratingPhase ? nil : { .generating }())
                    if reasoningPhase != nil { didEmitGeneratingPhase = true }
                    continuation.yield(
                        .init(
                            isComplete: false, reasoningContent: reasoningText,
                            phase: reasoningPhase))
                case .done(
                    let reason, let tokenCount, _, let tokPS, let ptokPs,
                    let reasoningTC, _, let proposed, let accepted, let passthrough):
                    finishReason = stopReasonToString(reason) ?? "stop"
                    // Use actual token count from upstream .info/.done. Per-event
                    // counting would severely underestimate when .text spans multiple tokens
                    outputTokens = tokenCount ?? 0
                    // Capture BOTH throughput metrics from engine layer (upstream GenerateCompletionInfo)
                    engineTokPerSec = tokPS
                    enginePromptTokPerSec = ptokPs
                    // GAP-3: capture reasoning token count for UI
                    capturedReasoningTokenCount = reasoningTC
                    // GAP-2: capture MTP speculative decoding telemetry
                    capturedProposedDraftTokens = proposed
                    capturedAcceptedDraftTokens = accepted
                    capturedPassthroughReason = passthrough
                case .error(let errorMsg):
                    continuation.finish()
                    throw AppError.generationError(errorMsg)
                case .toolCall(let tc):
                    toolCallCount += 1
                    // Forward tool call events to UI so tool-use progress is visible
                    // Emit both the structured metadata (for transcript injection)
                    // and the phase signal (for live tool-executing indicator)
                    continuation.yield(
                        .init(
                            text: nil,
                            isComplete: false,
                            metadata: .toolCall(
                                .init(
                                    id: tc.id,
                                    name: tc.function.name,
                                    arguments: tc.function.arguments.isEmpty
                                        ? nil : tc.function.arguments,
                                    resultSummary: nil,
                                    durationMs: nil
                                )),
                            phase: .toolExecuting(name: tc.function.name)
                        ))
                case .toolResult(let tr):
                    // Tool finished. Forward the truthful outcome (result +
                    // measured duration + failure) so the UI upgrades the
                    // in-flight card in place instead of showing "…/0 ms" forever.
                    continuation.yield(
                        .init(text: nil, isComplete: false, metadata: .toolResult(tr)))
                case .guidedGenDiagnostic(
                    grammarTerminated: _,
                    incompleteOutput: true
                ):
                    // GAP-4: capture incomplete/budget-truncated signal for UI
                    capturedTruncatedByBudget = true
                case .guidedGenDiagnostic:
                    break
                case .incompleteOutput(let incomplete):
                    // GAP-4: .incompleteOutput(Bool) is dead (never emitted by Engine)
                    // but if it fires, treat same as guidedGenDiagnostic
                    if incomplete {
                        capturedTruncatedByBudget = true
                    }
                case .channel(let ch):
                    // P0: yield compute channel so ChatViewModel/UI know which accelerator
                    // (GPU/ANE/CPU) handled the request.
                    continuation.yield(.init(text: "", isComplete: false, channel: ch))
                }
            }
        }

        // Send final chunk with metrics from upstream GenerateCompletionInfo.
        // tokPerSec comes directly from .info.tokensPerSecond. Generation-phase
        // measurement (generationTokenCount / generateTime), not the previously
        // inaccurate total-stream estimate (outputTokens / totalElapsed).
        let finalTtftMs = firstChunkTime.map { ft -> Double in
            let d = streamStartTime.duration(to: ft)
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }
        // GAP-1/2/3/4 fix
        let mpt =
            (capturedProposedDraftTokens != nil || capturedAcceptedDraftTokens != nil
                || capturedPassthroughReason != nil)
            ? DirectChatChunk.MTPMetrics(
                proposedDraftTokens: capturedProposedDraftTokens,
                acceptedDraftTokens: capturedAcceptedDraftTokens,
                passthroughReason: capturedPassthroughReason
            )
            : nil
        continuation.yield(
            .init(
                text: "",
                isComplete: true,
                stopReason: finishReason ?? "stop",
                outputTokens: outputTokens,
                ttftMs: finalTtftMs,
                tokPerSec: engineTokPerSec,
                promptTokPerSec: enginePromptTokPerSec,
                truncatedByBudget: capturedTruncatedByBudget ? true : nil,
                reasoningTokenCount: capturedReasoningTokenCount,
                mptMetrics: mpt
            ))
        // Post-stream quality signal → ThinkingBudget calibration loop.
        // Fire-and-forget: failures silently ignored to avoid blocking stream end.
        if let budget = OcoreaiEngine.shared.activeThinkingBudget {
            let outputLen: Double
            if let tokens = outputTokens, tokens > 0 {
                outputLen = min(1.0, Double(tokens) / Double(effectiveMaxTokens ?? 4096))
            } else {
                outputLen = 0.0
            }
            let qualityInput = ThinkingQualityInput(
                complexity: 0.5,  // Desktop UI has no upstream ComplexityAnalyzer
                outputLength: outputLen,
                iterationCount: 1,
                toolCallCount: toolCallCount,
                finishReason: finishReason ?? "stop"
            )
            _ = await ThinkingTelemetry.signal(
                input: qualityInput,
                sessionId: request.sessionId ?? _sessionlessKey,
                budget: budget
            )
        }
        continuation.finish()
    }
}

// MARK: - Non-Streaming Implementation (with Agent Loop)

extension DirectInferenceClient {
    private func doCompleteInference(
        request: InferenceRequest,
        enginePool: EnginePool,
        scheduler: SchedulerActor,
        messageBuilder: MessageBuilder,
    ) async throws -> DirectInferenceResult {
        // Phase 1: Build message context
        let context = MessageBuilderContext(
            modelId: request.modelId,
            rawMessages: request.messages,
            userSystemPrompt: request.systemPrompt,
            tools: request.tools,
            sessionId: request.sessionId ?? _sessionlessKey,
            // Fast Path is the same operator's setting as the wire lanes: one seat, both faces.
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            // This lane IS this server's agent (the GUI, and ACP over it), so it carries the
            // workspace chain the wire lanes no longer do: the person at the box chose the
            // directory, and relative paths anchor there (`WorkspaceContext` 10-22 measurement).
            workspaceContextEnabled: true,
        )
        let fullMessages = try await messageBuilder.buildMessages(context: context)

        // Enforce per-model context window cap. Same compact-first wire
        // semantics as the stream path (parity: no behavioral branch between
        // the two Fast Path routes).
        // Cap = EFFECTIVE window (human override → model-declared → unknown), the
        // same resolution the wire path and the streaming route use, so a model that
        // declares its own window budgets on both Fast Path routes unconfigured.
        let contextCap = await enginePool.effectiveContextWindow(modelId: request.modelId)
            .tokens
        let capResult = try await enforceContextWindow(
            cap: contextCap,
            messages: fullMessages,
            hookRunner: enginePool.toolRegistry?.hookRunner,
            sessionId: request.sessionId
        )

        // Phase 2: Submit to scheduler + dispatch (non-streaming)
        let schedulingRequest = SchedulingRequest(
            id: "req-\(UUID().uuidString.prefix(8))",
            priority: .chat,
            modelId: request.modelId,
            prompt: request.messages.first?.textContent() ?? "",
            tokenBudget: request.maxTokens ?? 4096,
        )
        do {
            _ = try await scheduler.submitAndDispatch(schedulingRequest)
        } catch let e as SchedulerError {
            await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
            switch e {
            case .admissionRefused:
                throw AppError.engineUnavailable
            case .oomRefused(let used, let budget):
                throw AppError.memoryExhausted(usedGB: used, budgetGB: budget)
            case .queueFull:
                throw AppError.poolExhausted(0)
            default:
                throw AppError.engineUnavailable
            }
        }

        // Phase 3: Acquire engine
        let handle: EngineHandle
        do {
            handle = try await enginePool.acquire(model: request.modelId)
        } catch let e as AppError {
            await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
            throw e
        } catch {
            await scheduler.fail(schedulingRequest.id, with: error.localizedDescription)
            throw AppError.engineUnavailable
        }
        // 1. Release handle. Fire-and-forget is intentional: the inference stream
        //    already exited, so we only need handle.release() to decref, not to block
        //    on the finalizer. Placing it in a Task avoids holding the actor mailbox
        //    while the stream unwinds.
        defer {
            Task {
                await handle.release()
            }
        }

        // 2. Release the scheduler reservation when this scope exits. Fire-and-forget
        //    on purpose: a defer cannot await, and the unwind must not hold the actor
        //    mailbox. It is NOT cleared "immediately" — a submit racing right behind
        //    may briefly see the old reservation, which is conservative (it can
        //    refuse, never over-admit) and self-heals once the task runs.
        defer {
            Task {
                await scheduler.complete(schedulingRequest.id)
            }
        }

        // Phase 4: Sampling config
        let runtimeDefaults = await enginePool.getSamplingConfig(modelId: request.modelId)
        let effectiveTemp = request.temperature ?? Double(runtimeDefaults.temperature)
        let effectiveTopP = request.topP ?? Double(runtimeDefaults.topP ?? 1.0)
        let effectiveTopK = request.topK ?? runtimeDefaults.topK
        let effectiveMaxTokens = request.maxTokens ?? runtimeDefaults.maxTokens

        let samplingConfig = SamplingConfiguration(
            temperature: effectiveTemp,
            topP: effectiveTopP,
            topK: effectiveTopK,
            stopSequences: request.stopSequences,
        )
        .fastPathDefaults(runtimeDefaults)
        .normalized()

        let toolRouting = InferenceOptions.toolRouting(from: request.tools)
        // See the stream path: constraining follows a demand, not a declaration.
        let constrainOutput = shouldConstrainOutput(
            declaredTools: request.tools,
            responseFormat: nil,
            toolChoice: nil)
        let infOpts = InferenceOptions(
            maxTokens: effectiveMaxTokens,
            includeLogits: false,
            useGuidedGeneration: constrainOutput,
            grammarSchema: constrainOutput
                ? request.tools.flatMap { buildGrammarSchema(from: $0) }
                : nil,
            hasNativeTools: toolRouting.hasNativeTools,
            enableReasoning: request.reasoning,
            reasoningLevel: request.reasoningLevel,
            reasoningEffort: request.reasoningEffort,
            declaredToolNames: toolRouting.declaredToolNames,
            declaredToolSpecsJSON: toolRouting.declaredToolSpecsJSON,
            midTurnSteer: request.midTurnSteer,
        )

        // Phase 5: Dispatch inference. Direct stream via generateFromMessages
        /// ChatSession owns tool execution internally (toolDispatch closure).
        /// AgentLoop is no longer used. It served only as a wrapper that duplicated
        /// ChatSession's built-in tool loop and swallowed streaming output.
        await handle.markActive()

        let tokenStream = handle.generateFromMessages(
            messages: capResult.messages,
            sampling: samplingConfig,
            options: infOpts,
            conversationId: request.sessionId,
        )

        var accumulatedText = ""
        var outputTok = 0
        var collectedToolCallParts: [ToolCallPart]? = nil
        var reasoningContent = ""

        for try await event in tokenStream {
            switch event.kind {
            case .token:
                outputTok += 1
            case .prefillProgress:
                // Prefill progress. Silent in direct client.
                break
            case .text(let text):
                outputTok += 1
                accumulatedText += text
            case .done(_, let tokenCount, _, _, _, _, _, _, _, _):
                if let tokenCount {
                    outputTok = tokenCount
                }
            case .error(let msg):
                throw AppError.generationError(msg)
            case .toolCall(let tc):
                // Collect tool call info for UI display with meaningful summary
                collectedToolCallParts = collectedToolCallParts ?? []
                let summary =
                    tc.function.arguments.isEmpty
                    ? "\(tc.function.name)(no args)"
                    : String(tc.function.arguments.prefix(60))
                        + (tc.function.arguments.count > 60 ? "…" : "")
                collectedToolCallParts?.append(
                    ToolCallPart(
                        callId: tc.id,
                        name: tc.function.name,
                        resultSummary: summary,
                        durationMs: 0
                    ))
            case .toolResult(let tr):
                // Tool finished. Upgrade the matching in-flight part with the
                // truthful result + measured duration (or failure) so the
                // non-streaming transcript is never stuck at "…/0 ms".
                collectedToolCallParts = collectedToolCallParts ?? []
                if let idx = collectedToolCallParts?.lastIndex(where: { $0.name == tr.name }) {
                    let inFlight = collectedToolCallParts![idx]
                    collectedToolCallParts![idx] = ToolCallPart(
                        callId: inFlight.callId,
                        name: tr.name,
                        arguments: inFlight.arguments,
                        resultSummary: tr.resultSummary,
                        durationMs: tr.durationMs
                    )
                }
            case .reasoning(let r):
                outputTok += 1
                reasoningContent += r
            case .guidedGenDiagnostic, .incompleteOutput, .channel:
                // Diagnostic/channel events. Informational, no content to accumulate
                break
            }
        }

        return DirectInferenceResult(
            content: accumulatedText,
            stopReason: "stop",
            outputTokens: outputTok,
            toolCallParts: collectedToolCallParts
        )
    }
}

// MARK: - Chunk Types

/// Intermediate chunk emitted by the streaming inference loop.
///
/// The `text` field carries streaming text deltas for real-time display.
/// The optional `metadata` field carries structured event data (tool calls,
/// reasoning start/end) from the agent loop. When metadata is present,
/// ChatViewModel accumulates structured parts alongside the flat text.
struct DirectChatChunk {
    /// Text delta content
    let text: String?
    /// Reasoning/thinking content delta (separate from text for proper UI rendering)
    let reasoningContent: String?
    let isComplete: Bool
    let stopReason: String?
    let outputTokens: Int?
    /// Human-readable error description from the inference layer.
    /// When non-nil, `stopReason` is `"error"` and the UI should surface this message.
    let error: String?
    /// Per-request metrics: time to first token (ms). Nil until first chunk arrives.
    let ttftMs: Double?
    /// Estimated tokens/second generation rate. Updated per chunk as more data arrives.
    let tokPerSec: Double?
    /// Prompt processing throughput (tokens per second). Available on stream completion.
    let promptTokPerSec: Double?
    /// Structured metadata for agent loop events (optional).
    /// When present, the client should accumulate these into a structured ChatMessage.
    let metadata: DirectChunkMetadata?

    /// True when the response was truncated by reasoning budget exhaustion
    /// (model ended mid-thought before closing </thinking>).
    /// Surfaces .guidedGenDiagnostic(incompleteOutput:) from Engine layer.
    let truncatedByBudget: Bool?

    /// Number of reasoning tokens consumed (separate from outputTokens).
    /// Sourced from .done(reasoningTokenCount:). Nil for non-reasoning models.
    let reasoningTokenCount: Int?

    /// MTP speculative decoding telemetry. Nil when MTP not active.
    let mptMetrics: MTPMetrics?

    /// Inference phase for UI progress indication.
    /// Emitted to surface prefill/loading/generating/tool_executing states
    /// so the UI can show contextual progress instead of a generic spinner.
    let phase: InferencePhase?

    /// Compute channel that produced this response.
    /// Emitted as the first non-diagnostic event so ChatViewModel knows
    /// which accelerator handled the request before text arrives.
    let channel: ComputeChannel?

    /// Inference phase enumeration. Mirrors InferenceEvent.Kind phases
    /// that matter to the end user.
    public enum InferencePhase: Codable, Sendable {
        /// Model warming up. Loading weights, warming caches.
        case preparing
        /// Prefilling context / KV cache.
        case prefilling(processed: Int, total: Int?)
        /// Token-by-token generation is active.
        case generating
        /// Tool(s) executing mid-stream.
        case toolExecuting(name: String)
    }

    /// Metadata for structured inference events beyond plain text deltas.
    enum DirectChunkMetadata: Codable {
        case toolCall(ToolCallMeta)
        /// A dispatched tool finished. Carries truthful outcome + measured
        /// duration (see `InferenceEvent.Kind.toolResult`). ChatViewModel upgrades
        /// the matching in-flight tool card in place.
        case toolResult(ToolResultMeta)
        case reasoningStart
        case reasoningEnd
        /// Context was auto-compacted to fit the per-model window before this
        /// turn. Carry the removed count so the UI can show a "已压缩" badge.
        case compactionNote(removedCount: Int)
    }

    /// Compact tool call metadata emitted during agent loop iterations.
    struct ToolCallMeta: Codable {
        let id: String
        let name: String
        let arguments: String?
        let resultSummary: String?
        let durationMs: Double?
    }

    /// MTP speculative decoding telemetry.
    struct MTPMetrics: Codable {
        let proposedDraftTokens: Int?
        let acceptedDraftTokens: Int?
        let passthroughReason: String?
    }

    init(
        text: String? = nil,
        isComplete: Bool,
        reasoningContent: String? = nil,
        stopReason: String? = nil,
        outputTokens: Int? = nil,
        error: String? = nil,
        ttftMs: Double? = nil,
        tokPerSec: Double? = nil,
        promptTokPerSec: Double? = nil,
        metadata: DirectChunkMetadata? = nil,
        truncatedByBudget: Bool? = nil,
        reasoningTokenCount: Int? = nil,
        mptMetrics: MTPMetrics? = nil,
        phase: InferencePhase? = nil,
        channel: ComputeChannel? = nil
    ) {
        self.text = text
        self.isComplete = isComplete
        self.reasoningContent = reasoningContent
        self.stopReason = stopReason
        self.outputTokens = outputTokens
        self.error = error
        self.ttftMs = ttftMs
        self.tokPerSec = tokPerSec
        self.promptTokPerSec = promptTokPerSec
        self.metadata = metadata
        self.truncatedByBudget = truncatedByBudget
        self.reasoningTokenCount = reasoningTokenCount
        self.mptMetrics = mptMetrics
        self.phase = phase
        self.channel = channel
    }
}

struct DirectInferenceResult {
    let content: String
    let stopReason: String
    let outputTokens: Int
    /// Aggregated tool call parts from agent loop iterations.
    /// Populated when this pass emitted tool calls. The multi-iteration coordinator is gone (its
    /// runner was removed as a duplicate of the engine's loop), so one pass collects once here.
    let toolCallParts: [ToolCallPart]?

    init(
        content: String,
        stopReason: String,
        outputTokens: Int,
        toolCallParts: [ToolCallPart]? = nil
    ) {
        self.content = content
        self.stopReason = stopReason
        self.outputTokens = outputTokens
        self.toolCallParts = toolCallParts
    }
}

// MARK: - Errors

enum DirectInferenceError: Error, LocalizedError {
    case engineNotReady
    case schedulerNotReady
    case messageBuilderNotReady
    case contentBlocked(String)

    var errorDescription: String? {
        switch self {
        case .engineNotReady: "Inference engine not yet ready"
        case .schedulerNotReady: "Scheduler not yet ready"
        case .messageBuilderNotReady: "Message builder not ready"
        case .contentBlocked(let reason): "Content blocked: \(reason)"
        }
    }
}
