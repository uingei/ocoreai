// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
//  ResponsesHandler.swift — `POST /v1/responses`, the OpenAI Responses face.
//
//  ### What this face is today, stated where a reader would otherwise assume more
//  One synchronous, non-streaming turn. `stream:true` is refused by name at
//  ``ResponsesWire/unsupportedFeatureError(_:)`` rather than answered with a JSON body a
//  streaming client would fail to parse: the SSE legs of the three faces here are each
//  written against their own event vocabulary, and the Responses emitter is the part that
//  does not exist yet. A refusal names the exit; a wrong-shaped 200 does not.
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
    )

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
