// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
//  ResponsesHandler.swift — `POST /v1/responses`, the OpenAI Responses face.
//
//  ### The two modes, one turn
//  `stream:true` emits the `response.*` SSE sequence through ``ResponsesStreamEmitter``;
//  absent or false is the synchronous turn. Both consume the same engine events through the
//  same gates, so the verdicts (status, usage, items) are computed by one rule per mode and
//  never disagree by construction about what the engine delivered.
//
//  ### SSE framing, decided where the bytes are written
//  Each frame is `event: <type>` + `data: <json>` — the vendor example's own shape
//  (`~/references/openai-openapi/openapi.yaml:22621`) and sglang's
//  (`serving_responses.py:2445-2448`). No `[DONE]` sentinel: both the vendor stream and
//  sglang end at the terminal `response.completed`/`incomplete`/`failed`, and adding a
//  marker the vocabulary never sends would teach clients to wait for a byte the contract
//  does not promise.
//
//  ### Why the turn is not a second copy of the engine path
//  Everything after the mapping is the same seam the other two faces use: the same gates in
//  the same order, `MessageBuilder.buildMessages` for assembly, `mergingSteeredTurn` for a
//  steer that entered through `/v1/steer`, `handle.generateFromMessages` for generation,
//  `PromptTokenAccounting` for the prompt number, and `persistConversation` for the session
//  rows (`Handlers/AGENTS.md` § Endpoint Promises: one assembly, one steer seam, one
//  persistence hop). Two turn loops would be two places for a delivery bug to live.
//
//  ### What has no field here yet
//  The engine dispatches server-side tools when the caller declares names this server
//  registers; their measured verdicts (`ToolResultMeta`) have no home in this face's contract,
//  so they are logged, not silently dropped — a reader needs to be able to find out that a
//  turn ran tools whose results it cannot see.

import Foundation
import Hummingbird
import Logging

func responsesHandler(
    request: ResponsesRequest,
    enginePool: EnginePool,
    scheduler: SchedulerActor,
    metrics: MetricsRegistry,
    sessionCompressor: SessionCompressor,
    semanticSearch: SemanticSearch?,
    messageBuilder: MessageBuilder,
    logger: Logger,
    /// Same opt-in as the other two faces (`settings.toolsSurface.enforce`).
    toolsSurfaceEnforced: Bool = false,
    /// Same read-side consent as the other two faces (`settings.memory.recall.enabled`).
    memoryRecallEnabled: Bool = false,
    /// Same workspace-instruction consent as the other two faces
    /// (`OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS`); see ``MessageBuilderContext/workspaceContextEnabled``.
    workspaceContextEnabled: Bool = false,
) async throws -> Response {
    // ═══════════════════════════════════════════════════════
    // Phase 0: This face's own boundary. Cheapest checks in the request, on the DTO alone.
    // ═══════════════════════════════════════════════════════
    if let refusal = ResponsesWire.unsupportedFeatureError(request) {
        logger.warning(
            "\(refusal)", metadata: ["error_code": .string("responses_feature_unsupported")])
        throw refusal
    }
    if let error = ResponsesWire.numericDomainError(request) {
        throw error
    }

    let chatRequest = ResponsesWire.chatRequest(from: request)

    // The same numeric gate the chat face runs, after the mapping: it covers knobs the
    // mapping itself produced. Our own gate above has already named the caller's fields in
    // Responses vocabulary, so this one is defence, not the client's first answer.
    if let error = chatRequest.numericDomainError() {
        throw error
    }
    if let error = ToolCallWire.toolChoiceWithoutToolsError(
        toolChoice: chatRequest.toolChoice, toolCount: chatRequest.tools?.count
    ) {
        throw error
    }

    /// The replayed tool loop is refused where it is broken, before anything runs on it:
    /// `function_call` and `function_call_output` are correlated only by `call_id`, and a
    /// history whose results answer no open call makes the engine render a tool turn that
    /// never happened. Same walker the other two faces use.
    if let pair = ToolHistory.pairingViolation(in: chatRequest.messages) {
        logger.warning(
            "Tool history refused (Responses face): \(pair.kind) at messages[\(pair.messageIndex)] (id \(pair.toolCallID ?? "<none>"))",
            metadata: ["error_code": .string("tool_history_unpaired")])
        throw AppError.invalidParameter(
            param: "input[\(pair.messageIndex)]",
            message:
                "this history carries a tool result that answers no open `function_call` (or a call whose result never arrives), so the engine would render a tool turn that did not happen. Send each `function_call_output` with the `call_id` of the `function_call` it answers, and drop results whose call is no longer in the list.",
            value: pair.toolCallID)
    }

    /// A content part that carries nothing is refused here rather than decoded into an empty
    /// part and answered confidently about bytes nobody read (`ChatMedia.uncarried`).
    let uncarried = ChatMedia.uncarried(in: chatRequest.messages)
    if let first = uncarried.first {
        logger.warning(
            "Content part refused: type '\(first.type)' carries nothing this server reads (\(uncarried.count) part(s))",
            metadata: ["error_code": .string("content_part_uncarried")])
        throw AppError.invalidParameter(
            param: "input[\(first.messageIndex)].content",
            message:
                "a content part of type `\(first.type)` reaches this server with no payload in the field that type uses. Send the payload, or omit the part.",
            value: nil)
    }

    let contentGuard: ContentGuard? = await OcoreaiEngine.shared.activeContentGuard
    if let contentGuard {
        let inputText = ResponsesWire.inputText(chatRequest.messages)
        if !inputText.isEmpty {
            let result = await contentGuard.checkInput(inputText)
            if !result.passed {
                logger.warning(
                    "Responses input blocked: \(result.triggeredCategories)",
                    metadata: ["error_code": .string("content_blocked")])
                throw result.appError
            }
        }
    }

    // ═══════════════════════════════════════════════════════
    // Phase 1: Model resolution and capability gates
    // ═══════════════════════════════════════════════════════
    let fallbackModel = await enginePool.defaultModelId()
    guard
        let resolved = resolveModel(requested: request.model, defaultModelId: fallbackModel)
    else {
        throw AppError.invalidParameter(
            param: "model",
            message:
                "`model` is empty or absent and no default model is configured. Set one via PATCH /v1/models/:model/sampling with {\"default_model\": true}, or name a model from GET /v1/models."
        )
    }
    let modelId = resolved

    if let refusal = EmbeddingService.generationRefusal(
        modelId: modelId, usedEndpoint: "/v1/responses")
    {
        throw refusal
    }

    /// `reasoning.effort` is this face's `reasoning_effort`, so it meets the same measured
    /// gate: a checkpoint this server has watched ignore the control is refused, because
    /// accepting it would only make the turn look controlled. Unmeasured passes through.
    if let refusal = ReasoningEffortWire.refusal(
        modelId: modelId,
        requestedValue: request.reasoning?.effort,
        mode: await enginePool.reasoningEffortMode(modelId: modelId)
    ) {
        logger.warning(
            "\(refusal)", metadata: ["error_code": .string("reasoning_effort_unsupported")])
        throw refusal
    }

    if toolsSurfaceEnforced {
        let refusal = ToolCallWire.surfaceRefusal(
            modelId: modelId,
            declaredToolCount: chatRequest.tools?.count ?? 0,
            record: ToolCallDeliveryLedger.record(
                for: modelId, in: await enginePool.toolCallDeliverySnapshot())
        )
        if let refusal {
            logger.warning(
                "\(refusal)", metadata: ["error_code": .string("tool_surface_unsupported")])
            throw refusal
        }
    }

    // ═══════════════════════════════════════════════════════
    // Phase 2: Scheduler admission, then the engine handle
    // ═══════════════════════════════════════════════════════
    let turnId = "resp-\(UUID().uuidString.prefix(8))"
    let promptText =
        chatRequest.messages.last.flatMap {
            ResponsesWire.inputText([$0])
        } ?? ""
    let schedulingRequest = SchedulingRequest(
        id: turnId,
        priority: .chat,
        modelId: modelId,
        prompt: promptText,
        tokenBudget: request.maxOutputTokens ?? 4096,
    )
    do {
        _ = try await scheduler.submitAndDispatch(schedulingRequest)
    } catch let e as SchedulerError {
        await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
        switch e {
        case .admissionRefused: throw AppError.engineUnavailable
        case .oomRefused(let used, let budget):
            throw AppError.memoryExhausted(usedGB: used, budgetGB: budget)
        case .queueFull: throw AppError.poolExhausted(0)
        }
    }

    let handle: EngineHandle
    do {
        handle = try await enginePool.acquire(model: modelId)
    } catch let e as AppError {
        await scheduler.fail(schedulingRequest.id, with: e.localizedDescription)
        throw e
    } catch {
        await scheduler.fail(schedulingRequest.id, with: error.localizedDescription)
        throw AppError.engineUnavailable
    }
    defer {
        Task {
            await handle.release()
            await scheduler.complete(schedulingRequest.id)
        }
    }

    // ═══════════════════════════════════════════════════════
    // Phase 3: Assembly — the shared builder, then the steer seam
    // ═══════════════════════════════════════════════════════
    let sessionId = chatRequest.sessionID ?? UUID().uuidString
    let assembledMessages = try await messageBuilder.buildMessages(
        context: MessageBuilderContext(
            modelId: modelId,
            rawMessages: chatRequest.messages,
            userSystemPrompt: request.instructions,
            tools: chatRequest.tools,
            sessionId: sessionId,
            memoryRecallEnabled: memoryRecallEnabled,
            workspaceContextEnabled: workspaceContextEnabled,
        ))

    var fullMessages = assembledMessages
    if let key = chatRequest.sessionID {
        let pendingSteers = SteerQueue.shared.drain(sessionKey: key)
        if !pendingSteers.isEmpty {
            fullMessages = mergingSteeredTurn(
                assembledMessages, SteerQueue.renderAsUserText(pendingSteers))
            logger.info(
                "Steering merged at request head (\(key)): \(pendingSteers.count) message(s)")
        }
    }

    let declaredTools: [ToolDef]? = chatRequest.tools
    let toolChoice: String? = chatRequest.toolChoice
    let declaredToolNames: [String]? = {
        if toolChoice == "none" { return [] }
        return declaredTools?.map { $0.function.name }
    }()
    let templateTools: [[String: any Sendable]] = await toolSurfaceForCount(
        registry: enginePool.toolRegistry,
        declaredNames: declaredToolNames,
        declaredTools: declaredTools)

    var inputTokenCount: Int
    do {
        let tok = try await handle.tokenize(
            messages: fullMessages, tools: templateTools.isEmpty ? nil : templateTools)
        inputTokenCount = max(1, tok.count)
    } catch {
        logger.warning(
            "Tokenization failed, using heuristic estimate for metrics — \(error.localizedDescription)"
        )
        inputTokenCount = TokenEstimate.promptTokens(fullMessages)
    }
    guard inputTokenCount > 0 else {
        throw AppError.invalidParameter(
            param: "input",
            message:
                "`input` produced no prompt for model '\(modelId)'. Send at least one message with content."
        )
    }

    // ═══════════════════════════════════════════════════════
    // Phase 4: Sampling, tool surface, grammar
    // ═══════════════════════════════════════════════════════
    let runtimeDefaults = await enginePool.getSamplingConfig(modelId: modelId)
    let effectiveTemp: Double = request.temperature ?? Double(runtimeDefaults.temperature)
    let effectiveTopP: Double? = request.topP ?? runtimeDefaults.topP.map(Double.init)
    let effectiveTopK = runtimeDefaults.topK
    let effectiveMaxTokens = request.maxOutputTokens ?? runtimeDefaults.maxTokens

    let sampling = SamplingConfiguration(
        temperature: effectiveTemp,
        topP: effectiveTopP,
        topK: effectiveTopK,
        mode: runtimeDefaults.mode,
        stopSequences: nil,
        combined: true,
    ).normalized()

    let useGuidedGeneration = shouldConstrainOutput(
        declaredTools: declaredTools,
        responseFormat: chatRequest.responseFormat,
        toolChoice: toolChoice
    )
    let grammarSchema: String? =
        useGuidedGeneration ? buildGrammarSchema(from: chatRequest) : nil

    let inferenceOpts = InferenceOptions(
        maxTokens: effectiveMaxTokens,
        includeLogits: false,
        useGuidedGeneration: useGuidedGeneration,
        grammarSchema: grammarSchema,
        hasNativeTools: declaredTools?.isEmpty == false,
        enableReasoning: chatRequest.reasoning,
        declaredToolNames: declaredToolNames,
        declaredToolSpecsJSON: openAIToolSpecsJSON(from: declaredTools),
        // An HTTP consumer cannot answer an `.ask` verdict, so gate verdicts fail closed
        // rather than park on the broker (the same routing as the other two faces).
        headless: true
    )

    logAssembledPrompt(
        logger,
        face: "responses",
        messages: fullMessages,
        promptTokens: inputTokenCount,
        enableReasoning: inferenceOpts.enableReasoning,
        declaredToolCount: declaredTools?.count ?? 0,
        wireOutputBudget: request.maxOutputTokens)

    if request.stream == true {
        return try await streamResponsesTurn(
            handle: handle,
            inputTokenCount: inputTokenCount,
            messages: fullMessages,
            sampling: sampling,
            options: inferenceOpts,
            chatRequest: chatRequest,
            request: request,
            enginePool: enginePool,
            modelId: modelId,
            logger: logger,
            metrics: metrics,
            contentGuard: contentGuard,
            compressor: sessionCompressor,
            semanticSearch: semanticSearch,
            turnId: turnId,
        )
    }
    return try await nonStreamResponsesTurn(
        handle: handle,
        inputTokenCount: inputTokenCount,
        messages: fullMessages,
        sampling: sampling,
        options: inferenceOpts,
        chatRequest: chatRequest,
        request: request,
        enginePool: enginePool,
        modelId: modelId,
        logger: logger,
        metrics: metrics,
        contentGuard: contentGuard,
        compressor: sessionCompressor,
        semanticSearch: semanticSearch,
        turnId: turnId,
    )
}

// MARK: - The turn

/// One generated turn, shaped as a `response` object.
private func nonStreamResponsesTurn(
    handle: EngineHandle,
    inputTokenCount: Int,
    messages: [Message],
    sampling: SamplingConfiguration,
    options: InferenceOptions,
    chatRequest: ChatCompletionRequest,
    request: ResponsesRequest,
    enginePool: EnginePool,
    modelId: String,
    logger: Logger,
    metrics: MetricsRegistry,
    contentGuard: ContentGuard?,
    compressor: SessionCompressor,
    semanticSearch: SemanticSearch?,
    turnId: String,
) async throws -> Response {
    let startTime = ContinuousClock.now
    await handle.markActive()

    let tokenStream = handle.generateFromMessages(
        messages: messages,
        sampling: sampling,
        options: options,
        turnToken: turnId,
    )

    var accumulatedTokens: [Int32] = []
    var accumulatedText: String? = nil
    var accumulatedReasoning = ""
    var totalOutputTokens = 0
    /// The engine's reason in OpenAI's vocabulary; the face's terminal word is derived from
    /// it by the shared rule, never by a per-face variant.
    var engineReason = "stop"
    var detectedToolCalls: [ToolCall] = []
    var toolResults: [ToolResultMeta] = []
    var observedPromptTokens: Int? = nil
    var observedCachedPromptTokens: Int? = nil
    var engineReportedError: String? = nil

    do {
        for try await event in tokenStream {
            switch event.kind {
            case .token(let tokenId):
                try Task.checkCancellation()
                accumulatedTokens.append(tokenId)
                totalOutputTokens += 1
            case .text(let text):
                try Task.checkCancellation()
                totalOutputTokens += 1
                accumulatedText = (accumulatedText ?? "") + text
            case .reasoning(let reasoning):
                try Task.checkCancellation()
                totalOutputTokens += 1
                accumulatedReasoning += reasoning
            case .done(
                let reason, let doneTokenCount, let donePromptTokenCount,
                _, _, _, let doneCachedPromptTokenCount, _, _, _
            ):
                engineReason = stopReasonToString(reason) ?? "stop"
                observedPromptTokens = donePromptTokenCount
                observedCachedPromptTokens = doneCachedPromptTokenCount
                if let doneTokenCount { totalOutputTokens = doneTokenCount }
            case .error(let message):
                engineReason = "error"
                engineReportedError = message
                logger.error("Responses generation error: \(message)")
            case .toolCall(let call):
                detectedToolCalls.append(call)
            case .toolResult(let meta):
                toolResults.append(meta)
            case .guidedGenDiagnostic(grammarTerminated: _, incompleteOutput: true):
                logger.warning("Responses handler: guided gen incomplete")
            case .guidedGenDiagnostic:
                break
            case .prefillProgress:
                break
            case .incompleteOutput(let incomplete):
                if incomplete { logger.warning("Responses handler: incomplete output") }
            case .channel(let ch):
                logger.info("Compute channel: \(ch)")
            }
        }
    } catch {
        logger.error("Responses token consumption failed: \(error)")
        throw AppError.inferenceFailed(error.localizedDescription)
    }

    if !toolResults.isEmpty {
        logger.warning(
            "Responses turn ran \(toolResults.count) server-side tool(s); this face publishes no field for their verdicts",
            metadata: ["error_code": .string("tool_results_unpublished")])
    }

    let content: String
    if let preDecoded = accumulatedText {
        content = preDecoded
    } else {
        do {
            content = try await handle.detokenize(tokens: accumulatedTokens)
        } catch {
            logger.info("Detokenization failed, returning placeholder")
            content = "<decode failed>"
        }
    }

    // Both channels are user-visible output here, so both are checked: guarding only the
    // answer would let a violating trace out while refusing the answer.
    if let contentGuard, !accumulatedReasoning.isEmpty {
        let result = await contentGuard.checkOutput(accumulatedReasoning)
        if !result.passed {
            logger.warning(
                "Responses reasoning blocked: \(result.triggeredCategories)",
                metadata: ["error_code": .string("content_blocked")])
            throw result.appError
        }
    }
    if let contentGuard, !content.isEmpty {
        let result = await contentGuard.checkOutput(content)
        if !result.passed {
            logger.warning(
                "Responses output blocked: \(result.triggeredCategories)",
                metadata: ["error_code": .string("content_blocked")])
            throw result.appError
        }
    }

    let dur = startTime.duration(to: ContinuousClock.now)
    let elapsed = Double(dur.components.seconds) * 1000 + Double(dur.components.attoseconds) / 1e15
    let observedInputTokens = PromptTokenAccounting.renderedPromptTokens(
        observedPrefilled: observedPromptTokens,
        cachedPromptTokens: observedCachedPromptTokens,
        fallback: inputTokenCount,
    )
    await metrics.observeInferenceDuration(elapsed / 1000.0)
    await metrics.incrementTokens(kind: "generated", count: totalOutputTokens)
    await metrics.incrementTokens(kind: "prompt", count: observedInputTokens)

    let declaredNames = request.tools?.compactMap { $0.name } ?? []
    if !declaredNames.isEmpty {
        await enginePool.recordToolCallDelivery(
            modelId: modelId,
            outcome: detectedToolCalls.isEmpty
                ? ToolCallDeliveryLedger.classifyTurn(
                    text: content, declaredNames: declaredNames)
                : .parsed,
            calledNames: detectedToolCalls.map { $0.function.name }
        )
    }

    let finishReason = ToolCallWire.resolveFinishReason(
        engineReason: engineReason, toolCallsMade: !detectedToolCalls.isEmpty)

    // The status is the engine's verdict, not a constant: a turn cut at the output budget is
    // `incomplete` with the reason the caller can act on, and a turn whose stream errored is
    // `failed` carrying the engine's own words. Shipping `completed` over either would be the
    // surface claiming more than the engine delivered.
    let status: ResponsesStatus
    var error: ResponsesError? = nil
    var incompleteDetails: ResponsesIncompleteDetails? = nil
    if let engineReportedError {
        status = .failed
        error = ResponsesError(code: "server_error", message: engineReportedError)
    } else if finishReason == "length" {
        status = .incomplete
        incompleteDetails = ResponsesIncompleteDetails(reason: "max_output_tokens")
    } else {
        status = .completed
    }

    let items = ResponsesWire.outputItems(
        text: content,
        reasoning: accumulatedReasoning.isEmpty ? nil : accumulatedReasoning,
        toolCalls: detectedToolCalls.map {
            (id: $0.id, name: $0.function.name, arguments: $0.function.arguments)
        })

    let response = ResponseObject(
        id: "resp_\(turnId.dropFirst(5))",
        object: "response",
        createdAt: Int(Date().timeIntervalSince1970),
        status: status,
        error: error,
        incompleteDetails: incompleteDetails,
        instructions: request.instructions,
        model: modelId,
        output: items,
        outputText: content,
        previousResponseId: nil,
        store: false,
        tools: request.tools ?? [],
        usage: ResponsesUsage(
            inputTokens: observedInputTokens,
            outputTokens: totalOutputTokens,
            totalTokens: observedInputTokens + totalOutputTokens),
    ).echoing(request)

    await persistConversation(
        request: chatRequest,
        messages: messages,
        assistantContent: content,
        modelId: modelId,
        outputTokens: totalOutputTokens,
        compressor: compressor,
        semanticSearch: semanticSearch,
        enginePool: enginePool,
    )

    logger.info("Responses non-stream request completed [\(status.rawValue)]")

    var headers: HTTPFields = [:]
    headers[.contentType] = "application/json"
    let bodyData = try JSONEncoder().encode(response)
    return Response(
        status: .ok, headers: headers, body: .init(contentsOf: [ByteBuffer(data: bodyData)]))
}

// MARK: - The streamed turn

/// One generated turn as the `response.*` SSE sequence. The exact-value sequence (which item
/// is open at which index, what closes it) is ``ResponsesStreamEmitter``'s decision, tested
/// weight-free; this function owns bytes, cancellation, the guard, and the terminal verdict.
private func streamResponsesTurn(
    handle: EngineHandle,
    inputTokenCount: Int,
    messages: [Message],
    sampling: SamplingConfiguration,
    options: InferenceOptions,
    chatRequest: ChatCompletionRequest,
    request: ResponsesRequest,
    enginePool: EnginePool,
    modelId: String,
    logger: Logger,
    metrics: MetricsRegistry,
    contentGuard: ContentGuard?,
    compressor: SessionCompressor,
    semanticSearch: SemanticSearch?,
    turnId: String,
) async throws -> Response {
    let responseId = "resp_\(turnId.dropFirst(5))"
    let createdAt = Int(Date().timeIntervalSince1970)
    /// What `response.created`/`response.in_progress` carry: the turn as it is known before
    /// any token — no output, no usage. The terminal event replaces it with the measured one.
    let openedResponse = ResponseObject(
        id: responseId, object: "response", createdAt: createdAt, status: .inProgress,
        error: nil, incompleteDetails: nil, instructions: request.instructions, model: modelId,
        output: [], outputText: "", previousResponseId: nil, store: false,
        tools: request.tools ?? [], usage: nil,
    ).echoing(request)

    let (stream, continuation) = AsyncStream<ByteBuffer>.makeStream()
    let canceller = InferenceCancellation.cancellable()
    // Same measured reality as the Anthropic stream (probe 31): this bridge covers explicit
    // cancellation, not socket disconnect — Hummingbird keeps owning the body until it ends.
    continuation.onTermination = { @Sendable _ in
        canceller.cancel()
    }
    let streamGuard = contentGuard

    _ = Task {
        var emitter = ResponsesStreamEmitter()
        var totalOutputTokens = 0
        var observedPromptTokens: Int? = nil
        var observedCachedPromptTokens: Int? = nil
        var answerText = ""

        func accountedPromptTokens() -> Int {
            PromptTokenAccounting.renderedPromptTokens(
                observedPrefilled: observedPromptTokens,
                cachedPromptTokens: observedCachedPromptTokens,
                fallback: inputTokenCount)
        }

        /// The failure exit, one home: close the open item (a strict client rejects an item
        /// that never closed — the same rule sglang's `_flush_on_error` enforces on its
        /// stream), then the terminal `response.failed` carrying the engine's own words.
        /// Items streamed before the failure are listed under `failed`, never as a success.
        func emitFailure(message: String) {
            let error = ResponsesError(code: "server_error", message: message)
            var events = emitter.close()
            let input = accountedPromptTokens()
            let failed = ResponseObject(
                id: responseId, object: "response", createdAt: createdAt, status: .failed,
                error: error, incompleteDetails: nil, instructions: request.instructions,
                model: modelId, output: emitter.items, outputText: answerText,
                previousResponseId: nil, store: false, tools: request.tools ?? [],
                usage: ResponsesUsage(
                    inputTokens: input, outputTokens: totalOutputTokens,
                    totalTokens: input + totalOutputTokens),
            ).echoing(request)
            events += emitter.finish(.failed, response: failed, error: error)
            for event in events { writeResponsesSSE(continuation, event) }
        }

        /// One engine call as a `function_call` item: open it, then release its arguments as
        /// a delta. The `.toolCall` event and the stream-end parse fallback emit the same
        /// item, so the bytes are written from one home.
        func emitCall(_ call: ToolCall) {
            for event in emitter.openFunctionCall(
                id: "fc_\(UUID().uuidString)",
                callId: call.id.isEmpty ? "call_\(UUID().uuidString)" : call.id,
                name: call.function.name
            ) {
                writeResponsesSSE(continuation, event)
            }
            if !call.function.arguments.isEmpty {
                for event in emitter.feedArguments(call.function.arguments) {
                    writeResponsesSSE(continuation, event)
                }
            }
        }

        /// Answer text as it arrives: guard-checked, opened into a `message` item when none is
        /// open, released as `output_text.delta`. This face never holds prose back — calls
        /// arrive as engine `.toolCall` events, so prose is prose (see the emitter's header).
        /// Returns false when the guard blocked the turn: the caller ends the stream.
        func streamText(_ text: String) async -> Bool {
            if let streamGuard {
                let result = await streamGuard.checkOutput(text)
                if !result.passed {
                    logger.warning(
                        "Responses streaming output blocked: \(result.triggeredCategories)",
                        metadata: ["error_code": .string("content_blocked")])
                    emitFailure(
                        message:
                            "Output blocked by content-safety guard (categories: \(result.triggeredCategories))"
                    )
                    return false
                }
            }
            answerText += text
            var events: [ResponsesStreamEvent] = []
            if emitter.streamingKind != "message" {
                events += emitter.openMessage(id: "msg_\(UUID().uuidString)")
            }
            events += emitter.feedText(text)
            for event in events { writeResponsesSSE(continuation, event) }
            return true
        }

        func streamReasoning(_ text: String) async -> Bool {
            if let streamGuard {
                let result = await streamGuard.checkOutput(text)
                if !result.passed {
                    logger.warning(
                        "Responses streaming reasoning blocked: \(result.triggeredCategories)",
                        metadata: ["error_code": .string("content_blocked")])
                    emitFailure(
                        message:
                            "Output blocked by content-safety guard (.reasoning, categories: \(result.triggeredCategories))"
                    )
                    return false
                }
            }
            var events: [ResponsesStreamEvent] = []
            if emitter.streamingKind != "reasoning" {
                events += emitter.openReasoning(id: "rs_\(UUID().uuidString)")
            }
            events += emitter.feedReasoning(text)
            for event in events { writeResponsesSSE(continuation, event) }
            return true
        }

        do {
            let startTime = ContinuousClock.now
            await handle.markActive()

            let tokenStream = handle.generateFromMessages(
                messages: messages,
                sampling: sampling,
                options: options,
                cancellation: canceller,
                turnToken: turnId,
            )

            for event in emitter.openResponse(openedResponse) {
                writeResponsesSSE(continuation, event)
            }

            var accumulatedTokens: [Int32] = []
            var prevDecodedText = ""
            var engineReason = "stop"
            var engineFailure: String? = nil
            var detectedToolCalls: [ToolCall] = []
            var toolResults: [ToolResultMeta] = []

            do {
                for try await event in tokenStream {
                    switch event.kind {
                    case .token(let tokenId):
                        try Task.checkCancellation()
                        accumulatedTokens.append(tokenId)
                        totalOutputTokens += 1
                        let newText: String
                        do {
                            newText = try await handle.detokenize(tokens: accumulatedTokens)
                        } catch {
                            logger.warning("Incremental detokenization failed")
                            newText = prevDecodedText + "<token>"
                        }
                        let deltaText: String =
                            newText.hasPrefix(prevDecodedText)
                            ? String(newText.dropFirst(prevDecodedText.count)) : newText
                        prevDecodedText = newText
                        if !(await streamText(deltaText)) {
                            continuation.finish()
                            return
                        }

                    case .text(let text):
                        try Task.checkCancellation()
                        totalOutputTokens += 1
                        if !(await streamText(text)) {
                            continuation.finish()
                            return
                        }

                    case .reasoning(let reasoning):
                        try Task.checkCancellation()
                        totalOutputTokens += 1
                        if !(await streamReasoning(reasoning)) {
                            continuation.finish()
                            return
                        }

                    case .done(
                        let reason, let doneTokenCount, let donePromptTokenCount,
                        _, _, _, let doneCachedPromptTokenCount, _, _, _
                    ):
                        engineReason = stopReasonToString(reason) ?? "stop"
                        observedPromptTokens = donePromptTokenCount
                        observedCachedPromptTokens = doneCachedPromptTokenCount
                        if let doneTokenCount { totalOutputTokens = doneTokenCount }

                    case .error(let message):
                        // Record and let the stream drain; the turn then leaves through
                        // `emitFailure`, never through the success tail (probe 58's lesson on
                        // the sibling face: logging-and-falling-through shipped `completed`
                        // over a turn the engine itself named as an error).
                        engineFailure = message
                        logger.error("Responses stream generation error: \(message)")

                    case .toolCall(let call):
                        detectedToolCalls.append(call)
                        emitCall(call)

                    case .toolResult(let meta):
                        toolResults.append(meta)

                    case .guidedGenDiagnostic(grammarTerminated: _, incompleteOutput: true):
                        logger.warning("Responses SSE: guided gen incomplete")
                    case .guidedGenDiagnostic:
                        break
                    case .prefillProgress:
                        break
                    case .incompleteOutput(let incomplete):
                        if incomplete { logger.warning("Responses SSE: incomplete output") }
                    case .channel(let ch):
                        logger.info("Responses SSE: compute channel \(ch)")
                    }
                }
            } catch {
                logger.error("Responses stream token consumption failed: \(error)")
                throw AppError.inferenceFailed(error.localizedDescription)
            }

            if let engineFailure {
                emitFailure(message: "engine error: \(engineFailure)")
            } else {
                if !toolResults.isEmpty {
                    logger.warning(
                        "Responses streamed turn ran \(toolResults.count) server-side tool(s); this face publishes no field for their verdicts",
                        metadata: ["error_code": .string("tool_results_unpublished")])
                }

                // The calls this stream delivers: the engine's `.toolCall` events, plus — when
                // tools were declared and no event came — the same all-or-nothing parse the
                // other two faces run at stream end. A call recognized here is emitted as a
                // `function_call` item on top of the text already streamed; retracting streamed
                // text is worse than reporting the call in the shape the client can act on.
                let fallbackCalls: [ToolCall] =
                    detectedToolCalls.isEmpty && chatRequest.tools?.isEmpty == false
                    ? (parseToolCalls(from: answerText) ?? []) : []
                let deliveredToolCalls = detectedToolCalls + fallbackCalls
                for call in fallbackCalls { emitCall(call) }
                // A turn that produced nothing still gets one empty `message` item: the same
                // rule `ResponsesWire.outputItems` applies to the non-stream body — an empty
                // `output` cannot be told from a turn that never produced an item.
                if emitter.streamingKind == nil && emitter.items.isEmpty {
                    for event in emitter.openMessage(id: "msg_\(UUID().uuidString)") {
                        writeResponsesSSE(continuation, event)
                    }
                }

                let finishReason = ToolCallWire.resolveFinishReason(
                    engineReason: engineReason, toolCallsMade: !deliveredToolCalls.isEmpty)
                let declaredNames = chatRequest.tools?.map { $0.function.name } ?? []
                if !declaredNames.isEmpty {
                    await enginePool.recordToolCallDelivery(
                        modelId: modelId,
                        outcome: deliveredToolCalls.isEmpty
                            ? ToolCallDeliveryLedger.classifyTurn(
                                text: answerText, declaredNames: declaredNames)
                            : .parsed,
                        calledNames: deliveredToolCalls.map { $0.function.name }
                    )
                }

                // Close first, then build the terminal object: its `output` must be exactly
                // the item list the client accumulated, including the item that was open.
                var events = emitter.close()
                let status: ResponsesStatus
                var incompleteDetails: ResponsesIncompleteDetails? = nil
                var terminalType: ResponsesStreamEventType = .completed
                if finishReason == "length" {
                    status = .incomplete
                    incompleteDetails = ResponsesIncompleteDetails(reason: "max_output_tokens")
                    terminalType = .incomplete
                } else {
                    status = .completed
                }
                let input = accountedPromptTokens()
                let completed = ResponseObject(
                    id: responseId, object: "response", createdAt: createdAt, status: status,
                    error: nil, incompleteDetails: incompleteDetails,
                    instructions: request.instructions, model: modelId,
                    output: emitter.items, outputText: answerText,
                    previousResponseId: nil, store: false, tools: request.tools ?? [],
                    usage: ResponsesUsage(
                        inputTokens: input, outputTokens: totalOutputTokens,
                        totalTokens: input + totalOutputTokens),
                ).echoing(request)
                events += emitter.finish(terminalType, response: completed)
                for event in events { writeResponsesSSE(continuation, event) }

                let dur = startTime.duration(to: ContinuousClock.now)
                let elapsed =
                    Double(dur.components.seconds) * 1000
                    + Double(dur.components.attoseconds) / 1e15
                await metrics.observeInferenceDuration(elapsed / 1000.0)
                await metrics.incrementTokens(kind: "generated", count: totalOutputTokens)
                await metrics.incrementTokens(kind: "prompt", count: input)

                await persistConversation(
                    request: chatRequest,
                    messages: messages,
                    assistantContent: answerText,
                    modelId: modelId,
                    outputTokens: totalOutputTokens,
                    compressor: compressor,
                    semanticSearch: semanticSearch,
                    enginePool: enginePool,
                )

                logger.info("Responses stream request completed [\(status.rawValue)]")
            }

        } catch {
            if Task.isCancelled {
                logger.info("Responses stream cancelled")
            } else {
                logger.error("Responses stream failed: \(error)")
                emitFailure(message: "stream failed: \(error.localizedDescription)")
            }
        }
        continuation.finish()
    }

    return Response(
        status: .ok,
        headers: SSEHeaders,
        body: .init(asyncSequence: stream),
    )
}

/// Responses SSE framing: `event: <type>` + `data: <json>`, the vendor example's own shape
/// (openapi.yaml:22621) and sglang's (`serving_responses.py:2445-2448`). Deliberately absent:
/// a `[DONE]` sentinel — the vocabulary ends at its own terminal event, and `SSE.doneFrame`
/// belongs to the chat wire.
private func writeResponsesSSE(
    _ continuation: AsyncStream<ByteBuffer>.Continuation,
    _ event: ResponsesStreamEvent,
) {
    guard let data = try? JSONEncoder().encode(event) else { return }
    let json = String(decoding: data, as: UTF8.self)
    guard let bytes = "event: \(event.type.rawValue)\ndata: \(json)\n\n".data(using: .utf8) else {
        return
    }
    continuation.yield(ByteBuffer(data: bytes))
}
