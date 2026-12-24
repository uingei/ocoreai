// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// completions_handler.swift. OpenAI-compatible text completion handler
///
/// Thin handler over the shared inference pipeline (POST /v1/completions).
/// Reuses the SAME stages as ``chatCompletionsHandler`` (model resolve, content
/// guard, prompt-injection, scheduler admission, engine acquire, 3-layer sampling
/// fallback, stream/non-stream dispatch) MINUS chat-specific machinery (tools,
/// message-builder system prompt, persistence, self-correction).
///
/// Prompt semantics (A1 / P1): each prompt is wrapped as a single user message
/// and generated through ``handle/generateFromMessages(_:sampling:options:conversationId:cancellation:)``,
/// the exact same pipeline the green chat endpoint already uses. That is the
/// "thin handler reusing the pipeline" path (don't reinvent the wheel). The true raw-text /
/// no-chat-template MLX entry (vllm /v1/completions semantics;
/// mlx-swift-lm `UserInput(.text)`) is the post-monolith-split batch. It
/// touches the 1,857-line `runInferenceBody`, which is deliberately NOT modified
/// here.
///
/// P1 boundary (documented, no expansion):
/// - `n > 1`: accepted, generated sequentially (one pass per choice).
/// - `logprobs`: the true value is A2. coreai-models loglikelihood; answered by that path
///   where it exists, and 501 `logitsUnsupported` where it does not.
/// - `echo` / `suffix` / `logprob_token_ids` / `include_stop_str_in_output` / `min_tokens` /
///   `skip_special_tokens: false` / `best_of != 1` / `logit_bias`: **refused by name**
///   (`CompletionRequest/unkeptPromise()`); the spec's token-id `prompt` shapes get their own
///   400 (`tokenIDPromptError()`), because they arrive as an empty text list and the
///   empty-prompt message would name the wrong fact.
///   checked here rather than deep in generation because a request this box cannot satisfy
///   should not reserve the resources to answer something else. They used to be "decoded for
///   wire parity, no-op", which measured as six different bodies producing one identical 200.
///
/// - **Thinking stays out of `text`.** `text_completion` has no reasoning field (vllm's choice
///   object is text/index/logprobs/finish_reason), so a turn whose engine separates the two
///   channels publishes the answer only, and both lanes drop the thought identically. A client
///   that wants it asks `/v1/chat/completions` (`reasoning_content`) or `/v1/messages`
///   (`thinking`), each of which has a field for it.
///
/// Wire shape (source: vllm `completion/protocol.py` 345-610 @ cdefd9d4):
/// `object="text_completion"`, `id="cmpl-*"`, `choices[].text`, `finish_reason`,
/// `usage`. Streaming = SSE `data: {CompletionChunk}` … `data: [DONE]`.

import Foundation
import HTTPTypes
import Hummingbird
import Logging

// MARK: - Top-level handler

/// Handle `POST /v1/completions` (text completion, stream or non-stream).
///
/// - Parameters:
///   - request: Decoded ``CompletionRequest``
///   - enginePool: Engine pool for concurrent inference
///   - scheduler: OOM-guard + priority admission
///   - metrics: Shared Prometheus metrics registry
///   - logger: Observability logger
/// - Returns: SSE ``Response`` (stream) or JSON ``Response`` (non-stream)
func completionsHandler(
    request: CompletionRequest,
    enginePool: EnginePool,
    scheduler: SchedulerActor,
    metrics: MetricsRegistry,
    logger: Logger,
    /// The request's disconnect-bound cancellation token (see ``chatCompletionsHandler``).
    cancellation: InferenceCancellation = .none,
) async throws -> Response {
    /// Numeric domain gate, first line. The completions sibling of the ones in
    /// ``chatCompletionsHandler`` and ``anthropicMessagesHandler``. `max_tokens` becomes
    /// ``SchedulingRequest/tokenBudget`` below, and a negative there used to trap the
    /// scheduler and take the process with it (measured 10-17).
    if let error = request.numericDomainError() {
        throw error
    }

    /// A token-id `prompt` is one of the spec's shapes that nothing here can serve, and it
    /// arrives as an empty text list, so this must answer before the empty-prompt 400 or the
    /// refusal would quote "must be a non-empty string" about a prompt that was not empty.
    if let error = request.tokenIDPromptError() {
        throw error
    }

    /// Normalize prompts; reject empty / all-blank.
    let prompts = request.prompt.filter {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard !prompts.isEmpty else {
        throw AppError.invalidRequest(
            "Prompt must be a non-empty string or a non-empty array of strings.")
    }
    let n = max(1, request.n)

    /// Resolve model (per-model default, else 400. Parity with chat).
    let fallbackModel = await enginePool.defaultModelId()
    guard let modelId = resolveModel(requested: request.model, defaultModelId: fallbackModel) else {
        throw AppError.invalidRequest(
            "Missing 'model' field and no default model is configured. "
                + "Set a default via PATCH /v1/models/:model/sampling with {\"default_model\": true}."
        )
    }

    /// Capability gate at the same seat as the chat and messages faces: this route reaches
    /// the same engine, so a listed embedder must not hang loading a non-generating container.
    if let refusal = EmbeddingService.generationRefusal(
        modelId: modelId, usedEndpoint: "/v1/completions")
    {
        throw refusal
    }

    /// Content-safety input guard (parity with chat).
    if let contentGuard = await OcoreaiEngine.shared.activeContentGuard {
        let text = prompts.joined(separator: " ")
        let result = await contentGuard.checkInput(text)
        if result.isBlocked {
            throw result.appError
        }
    }

    /// Prompt-injection detection (parity with chat).
    if AuthConfig.default.promptInjectionEnabled {
        let msgs = prompts.map { Message(role: "user", content: $0) }
        if AuthConfig.detectPromptInjection(
            in: msgs, patterns: AuthConfig.defaultPromptInjectionRegexes)
        {
            throw AppError.promptInjectionDetected
        }
    }

    /// A2 loglikelihood, `logprobs` requests score per-token log probabilities
    /// (coreai-models CompletionHandler contract) rather than generate.
    /// `#if canImport(CoreAI)` guards the engine-side path: outside CoreAI the
    /// wire still accepts the field (parity) and 501s via `AppError.logitsUnsupported`.
    if request.logprobs != nil {
        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *) {
            return try await completionsLoglikelihood(
                enginePool: enginePool,
                prompts: prompts,
                request: request,
                modelId: modelId,
                logger: logger,
            )
        }
        throw AppError.logitsUnsupported
        #else
        throw AppError.logitsUnsupported
        #endif
    }

    /// A parameter whose promise this route cannot keep is refused with the field named, at the
    /// seat where `logprobs` was just decided, so an `echo` the CoreAI scoring path *can* serve
    /// has already returned, and this only refuses what nothing reads.
    if let refusal = request.unkeptPromise() {
        logger.warning(
            "Completions parameter refused: this route does not implement it",
            metadata: ["error_code": .string("parameter_not_implemented")])
        throw refusal
    }

    /// Scheduler admission (parallelism + OOM gate).
    let schedulingRequest = SchedulingRequest(
        id: "req-\(UUID().uuidString.prefix(8))",
        priority: .chat,
        modelId: modelId,
        prompt: prompts.first ?? "",
        tokenBudget: request.maxTokens ?? 4096,
    )
    do {
        _ = try await scheduler.submitAndDispatch(schedulingRequest)
    } catch let e as SchedulerError {
        await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
        // Every face answers an admission refusal with the same words: the `default` here used to
        // flatten an OOM refusal to "Engine unavailable", so /v1/completions hid the memory
        // snapshot that /v1/chat/completions, /v1/responses and /v1/messages all reported.
        switch e {
        case .queueFull(let capacity):
            throw AppError.queueFull(capacity: capacity)
        case .oomRefused(let used, let budget):
            throw AppError.memoryExhausted(usedGB: used, budgetGB: budget)
        case .admissionRefused:
            throw AppError.engineUnavailable
        }
    }

    /// Acquire engine handle.
    let handle: EngineHandle
    do {
        handle = try await enginePool.acquire(model: modelId)
    } catch {
        await scheduler.fail(schedulingRequest.id, with: error.localizedDescription)
        throw AppError.engineUnavailable
    }

    /// Sampling: 3-layer fallback (request > runtime > system), mirror chat Phase 4.
    let runtimeDefaults = await enginePool.getSamplingConfig(modelId: modelId)
    let effectiveTemp: Float = request.temperature
    let effectiveTopP = request.topP ?? runtimeDefaults.topP
    let effectiveTopK = request.topK ?? runtimeDefaults.topK
    let effectiveMinP = request.minP ?? runtimeDefaults.minP
    let effectiveMaxTokens = request.maxTokens ?? runtimeDefaults.maxTokens
    let effectiveSeed = request.seed ?? runtimeDefaults.seed
    let effectivePresencePenalty =
        request.presencePenalty != 0 ? request.presencePenalty : runtimeDefaults.presencePenalty
    let effectiveFrequencyPenalty =
        request.frequencyPenalty != 0 ? request.frequencyPenalty : runtimeDefaults.frequencyPenalty
    let effectiveRepetitionPenalty =
        request.repetitionPenalty ?? runtimeDefaults.repetitionPenalty
    let effectiveRepetitionPenaltyWindow =
        request.repetitionPenaltyWindow ?? runtimeDefaults.repetitionPenaltyWindow
    // `repetition_context_size` is the spelling `/v1/chat/completions` takes (ChatHandler.swift:635)
    // and a distinct sampler knob from the window above, not an alias for it, so it threads to its
    // own slot. It used to be dropped twice: never decoded, and this line took the runtime default.
    let effectiveRepetitionContextSize =
        request.repetitionContextSize ?? runtimeDefaults.repetitionContextSize
    // Both penalties are threaded, so both windows have to be: upstream applies a penalty over
    // `presenceContextSize`/`frequencyContextSize` (Evaluate.swift:355), so honouring the penalty
    // and defaulting the window silently applies it over 20 tokens when the client asked for 200.
    let effectivePresenceContextSize =
        request.presenceContextSize ?? runtimeDefaults.presenceContextSize
    let effectiveFrequencyContextSize =
        request.frequencyContextSize ?? runtimeDefaults.frequencyContextSize

    let rawSampling = SamplingConfiguration(
        seed: effectiveSeed,
        temperature: Double(effectiveTemp),
        topP: effectiveTopP.map(Double.init),
        topK: effectiveTopK,
        mode: runtimeDefaults.mode,
        minP: effectiveMinP.map(Double.init),
        repetitionPenalty: effectiveRepetitionPenalty,
        repetitionPenaltyWindow: effectiveRepetitionPenaltyWindow,
        presencePenalty: Double(effectivePresencePenalty),
        frequencyPenalty: Double(effectiveFrequencyPenalty),
        stopSequences: request.stop,
        combined: true,
        prefill: .init(stepSize: nil, chunking: runtimeDefaults.prefill.chunking),
        maxKVSize: nil,
        repetitionContextSize: effectiveRepetitionContextSize,
        presenceContextSize: effectivePresenceContextSize,
        frequencyContextSize: effectiveFrequencyContextSize,
    )
    let sampling = rawSampling.normalized()

    let options = InferenceOptions(
        maxTokens: effectiveMaxTokens,
        includeLogits: false,
        useGuidedGeneration: false,
        grammarSchema: nil,
        // `/v1/completions` (legacy text API) has no reasoning wire field on
        // this request, `nil` = no preference → model template default.
        // An explicit `false` here would fabricate user intent (forced OFF),
        // which is what the old non-optional `enableReasoning: Bool = false`
        // did silently; `nil` preserves the pre-change engine outcome exactly.
        enableReasoning: nil,
        reasoningLevel: nil,
        reasoningEffort: nil,
        // Wire HTTP consumer, `.interactive` cannot be asked of an external
        // process: gate `.ask` verdicts fail-closed instead of parking on the
        // broker (codex `codex-rs/exec/src/lib.rs:566` headless → Never).
        headless: true
    )

    /// Prompt token count (metrics). Tokenize or CJK-heuristic (chat Phase 3).
    var promptTokenCount: Int
    do {
        let first = prompts.map { Message(role: "user", content: $0) }
        let tok = try await handle.tokenize(messages: first)
        promptTokenCount = max(1, tok.count)
    } catch {
        promptTokenCount = TokenEstimate.promptTokens(prompts)
    }

    /// Dispatch stream / non-stream; structured cleanup on both paths.
    var result: Response?
    do {
        if request.stream {
            result = try await completionsStream(
                handle: handle,
                prompts: prompts,
                n: n,
                promptTokenCount: promptTokenCount,
                sampling: sampling,
                options: options,
                request: request,
                modelId: modelId,
                logger: logger,
                metrics: metrics,
                cancellation: cancellation,
            )
        } else {
            result = try await completionsNonStream(
                handle: handle,
                prompts: prompts,
                n: n,
                promptTokenCount: promptTokenCount,
                sampling: sampling,
                options: options,
                request: request,
                modelId: modelId,
                logger: logger,
                metrics: metrics,
                cancellation: cancellation,
            )
        }
    } catch {
        await handle.release()
        await scheduler.complete(schedulingRequest.id)
        throw error
    }

    /// Cleanup on success.
    await handle.release()
    await scheduler.complete(schedulingRequest.id)
    guard let finalResult = result else {
        logger.error("Completions pipeline produced no response")
        throw AppError.inferenceFailed("No response generated")
    }
    return finalResult
}

// MARK: - Single-pass text generation (shared primitive)

/// Generate one text completion for a single prompt.
///
/// - Parameters:
///   - handle: Acquired engine handle
///   - prompt: Raw text prompt
///   - sampling: Normalized sampling configuration
///   - options: Inference options (maxTokens, etc.)
///   - logger: Observability logger
///   - onText: Streaming sink (per decoded text chunk); no-op for non-stream
/// - Returns: `(accumulated text, output token count, finish reason)`
private func generateTextCompletion(
    handle: EngineHandle,
    prompt: String,
    sampling: SamplingConfiguration,
    options: InferenceOptions,
    logger: Logger,
    cancellation: InferenceCancellation = .none,
    onText: @Sendable (String) async -> Void = { _ in },
) async throws -> (text: String, outputTokens: Int, finishReason: String) {
    let messages = [Message(role: "user", content: prompt)]
    let stream = handle.generateFromMessages(
        messages: messages,
        sampling: sampling,
        options: options,
        cancellation: cancellation,
    )

    var acc = TurnAccumulator()
    for try await event in stream {
        switch acc.consume(event.kind) {
        case .text(let t):
            await onText(t)
        case .reasoning:
            // The thought is not the answer, and this wire has no field for it: merging it
            // published the reasoning channel as `choices[].text`, what a client prints and
            // a harness scores. Other faces give it its own channel; here it is dropped.
            break
        case .engineError(let msg):
            // Capacity gets its own status (see ChatHandler): 429 + Retry-After, never a 500.
            throw EngineBusySignal.isBusy(msg)
                ? AppError.engineBusy : AppError.generationError(msg)
        case .tokenID, .done, .toolCall, .toolResult, .prefillProgress, .diagnostic, .channel,
            .none:
            break
        }
    }
    return (acc.text, acc.outputTokenCount, stopReasonToString(acc.lastStopReason) ?? "stop")
}

// MARK: - Non-streaming

private func completionsNonStream(
    handle: EngineHandle,
    prompts: [String],
    n: Int,
    promptTokenCount: Int,
    sampling: SamplingConfiguration,
    options: InferenceOptions,
    request: CompletionRequest,
    modelId: String,
    logger: Logger,
    metrics: MetricsRegistry,
    /// The request's disconnect-bound cancellation token (see ``chatCompletionsHandler``).
    cancellation: InferenceCancellation = .none,
) async throws -> Response {
    let created = Int64(Date().timeIntervalSince1970)
    let requestId = "cmpl-\(UUID().uuidString.prefix(24))"
    let startTime = ContinuousClock.now

    /// Mark session active (resets KV-cache idle eviction timer).
    await handle.markActive()

    /// Sequential generation: each prompt × `n` choices (P1 boundary).
    var choices: [TextCompletionChoice] = []
    var totalOutputTokens = 0
    var choiceIdx = 0
    for prompt in prompts {
        for _ in 0 ..< n {
            let (text, outTok, finish) = try await generateTextCompletion(
                handle: handle,
                prompt: prompt,
                sampling: sampling,
                options: options,
                logger: logger,
                cancellation: cancellation,
            )
            totalOutputTokens += outTok
            // Single wire exit: identical hygiene to /v1/chat/completions
            // non-stream (OutputSanitizer.strip) so both endpoints agree.
            choices.append(
                TextCompletionChoice(
                    text: OutputSanitizer.strip(text),
                    finishReason: finish,
                    index: choiceIdx))
            choiceIdx += 1
        }
    }

    /// Record inference metrics.
    let dur = startTime.duration(to: ContinuousClock.now)
    let elapsed = Double(dur.components.seconds) * 1000 + Double(dur.components.attoseconds) / 1e15
    await metrics.observeInferenceDuration(elapsed / 1000.0)
    await metrics.incrementTokens(kind: "generated", count: totalOutputTokens)
    await metrics.incrementTokens(kind: "prompt", count: promptTokenCount)

    let response = TextCompletionResponse(
        id: requestId,
        created: created,
        model: modelId,
        choices: choices,
        usage: Usage(input: promptTokenCount, output: totalOutputTokens),
    )

    var headers: HTTPFields = [:]
    headers[.contentType] = "application/json"
    let body = try JSONEncoder().encode(response)
    return Response(
        status: .ok,
        headers: headers,
        body: .init(contentsOf: [ByteBuffer(data: body)]),
    )
}

// MARK: - Streaming

private func completionsStream(
    handle: EngineHandle,
    prompts: [String],
    n: Int,
    promptTokenCount: Int,
    sampling: SamplingConfiguration,
    options: InferenceOptions,
    request: CompletionRequest,
    modelId: String,
    logger: Logger,
    metrics: MetricsRegistry,
    /// The request's disconnect-bound cancellation token (see ``chatCompletionsHandler``).
    cancellation: InferenceCancellation = .none,
) async throws -> Response {
    let created = Int64(Date().timeIntervalSince1970)
    let requestId = "cmpl-\(UUID().uuidString.prefix(24))"
    let includeUsage = request.streamOptions?.includeUsage ?? false

    let (stream, continuation) = AsyncStream<ByteBuffer>.makeStream()
    // The consumer-task half of cancellation. The DISCONNECT half is not this bridge —
    // Hummingbird cancels neither for a departed socket (measured 10-22, probe 31) — it
    // is the channel-close watch ``DisconnectCancellation`` bound to this same token at
    // the request boundary (``OCoreAIContext``'s init).
    continuation.onTermination = { @Sendable _ in
        cancellation.cancel()
    }

    _ = Task {
        /// Streaming output safety guard (mirror chat `streamWithToolCalling`).
        let streamGuard = await OcoreaiEngine.shared.activeContentGuard
        await handle.markActive()
        /// Streaming output-protocol filter (same golden invariant as the
        /// chat stream: released content == OutputSanitizer.strip(full
        /// stream)). One per choice below.
        var choiceIdx = 0
        do {
            for prompt in prompts {
                for _ in 0 ..< n {
                    let textFilter = StreamOutputFilter()
                    /// Freeze the choice index as a `let` so the @Sendable sink
                    /// captures no mutable state.
                    let idx = choiceIdx
                    let (text, outTok, finish) = try await generateTextCompletion(
                        handle: handle,
                        prompt: prompt,
                        sampling: sampling,
                        options: options,
                        logger: logger,
                        cancellation: cancellation,
                        onText: { chunk in
                            /// Output safety check per chunk. Block → notify + stop GPU work.
                            if let guardRef = streamGuard {
                                let checkResult = await guardRef.checkOutput(chunk)
                                if !checkResult.passed {
                                    logger.warning(
                                        "Completions stream output blocked: \(checkResult.triggeredCategories)"
                                    )
                                    yieldSSEError(checkResult.appError, to: continuation)
                                    cancellation.cancel()
                                    return
                                }
                            }
                            // Protocol filter: the completions wire has no
                            // second channel, so settled thinking text is
                            // dropped here. The answer is released on the
                            // stop chunk below as OutputSanitizer.strip of
                            // the full stream.
                            let settled = textFilter.feed(chunk)
                            _ = settled
                        },
                    )

                    /// Stop chunk. Finish_reason (and usage when requested).
                    /// `textFilter.finish()` releases the settled answer,
                    /// byte-identical to OutputSanitizer.strip(full stream),
                    /// so the wire carries the clean text here, matching the
                    /// non-stream endpoint (which strips the same way).
                    let settledFinal = textFilter.finish()
                    let stopText = settledFinal.content ?? ""
                    let stopChunk = CompletionChunk(
                        id: requestId,
                        created: created,
                        model: modelId,
                        choices: [
                            CompletionChunkChoice(
                                text: stopText, finishReason: finish, index: idx)
                        ],
                        usage: includeUsage
                            ? Usage(
                                input: promptTokenCount, output: outTok) : nil,
                    )
                    _ = yieldSSE(stopChunk, to: continuation)
                    _ = text  // final text retained for parity; not in wire today
                    choiceIdx += 1
                }
            }
            yieldSSERaw(SSE.doneMarker, to: continuation)
        } catch {
            /// A thrown `AppError` keeps the status/type its non-stream rendering would have
            /// given; anything else reads as the server's own failure.
            yieldSSEError(
                error as? AppError
                    ?? AppError.generationError(error.localizedDescription),
                to: continuation,
            )
        }
        continuation.finish()
    }

    return Response(
        status: .ok,
        headers: SSEHeaders,
        body: .init(asyncSequence: stream),
    )
}

// MARK: - A2 loglikelihood (coreai-models CompletionHandler contract)

/// Engine-side gate: `EnginePool.collectLogits` (and its result type) exist
/// only inside `#if canImport(CoreAI)` (EngineLogprobs.swift), so does this.
#if canImport(CoreAI)

/// Score per-token log probabilities for each prompt. The A2 wire form of
/// `logprobs` on `POST /v1/completions` (upstream coreai-models b11ac19,
/// `handleLoglikelihood` L66-111: topN clamp, sequential per-prompt scoring,
/// `object="text_completion"`, `finish_reason="stop"`).
///
/// Thin handler: all engine work delegates to ``EnginePool/collectLogits``
/// (engine-side contract in EngineLogprobs.swift, copy-first from upstream).
@available(macOS 27.0, iOS 27.0, *)
private func completionsLoglikelihood(
    enginePool: EnginePool,
    prompts: [String],
    request: CompletionRequest,
    modelId: String,
    logger: Logger,
) async throws -> Response {
    let created = Int64(Date().timeIntervalSince1970)
    let requestId = "cmpl-\(UUID().uuidString.prefix(24))"

    /// Upstream L74: `topN = min(logprobs ?? 1, 20)`.
    let topN = min(request.logprobs ?? 1, 20)
    let wantsEcho = request.echo

    var choices: [TextCompletionChoice] = []
    var totalPromptTokens = 0
    var choiceIdx = 0
    for prompt in prompts {
        let r = try await enginePool.collectLogits(
            modelId: modelId,
            text: prompt,
            topN: topN,
            echo: wantsEcho,
        )
        totalPromptTokens += r.promptTokens
        choices.append(
            TextCompletionChoice(
                text: r.text, finishReason: "stop", index: choiceIdx, logprobs: r.logprobs))
        choiceIdx += 1
    }

    let response = TextCompletionResponse(
        id: requestId,
        created: created,
        model: modelId,
        choices: choices,
        usage: Usage(input: totalPromptTokens, output: 0),
    )

    var headers: HTTPFields = [:]
    headers[.contentType] = "application/json"
    let body = try JSONEncoder().encode(response)
    logger.debug(
        "loglikelihood: \(prompts.count) prompt(s), topN=\(topN), echo=\(wantsEcho)")
    return Response(
        status: .ok,
        headers: headers,
        body: .init(contentsOf: [ByteBuffer(data: body)]),
    )
}
#endif
