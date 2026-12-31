// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ChatCompletionsRouter.swift. Hummingbird route registration + middleware wiring
///
/// ### Route Matrix:
/// - ``GET /health`` → Health check + engine pool metrics
/// - ``GET /ready`` → Readiness probe (ready/busy). Public
/// - ``GET /v1/models`` → Loaded model list (OpenAI-compatible)
/// - ``GET /v1/stats`` → Inference counters/gauges (JSON). Public
/// - ``GET /metrics`` → Prometheus-compatible metrics endpoint
/// - ``POST /v1`` → Auto-route (prompt → completions, else chat)
/// - ``POST /v1/chat/completions`` → Chat completion (streaming / non-streaming)
/// - ``POST /v1/completions`` → Text completion (streaming / non-streaming)
/// - ``POST /v1/count-tokens`` → Token count (prompt | input | messages)
/// - ``POST /v1/messages/count_tokens`` → Anthropic token pre-flight
/// - ``GET /v1/models/:model/sampling`` → Runtime sampling config inspection
/// - ``PATCH /v1/models/:model/sampling`` → Runtime sampling config hot-swap
/// - ``DELETE /v1/models/:model/sampling`` → Reset single model sampling defaults
/// - ``DELETE /v1/models/sampling`` → Reset all model sampling defaults
/// - ``GET /v1/models/:model/kv-cache`` → Planned KV cache topology + capacity disposition
///
/// ### Auth Scope:
/// One home: `AuthRoutePolicy.publicPaths` in `Middleware/AuthMiddleware.swift`. The set
/// `AuthMiddleware` actually consults, and the set `/v1/capabilities` publishes. This block
/// deliberately does not re-list it. The copy that used to sit here named 5 of the 7 public
/// paths and then asserted "All other endpoints require valid API key", which was false for
/// ``GET /v1/tools`` and ``GET /v1/capabilities`` for as long as those have been public.
/// Gate: `V1EndpointCatalogTests` fails any auth-scope line that enumerates paths, and fails
/// if the public set stops being the documented discovery surface.
/// - Public (no key): see `AuthRoutePolicy.publicPaths`.
/// - Everything else requires a valid API key; PATCH/DELETE require an admin key.
///
/// ### Metrics:
/// - ``MetricsMiddleware`` tracks per-route HTTP request counts (status/method/path)
/// - ``MetricsRegistry`` exposed via ``GET /metrics`` in Prometheus text format
/// - Inference-level metrics (tokens, TTFB, duration) recorded in ``chat_handler``

import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore

// MARK: - Response Helpers

/// Encode any `Encodable` to JSON Response with status `.ok`.
extension Response {
    static func json(
        _ value: some Encodable,
        encoder: JSONEncoder = {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return enc
        }(),
        status: HTTPResponse.Status = .ok,
        extraHeaders: HTTPFields? = nil,
    ) throws -> Self {
        var headers: HTTPFields = [.contentType: "application/json"]
        if let extraHeaders {
            for field in extraHeaders {
                headers[field.name] = field.value
            }
        }
        let data = try encoder.encode(value)
        return Response(
            status: status,
            headers: headers,
            body: .init { writer in
                try await writer.write(ByteBuffer(data: data))
                try await writer.finish(nil)
            },
        )
    }
}

// MARK: - Custom RequestContext

/// Custom request context carrying core storage + application-specific data.
///
/// `remoteAddress` is the connection's own peer address, read once per request off the
/// channel the server accepted on; the capture face's loopback discrimination (ruled
/// 12-03) reads it here, so a refusal never depends on a header a caller can forge.
///
/// `cancellation` is born here too — `init` is the one seam that sees the channel — and
/// ``DisconnectCancellation`` watches it: the peer's close cancels the token, and the
/// engine's per-iteration checks stop the turn (probe 31's legs are its live gate; the
/// non-stream half was convicted 12-13 when an abandoned POST held its pool slot). The
/// generation routes hand it to their handlers; a caller that never disconnects never
/// cancels it.
struct OCoreAIContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    var remoteAddress: SocketAddress?
    let cancellation: InferenceCancellation

    init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
        cancellation = DisconnectCancellation.cancellable(on: source.channel)
    }
}

// MARK: - Router Builder

/// Calls ``EnginePool`` actor methods directly, no ``@MainActor`` bridge needed
func buildRouter(
    enginePool: EnginePool,
    scheduler: SchedulerActor,
    metrics: MetricsRegistry,
    sessionCompressor: SessionCompressor,
    semanticSearch: SemanticSearch?,
    mcpBridge: MCPBridge,
    systemPromptBuilder: SystemPromptBuilder,
    messageBuilder: MessageBuilder,
    logger: Logger,
    authMiddleware: AuthMiddleware<OCoreAIContext>,
    rateLimitMiddleware: RateLimitMiddleware<OCoreAIContext>,
    corsMiddleware: CORSMiddleware<OCoreAIContext>?,
    hfToken: String? = nil,
    msToken: String? = nil,
    toolRegistry: ToolRegistry? = nil,
) -> Router<OCoreAIContext> {
    // autoGenerateHeadEndpoints: HEAD is a first-class method. RFC 9110
    // says GET implies HEAD; without the option `HEAD /health` 404s
    // (live-observed 10-07), lying about a route that exists.
    let routes = Router(context: OCoreAIContext.self, options: [.autoGenerateHeadEndpoints])
    // CORS first, ahead of the 404 envelope, for two reasons that are both about
    // ordering and neither is visible in one layer: a preflight carries no
    // `Authorization`, so an auth-first chain answers 401 to the question the browser
    // asks before it can send the key; and upstream's CORS layer re-throws a downstream
    // error as one that *adds* its headers (CORSMiddleware.swift:220-229), which the 404
    // middleware. Matching on `HTTPError`, not on the wrapper. Would then miss and the
    // error body would lose its envelope. Outside it instead, a browser reads a 404 that
    // still says `route_not_found`. `nil` (the default posture) registers nothing.
    if let corsMiddleware {
        routes.add(middleware: corsMiddleware)
    }
    // Registered ahead of auth and every route so the whole surface. Including
    // unmatched paths. Is covered: HB composes the notFound responder through this
    // same middleware chain (Router.swift:70), so the trie miss picks up the flat-JSON
    // 404 envelope instead of Hummingbird's bare empty body.
    routes.add(middleware: NotFoundEnvelopeMiddleware<OCoreAIContext>())
    routes.add(middleware: authMiddleware)
    routes.add(middleware: rateLimitMiddleware)

    // MARK: Health Check

    routes.get("/health") { _, _ in
        let summary = await enginePool.engineSummary()
        let response = HealthResponse(
            status: "ok",
            timestamp: Int64(Date().timeIntervalSince1970),
            engineSummary: summary,
        )
        return try Response.json(response)
    }

    /// Readiness probe (OpenAI/llm-server convention).
    ///
    /// Unlike ``GET /health`` (process liveness), ``GET /ready`` reports whether
    /// the inference path is currently free to accept work, `ready` when no
    /// session is generating, `busy` otherwise. Public (bypasses ``AuthMiddleware``).
    ///
    /// - Returns: ``ReadyResponse`` with status + current pool gauges.
    routes.get("/ready") { _, _ in
        let summary = await enginePool.engineSummary()
        let response = ReadyResponse(
            status: summary.activeSessions > 0 ? "busy" : "ready",
            timestamp: Int64(Date().timeIntervalSince1970),
            activeSessions: summary.activeSessions,
            loadedModels: summary.loadedModels,
        )
        return try Response.json(response)
    }

    // MARK: Models

    /// `GET /v1/models`. **磁盘就绪 ∪ 内存已加载**(来源无关)。
    ///
    /// OpenAI 语义:客户端用本端点**选模型**,故必须列出磁盘上全部就绪模型
    /// (safetensors / CoreAI .aimodel 完整),不能只报 `loadedModels`。冷启动
    /// 未 prewarm 时只报已加载会让用户以为"模型不存在"。
    ///
    /// id = `root/<org>/<name>` 相对路径(ModelStore 布局即 flat root),
    /// **不带** `hf:`/`mscope:` 来源前缀。下载来源对模型身份透明;
    /// local 源(绝对路径)原样保留。加载状态由 `state` 表达:
    /// `"ready"`(可用) / `"loading"`(prewarm 中);未知 → `"ready"`。
    /// 客户端按 id 请求 chat 时,Engine 侧 prefix 归一化兜底
    /// (`loadModel` 剥前缀 + flat root 本地短路)。
    routes.get("/v1/models") { _, _ in
        // 1) 内存已加载(EnginePool 内部 id 保留原样。chat/session 键依赖它)
        let loaded = await enginePool.listModels()
        // 2) 磁盘就绪。只管 `~/.ocoreai/models`(root),不跨到 .cache 遗留缓存;
        //    来源无关(ModelStore 已 dedup + 判定有权重才算就绪)
        let rootP = ModelStore.root.standardizedFileURL.path
        let ready = ModelStore.discoverReady().filter {
            $0.weightsDir.standardizedFileURL.path.hasPrefix(rootP + "/")
        }
        // id 归一化:剥来源前缀(仅用于 wire id 与 loaded 匹配);
        // 客户端拿到的 id 即"磁盘相对路径或本地绝对路径",不再带 hf:/mscope: 前缀
        func normalize(_ raw: String) -> String { ModelStore.normalizeModelId(raw) }
        let loadedState: [String: String] = Dictionary(
            uniqueKeysWithValues: loaded.map { (normalize($0["id"] ?? ""), $0["state"] ?? "ready") }
        )
        // Ids this process watched the factory refuse by model_type. Weights on disk
        // is not "ready" once the load has answered; say what was measured.
        let unsupported: Set<String> = Set(
            await enginePool.unsupportedLoadReasons().keys.map { normalize($0) }
        )

        // 3) 并集:磁盘就绪优先;loaded 独有(磁盘扫描未覆盖)保留原 id
        var seen = Set<String>()
        var objects: [ModelObject] = []
        for r in ready {
            let id = normalize(r.id)
            guard seen.insert(id).inserted else { continue }
            var object = ModelObject(
                id: id,
                created: ModelRowClock.created(weightsDir: r.weightsDir),
                state: loadedState[id] ?? (unsupported.contains(id) ? "unsupported" : "ready"),
                vlm: r.isVlm,
                weightsDir: r.weightsDir.path
            )
            // Publish the window the wall enforces (one resolver, the same one
            // `ContextStatusStore`, the 400 wall and the GUI read), not merely the declared one.
            // 11-28 measured the alternative live: this row said `131072` while an override capped
            // turns at `4096`, and a client budgeting off the inventory paid a 400 to learn the truth.
            let resolved = await enginePool.effectiveContextWindow(modelId: id)
            object.maxModelLen = resolved.tokens
            object.maxModelLenBasis = resolved.source.wireWord
            // A standalone drafter answers no chat turn. Say so on the axis clients
            // already route on (`capabilities`, where `["embed"]` routes the embedder),
            // so a data[0] pick can skip it without learning a model_type table.
            if ModelStore.isDrafterOnlyArtifact(weightsDir: r.weightsDir) {
                object.capabilities = ["drafter"]
            }
            objects.append(object)
        }
        for m in loaded {
            let rawId = m["id"] ?? ""
            guard !rawId.isEmpty, seen.insert(rawId).inserted else { continue }
            var object = ModelObject(id: rawId, state: m["state"] ?? "ready")
            let resolved = await enginePool.effectiveContextWindow(modelId: rawId)
            if let tokens = resolved.tokens {
                object.maxModelLen = tokens
                object.maxModelLenBasis = resolved.source.wireWord
            } else if let meta = Int(m["max_context_length"] ?? "") {
                // Engine metadata for rows the ready-scan does not cover (a loaded model outside
                // the scanned weights root). Reaching here means no override stands: one existed,
                // the resolver above would have returned it. So the metadata reads as declared.
                object.maxModelLen = meta
                object.maxModelLenBasis = ContextWindowSource.modelDefined.wireWord
            }
            objects.append(object)
        }
        // 3.5) 内嵌 embedder. /v1/embeddings 是常开路由，能力必须可发现：
        // 标准 OpenAI 客户端通过 /v1/models 探测服务器能力面，看不到 id
        // 就等于不存在。`capabilities: ["embed"]` 是显式扩展字段；
        // state 诚实区分缓存命中（离线可服务）与首次需下载。
        let embedCached = EmbeddingService.isLocallyCached
        var embedderRow = ModelObject(
            id: EmbeddingService.canonicalModelId,
            state: embedCached ? "ready" : "download_required",
            capabilities: ["embed"]
        )
        embedderRow.maxModelLen = EmbeddingService.canonicalContextLength
        // The canonical embedder's own declared window (read from its canonical config in
        // `MLXBridge`). The embed lane never reads the sampling override table, so a re-cap can
        // never legitimately stand behind this number and `requested` cannot be its honest word.
        if embedderRow.maxModelLen != nil {
            embedderRow.maxModelLenBasis = ContextWindowSource.modelDefined.wireWord
        }
        // An embedder that is also a directory under the ready root is ALREADY a row (the
        // ready-scan emits it from disk). Measured 12-07: `mlx-community/LFM2.5-Embedding-350M-4bit`
        // was listed twice, one id two rows — clients that key a picker by id collide.
        publishEmbedderCapability(into: &objects, embedderRow: embedderRow)
        // Default-model discoverability: clients must not guess who the
        // server-wide default is via trial requests. Flag it directly.
        // Compare NORMALIZED ids (PATCH stores whatever form the client
        // used; the list exposes bare ids).
        if let defaultId = await enginePool.defaultModelId() {
            let want = ModelStore.normalizeModelId(defaultId)
            if let idx = objects.firstIndex(where: {
                ModelStore.normalizeModelId($0.id) == want
            }) {
                objects[idx].defaultModel = true
            }
        }
        // Video disclosure: per model, from measurement only. Looked up under both the
        // raw engine id and the normalized wire id, because the ledger keys are the
        // engine's and this list strips source prefixes.
        let videoLedger = await enginePool.videoDeliverySnapshot()
        let toolLedger = await enginePool.toolCallDeliverySnapshot()
        let effortLedger = await enginePool.reasoningEffortSnapshot()
        // Loads in flight, measured by the pool. Looked up under the raw and normalized id like
        // the ledgers above, and attached to `"loading"` rows only. A ready row carrying
        // progress would read as a load that never ended.
        let loadProgress = await enginePool.loadProgressSnapshot()
        for i in objects.indices {
            let key = [objects[i].id, "hf:" + objects[i].id, "mscope:" + objects[i].id]
                .first { videoLedger[$0] != nil }
            if let record = key.flatMap({ videoLedger[$0] }), record.turns > 0 {
                objects[i].videoInput = VideoDeliveryLedger.statusDelivered
                // The sentence lives on the record, so this surface cannot word the
                // claim differently from whoever else publishes it.
                objects[i].videoEvidence = record.evidenceLine
            } else {
                // The negative is published too: "absent" cannot be told apart from a
                // server that never thought about video.
                objects[i].videoInput = VideoDeliveryLedger.statusNotObserved
            }
            // Function-calling disclosure, measured the same way: what a declaring
            // turn against THIS model produced in THIS process. `not_observed` is
            // published rather than omitted, so silence cannot be read as capability.
            let toolRecord = ToolCallDeliveryLedger.record(
                for: objects[i].id, in: toolLedger)
            objects[i].toolCallDelivery = ToolCallDeliveryLedger.status(of: toolRecord)
            objects[i].toolCallEvidence = toolRecord?.evidenceLine
            // Thinking-control disclosure, measured the same way and published even when it is
            // the negative: a client choosing whether to send `reasoning_effort` must be able
            // to tell "this checkpoint ignores it" from "this server has not looked".
            let effortKey = [objects[i].id, "hf:" + objects[i].id, "mscope:" + objects[i].id]
                .first { effortLedger[$0] != nil }
            objects[i].reasoningEffort =
                (effortKey.flatMap { effortLedger[$0] }
                ?? .notObserved).wireMode
            // Load progress, on the one row that may carry it. No clock → field stays absent,
            // so "loading" never comes bundled with an invented byte count.
            if objects[i].state == "loading" {
                objects[i].loadProgress =
                    [objects[i].id, "hf:" + objects[i].id, "mscope:" + objects[i].id]
                    .lazy.compactMap { loadProgress[$0] }.first
            }
        }

        let response = ModelListResponse(data: objects)
        return try Response.json(response)
    }

    // MARK: Tool Surface Discovery (OpenAI-compat `tools[]` echo)

    /// `GET /v1/tools`. Discoverable agent-tool surface.
    ///
    /// First principles: the chat path only executes tools whose names it can
    /// resolve, so a client that cannot enumerate the registry is forced to
    /// guess names (observed live: `get_current_time` for the real `curr_time`
    /// → whitelist resolves ∅ → honest-but-useless zero-tool answer). Every
    /// capability the wire gains must be DISCOVERABLE; this closes that
    /// obligation for the tool surface. Output is the EXACT OpenAI `tools[]`
    /// shape. Literally `registry.toToolSpecs()`, so a client can paste this
    /// array straight into the next request's `tools:` field (discovery
    /// output == request input, one truth source, no separate wire model to
    /// drift). Sorted by name for a stable, diffable surface (specs derive
    /// from a dictionary whose values order is unstable). Registry unavailable
    /// → `{"object":"list","data":[]}`. Honest empty, never fabricated.
    ///
    /// Public (same class as `/v1/models`): tool names + JSON schemas are not
    /// secrets; execution stays gated downstream by the destructive-hook +
    /// approval path, so discovery leaks no capability that isn't already
    /// exercisable with a valid key on /v1/chat/completions.
    routes.get("/v1/tools") { _, _ in
        let specs: [[String: any Sendable]]
        if let registry = toolRegistry {
            specs = await registry.toToolSpecs().sorted { a, b in
                func name(_ s: [String: any Sendable]) -> String {
                    ((s["function"] as? [String: any Sendable])?["name"] as? String) ?? ""
                }
                return name(a) < name(b)
            }
        } else {
            specs = []
        }
        // specs 已是合法 JSON 对象树(纯 String/字典/数组). JSONSerialization
        // 直接序列化, 不另造 Encodable 壳(仓库惯例同 WebSearchTool:124)。
        var dataObjects: [[String: Any]] = []
        dataObjects.reserveCapacity(specs.count)
        for spec in specs {
            var obj: [String: Any] = [:]
            for (k, v) in spec { obj[k] = v }
            dataObjects.append(obj)
        }
        let payload: [String: Any] = ["object": "list", "data": dataObjects]
        let data = try JSONSerialization.data(withJSONObject: payload)
        var headers: HTTPFields = [:]
        headers[.contentType] = "application/json"
        return Response(
            status: .ok,
            headers: headers,
            body: .init { writer in
                try await writer.write(ByteBuffer(data: data))
                try await writer.finish(nil)
            })
    }

    /// `GET /v1/capabilities`. Runtime capability matrix on *this* hardware + OS version.
    ///
    /// Public (bypasses AuthMiddleware, same as `/v1/models`). Read-only observability,
    /// no sensitive data. This is the wire readout of `RuntimeCapability`:
    /// the single source of truth that the system prompt and the `info` tool also consume,
    /// so model/UI/HTTP clients never see three different answers.
    ///
    /// It carries one thing the prompt does not: ``RuntimeCapability/measured(_:)``, the
    /// overlay of what this process has *done* (a screen frame delivered or failed, any
    /// model that completed a video-carrying turn). Tier truth stays identical across all
    /// three consumers; only the surface a client routes by gets the extra rows, because a
    /// `screenshot_capture: true` read as "this box captures screens" is the exact defect
    /// `tokenizerBackend` and `screenStatus` were introduced to kill.
    ///
    /// - Returns: `{ os, version, arch, capabilities: [{name, available, note}, ...] }`
    routes.get("/v1/capabilities") { _, _ in
        struct CAPayload: Encodable {
            let os: String
            let version: String
            let arch: String
            let capabilities: [RuntimeCapability.Line]
            /// Tokenizer truth for THIS build: `real` = swift-transformers linked,
            /// so `/v1/count-tokens` and `usage.prompt_tokens` are true counts;
            /// `heuristic` = the build has no tokenizer backend and every count is
            /// a byte estimate. A client must be able to tell, because on
            /// macOS 26 this was silently the heuristic case while the wire still
            /// offered the endpoint (proven 10-12: count-tokens 404s on a ready model).
            let tokenizerBackend: String
            /// Which engine a served turn comes from: `mlx`, `coreai`, `scripted` (a replayed
            /// script. See `ScriptedInference`), or `unloaded`. A client needs this because a
            /// scripted turn is a wire-contract fixture, not a capability: it must never be read
            /// as a model having done anything, and `scripts/eval/run.sh` refuses to score it.
            let engineBackend: String
            /// Instruction-surface truth for the workspace this process injects from: the
            /// byte cap honoured, what was spent, and how many docs fell off. A project
            /// instruction that was truncated or never read used to be invisible to the
            /// model *and* to the caller. The same defect family `tokenizerBackend` was
            /// added for (a degraded component a client must be able to read), and the
            /// chain here is 98 % of the cap. Absolute paths stay off this public row;
            /// `docs[].label` is rooted at `<root>`.
            let instructionBudget: WorkspaceContext.InstructionBudget
            /// Machine-readable index of this server's HTTP surface. The 404
            /// envelope has pointed clients here for weeks
            /// (`NotFoundEnvelopeMiddleware.swift:53`. "endpoints via
            /// GET /v1/capabilities") while nothing here enumerated endpoints,
            /// so the discovery promise had no delivery seam behind it.
            /// ``V1EndpointCatalog`` is the index, and `V1EndpointCatalogTests`
            /// fails the build when router and index disagree.
            let endpoints: [EndpointLine]
        }
        // Measured overlay: this is the surface a client routes by, so it states what the
        // process has *done*, not only what its SDK permits. Two rows are affected. The
        // screen degrades on a measured capture failure, and `video_input` reports whether
        // any model here has completed a turn carrying a clip. Both read the same records
        // as `/v1/models` and `/v1/multimodal/status`; nothing here re-derives a verdict.
        let screen = await MainActor.run {
            (
                delivery: ScreenDeliveryRecord.outcome, error: ScreenDeliveryRecord.failure,
                latencyMs: ScreenDeliveryRecord.latencyMs,
            )
        }
        let video = VideoDeliveryLedger.aggregate(await enginePool.videoDeliverySnapshot())
        let tool = ToolCallDeliveryLedger.aggregate(await enginePool.toolCallDeliverySnapshot())
        let payload = CAPayload(
            os: RuntimeCapability.osName,
            version: RuntimeCapability.osVersion,
            arch: RuntimeCapability.arch,
            capabilities: RuntimeCapability.measured(
                .init(
                    screenshot: screen.delivery, screenshotError: screen.error,
                    screenshotLatencyMs: screen.latencyMs, video: video, tool: tool)),
            tokenizerBackend: TokenizerManager.isRealTokenizerBackend ? "real" : "heuristic",
            engineBackend: await enginePool.loadedBackendKind(),
            // The same cwd the system prompt is assembled from (`MessageBuilder`), so the
            // row describes the instructions the model actually gets, not a neighbouring
            // directory. Read per request: it is a stat plus up to 32 KiB from cache.
            instructionBudget: WorkspaceContext.instructionBudget(
                cwd:
                    SessionWorkspace.currentDirectory()
                    ?? WorkspaceContext.configuredDirectory() ?? ""),
            endpoints: V1EndpointCatalog.lines,
        )
        return try Response.json(payload)
    }

    // MARK: Inference Stats (JSON)

    /// Structured inference counters/gauges for JSON consumers (llm-server
    /// ``GET /v1/stats`` convention). Distinct from ``GET /metrics`` (Prometheus
    /// text). Same underlying ``MetricsRegistry``, different wire shape.
    ///
    /// Public (bypasses ``AuthMiddleware``). Read-only observability, no
    /// sensitive data.
    ///
    /// - Returns: ``StatsResponse`` with request/token/duration/gauge counters.
    routes.get("/v1/stats") { _, _ in
        let snap = await metrics.snapshot()
        let avgInferenceSeconds =
            snap.totalRequests > 0
            ? snap.totalInferenceSeconds / Double(snap.totalRequests)
            : 0
        let avgTTFBSeconds =
            snap.ttfbSampleCount > 0
            ? snap.totalTTFBSeconds / Double(snap.ttfbSampleCount)
            : 0
        let response = StatsResponse(
            totalRequests: snap.totalRequests,
            totalPromptTokens: snap.totalPromptTokens,
            totalGeneratedTokens: snap.totalGeneratedTokens,
            totalInferenceSeconds: snap.totalInferenceSeconds,
            avgInferenceSeconds: avgInferenceSeconds,
            ttfbSampleCount: snap.ttfbSampleCount,
            avgTTFBSeconds: avgTTFBSeconds,
            activeSessions: snap.activeSessions,
            loadedModels: snap.loadedModels,
            timestamp: Int64(Date().timeIntervalSince1970),
        )
        return try Response.json(response)
    }

    // MARK: - Perception Honesty Gauge

    /// ``GET /v1/perception``. Flags + ages ONLY (never frame content).
    /// The honest invariant made machine-readable: per channel, persisted user
    /// vote vs live engine flag vs actual frame flow.
    ///
    /// Auth: keyed, **not public**. This path is absent from
    /// `AuthRoutePolicy.publicPaths`, so it requires an API key whenever
    /// `OCOREAI_API_KEYS` is set. The word "public" here had no owner: the
    /// enforced set never contained it, and this file is the only place that
    /// said otherwise. Whether the gauge *should* join the public discovery
    /// surface is an open question for the owner (it carries no frame
    /// content, so the case is arguable). Widening auth is not a doc fix, so
    /// the code keeps its current behaviour and the wording follows the code.
    /// `make docs-check` P10 diffs the README route lists and public-path
    /// list against this router and `AuthMiddleware`, so no third copy drifts.
    routes.get("/v1/perception") { _, _ in
        let gauge = await PerceptionGaugeSnapshot.build()
        return try Response.json(gauge)
    }

    // MARK: Prometheus Metrics

    routes.get("/metrics") { _, _ in
        let body = await metrics.export()
        var headers: HTTPFields = [:]
        headers[.contentType] = "text/plain; version=0.0.4"
        return Response(
            status: .ok,
            headers: headers,
            body: .init { writer in
                if let data = body.data(using: .utf8) {
                    try await writer.write(ByteBuffer(data: data))
                }
                try await writer.finish(nil)
            },
        )
    }

    // MARK: Anthropic Messages API

    routes.post("/v1/messages") { request, context in
        let anthropicRequest = try await request.decode(
            as: AnthropicMessageRequest.self, context: context,
        )
        guard !anthropicRequest.messages.isEmpty else {
            throw AppError.invalidRequest("Messages array must not be empty")
        }
        return try await anthropicMessagesHandler(
            request: anthropicRequest,
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: metrics,
            sessionCompressor: sessionCompressor,
            semanticSearch: semanticSearch,
            messageBuilder: messageBuilder,
            logger: logger,
            toolsSurfaceEnforced: SettingsStore.shared.toolsSurfaceEnforce,
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            workspaceContextEnabled: WorkspaceContext.wireInstructionsEnabled(),
            cancellation: context.cancellation,
        )
    }

    // MARK: OpenAI Responses API

    /// `POST /v1/responses`. The door to the Codex class of clients: 16 of the 21
    /// client/server trees in `~/references` speak it and codex parses only this dialect.
    /// One synchronous turn today; `stream:true` and every server-held-state field are
    /// refused by name with the exits that exist (`ResponsesWire`).
    routes.post("/v1/responses") { request, context in
        let responsesRequest = try await request.decode(
            as: ResponsesRequest.self, context: context)
        return try await responsesHandler(
            request: responsesRequest,
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: metrics,
            sessionCompressor: sessionCompressor,
            semanticSearch: semanticSearch,
            messageBuilder: messageBuilder,
            logger: logger,
            toolsSurfaceEnforced: SettingsStore.shared.toolsSurfaceEnforce,
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            workspaceContextEnabled: WorkspaceContext.wireInstructionsEnabled(),
            cancellation: context.cancellation,
        )
    }

    /// `POST /v1/messages/count_tokens`. Anthropic's context-budget pre-flight.
    ///
    /// Anthropic SDKs call this before sending a conversation. Live 10-13 it
    /// answered 404 while `/v1/messages` worked: the compat surface claimed the
    /// Messages API but not its counting half, so a budget check failed on a
    /// server that would have served the conversation fine.
    ///
    /// The list counted is ``buildAnthropicMessageList``. The same builder
    /// `/v1/messages` feeds the model: the agent context this server injects (skills, recalled
    /// memory, reasoning scaffold, and the workspace chain only where that chain was consented,
    /// since both sites read the same flag), the caller's `system`, the
    /// conversation, and the tool declarations the shared assembly renders into the system
    /// message. Counting only the client's own messages would under-report the request by
    /// hundreds of tokens on this server (measured 10-19: 24 against the 774 the same
    /// request actually cost).
    ///
    /// The count renders the same template feed `/v1/messages` sends, `tools[]` included:
    /// a checkpoint's chat template interpolates the tool schemas, so counting only the
    /// messages under-reads a tool-bearing prompt by the whole schema block. Measured
    /// 11-27 on a real Claude Code 2.1.332 request (12 tools): 5 410 counted against
    /// 12 577 prefilled. What remains between this number and `usage.input_tokens` is
    /// the engine's own per-turn accounting, a few tokens (measured 769 counted against
    /// 774 charged, a toolless 2-message turn).
    routes.post("/v1/messages/count_tokens") { request, context in
        let countRequest = try await request.decode(
            as: AnthropicMessageRequest.self, context: context)
        // `max_tokens` is DELIBERATELY not required here, unlike the `/v1/messages` route:
        // Anthropic's count pre-flight accepts a body without it (live against
        // api.anthropic.com, `openclaw .../code-mode.skills-discovery.live.test.ts:87` expects
        // 200 on `{model, system, messages}`), and Rapid-MLX's count route fills a default
        // rather than refusing (`rapid_mlx/routes/anthropic.py`; its
        // `tests/test_anthropic_count_tokens_mllm_parity.py` posts no max_tokens and asserts
        // 200). The counting half is a different contract from the generation half.
        // Same consent as the `/v1/messages` turn this body would make: a count that ignored
        // the flag would under-report a recall-consented server's real prompt by the memory
        // section, breaking the parity this endpoint's contract is built on.
        let messages = try await buildAnthropicMessageList(
            request: countRequest, messageBuilder: messageBuilder,
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            workspaceContextEnabled: WorkspaceContext.wireInstructionsEnabled())
        guard messages.contains(where: { !$0.textContent().isEmpty }) else {
            throw AppError.invalidRequest(
                "Nothing to count: `messages`/`system` carry no text "
                    + "(media-only parts are not countable)")
        }
        // The surface a `/v1/messages` turn of this same body would render: the same
        // tool→ToolDef mapping, the same `tool_choice:none` zero rule, the same
        // `resolveToolSurface` choke. No new throw: this route counts bodies the
        // messages route may later refuse, and says so with its own number.
        let countToolDefs: [ToolDef]? = countRequest.tools?.map { $0.toOpenAITool() }
        let countToolChoice: String? = countRequest.toolChoice?.openAIVocabulary
        let countDeclaredNames: [String]? =
            countToolChoice == "none" ? [] : countToolDefs?.map { $0.function.name }
        let countSurface = await toolSurfaceForCount(
            registry: enginePool.toolRegistry,
            declaredNames: countDeclaredNames,
            declaredTools: countToolDefs,
            callerOwnsDeclaredTools: true)
        let counted = try await countPromptTokens(
            messages,
            modelId: countRequest.model,
            enginePool: enginePool,
            logger: logger,
            tools: countSurface.isEmpty ? nil : countSurface,
        )
        return try Response.json(
            AnthropicCountTokensResponse(
                inputTokens: counted.count,
                tokenizerBackend: counted.backend)
        )
    }

    // MARK: Steering (mid-turn course-correction, in-flight turn control)

    /// Enqueue a mid-turn steer for a conversation. Same-queue contract as the
    /// GUI composer's steer path. This route adds only the wire, zero new
    /// queueing logic (one `SteerQueue`; where it gets delivered is spelled out
    /// in Semantics below, pinned by `SteerRequestHeadTests`).
    ///
    /// Semantics (deliberately accept-always-on-valid-input): the queue is
    /// persistent, not turn-scoped, and every accepted steer has exactly one
    /// of three delivery points,
    ///   1. a live turn that dispatches a tool: injected at that boundary, so
    ///      the model course-corrects inside the turn in flight;
    ///   2. otherwise: drained at the head of the NEXT `/v1/chat/completions`
    ///      or `/v1/messages` request carrying the same `session_id`, appended
    ///      as a user-role turn (`mergingSteeredTurn`, ChatHandler). A turn
    ///      that never dispatches a tool cannot take the steer mid-flight, so
    ///      it lands at the next prompt instead of dying in the queue.
    ///      `/v1/completions` has no `session_id` field, so it never carries
    ///      steering; send steered conversations to the chat endpoints.
    ///   3. the in-app composer additionally returns leftovers to the input
    ///      box at turn end, where the user can edit and resubmit.
    /// This mirrors codex's interjection queue. There is no "turn busy?
    /// 409" surface because steer-by-definition never fails on availability.
    /// Clients that want the steer as an ordinary turn should just send it in
    /// `messages`: a trailing user turn with the same text is not duplicated.
    /// Auth + rate limit apply (registered before these routes upstream).
    routes.post("/v1/steer") { request, context -> Response in
        struct SteerRequestBody: Codable {
            let sessionId: String
            let text: String
            // Explicit wire keys: the request decoder is plain (this server's
            // contract is snake_case on the wire, `session_id`/`queued_count`
            // like every other endpoint), same convention as
            // CountTokensResponse.CodingKeys.
            enum CodingKeys: String, CodingKey {
                case sessionId = "session_id"
                case text
            }
        }
        let body = try await request.decode(
            as: SteerRequestBody.self, context: context)
        guard !body.sessionId.isEmpty else {
            throw AppError.invalidRequest("session_id must not be empty")
        }
        let queued = SteerQueue.shared.enqueue(
            sessionKey: body.sessionId, text: body.text)
        guard queued else {
            throw AppError.invalidRequest("text must not be empty")
        }
        return try Response.json(
            SteerResponse(
                sessionId: body.sessionId,
                queuedCount: SteerQueue.shared.pendingCount(
                    sessionKey: body.sessionId)))
    }

    // MARK: Authenticated Routes

    routes.post("/v1/chat/completions") { request, context in
        let chatRequest = try await request.decode(as: ChatCompletionRequest.self, context: context)
        guard !chatRequest.messages.isEmpty else {
            throw AppError.invalidRequest("Messages array must not be empty")
        }
        return try await chatCompletionsHandler(
            request: chatRequest,
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: metrics,
            sessionCompressor: sessionCompressor,
            semanticSearch: semanticSearch,
            messageBuilder: messageBuilder,
            logger: logger,
            toolsSurfaceEnforced: SettingsStore.shared.toolsSurfaceEnforce,
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            workspaceContextEnabled: WorkspaceContext.wireInstructionsEnabled(),
            cancellation: context.cancellation,
        )
    }

    routes.post("/v1/completions") { request, context in
        let completionRequest = try await request.decode(
            as: CompletionRequest.self, context: context)
        // No emptiness guard here: `completionsHandler` owns it, and it must own it, because
        // a token-id `prompt` decodes to an empty text list and the handler refuses THAT shape
        // by name before the empty-prompt 400. A guard duplicated here preempts that refusal.
        return try await completionsHandler(
            request: completionRequest,
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: metrics,
            logger: logger,
            cancellation: context.cancellation,
        )
    }

    /// Auto-routing endpoint (llm-server ``POST /v1`` convention).
    ///
    /// Some consumers (e.g. lm-evaluation-harness) POST directly to the base
    /// URL instead of a specific endpoint. This route inspects the request
    /// body: a top-level ``prompt`` key dispatches to ``POST /v1/completions``,
    /// otherwise to ``POST /v1/chat/completions``. Then reuses the exact same
    /// handler dispatch, so auth, guard, and wire behavior are identical to
    /// the explicit endpoints.
    routes.post("/v1") { request, context in
        let bodyBuffer = try await request.body.collect(upTo: 10 * 1024 * 1024)
        let data = Data(bodyBuffer.readableBytesView)
        // Sniff the dispatch key (a lightweight key-existence check, not a full
        // decode). Mirrors the llm-server handleAutoRoute contract.
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            // Malformed JSON is a client error: 400, not a 500 via raw SerializationError.
            throw AppError.invalidRequest("Body is not valid JSON")
        }
        if json["prompt"] != nil {
            // Decode failures (wrong prompt type, etc.) are 400, not 500 via raw DecodingError.
            guard
                let completionRequest = try? JSONDecoder().decode(
                    CompletionRequest.self, from: data)
            else {
                throw AppError.invalidRequest("Invalid CompletionsRequest JSON")
            }
            // Emptiness and the token-id shape are the handler's decision, not this
            // dispatcher's; guarding here would preempt the named token-id refusal.
            return try await completionsHandler(
                request: completionRequest,
                enginePool: enginePool,
                scheduler: scheduler,
                metrics: metrics,
                logger: logger,
                cancellation: context.cancellation,
            )
        }
        guard let chatRequest = try? JSONDecoder().decode(ChatCompletionRequest.self, from: data)
        else {
            throw AppError.invalidRequest("Invalid ChatCompletionRequest JSON")
        }
        guard !chatRequest.messages.isEmpty else {
            throw AppError.invalidRequest("Messages array must not be empty")
        }
        return try await chatCompletionsHandler(
            request: chatRequest,
            enginePool: enginePool,
            scheduler: scheduler,
            metrics: metrics,
            sessionCompressor: sessionCompressor,
            semanticSearch: semanticSearch,
            messageBuilder: messageBuilder,
            logger: logger,
            toolsSurfaceEnforced: SettingsStore.shared.toolsSurfaceEnforce,
            memoryRecallEnabled: SettingsStore.shared.memoryRecallEnabled,
            workspaceContextEnabled: WorkspaceContext.wireInstructionsEnabled(),
            cancellation: context.cancellation,
        )
    }

    /// `POST /v1/count-tokens`. How big is this request, on this model.
    ///
    /// Bodies accepted (see ``CountTokensRequest``): `prompt` (this server's
    /// original shape), `input` (OpenAI: string | `[String]` | `[{role,content}]`),
    /// `messages` + optional `system` (Anthropic). Live 10-13: only
    /// `{model, prompt}` decoded, so every OpenAI/Anthropic-style client got
    /// `400 Coding key `prompt` not found.` from the one endpoint whose job is
    /// to tell a client how big its request is.
    ///
    /// The count comes from the model's own chat template over the whole message
    /// list. A multi-turn conversation pays per-turn control tokens, which
    /// flattening every message into one user turn would under-count.
    routes.post("/v1/count-tokens") { request, context in
        let countRequest = try await request.decode(
            as: CountTokensRequest.self, context: context)
        guard countRequest.hasTextToCount else {
            throw AppError.invalidRequest(
                "Nothing to count: one of `messages`, `input`, or `prompt` must "
                    + "carry non-empty text (media-only parts are not countable)")
        }
        let countResponse = try await countTokensHandler(
            request: countRequest,
            enginePool: enginePool,
            logger: logger,
        )
        return try Response.json(countResponse)
    }

    // MARK: - Embeddings (OpenAI-compatible wire)

    /// POST /v1/embeddings. The app's local embedding capability
    /// (LFM2.5-Embedding-350M, width `EmbeddingService.embeddingDimension`) exposed to standard clients
    /// (RAG tools, vector DBs, langchain). Convergence with the P0
    /// truth-set principle: the SAME EmbeddingService actor behind both the
    /// GUI fire-and-forget path and this wire surface. One circuit breaker,
    /// one HF endpoint, no second unthrottled hammer. Breaker open →
    /// honest 503 (never a fabricated vector).
    routes.post("/v1/embeddings") { request, context in
        let embRequest = try await request.decode(
            as: EmbeddingsRequest.self, context: context)
        // The named model is consulted before anything runs, guard included: a name this
        // server does not serve as an embedder gets the refusal that names what does, never
        // the canonical embedder's vectors under a 200 (the mirror of `generationRefusal`
        // at the generation faces). An absent `model` means "accept what serves".
        if let refusal = EmbeddingService.embedRefusal(
            modelId: embRequest.model ?? "", usedEndpoint: "/v1/embeddings")
        {
            throw refusal
        }
        guard let semanticSearch else {
            throw AppError.engineUnavailable
        }
        let response = try await embeddingsHandler(
            request: embRequest, semanticSearch: semanticSearch)
        return try Response.json(response)
    }

    /// `POST /v1/decisions`. The Jev / System 1 decision API (typed choice | score | yes_no
    /// questions answered as label probabilities, no generation). The contract lives in
    /// `Wire/DecisionsWire.swift` and the scoring state in `Handlers/DecisionsHandler.swift`; the
    /// body is decoded here rather than by `request.decode(as:)` because the contract refuses an
    /// unknown field by name, which a synthesized `Decodable` cannot see.
    routes.post("/v1/decisions") { request, _ in
        let bodyBuffer = try await request.body.collect(upTo: 10 * 1024 * 1024)
        let decoded: DecisionsRequest
        do {
            decoded = try DecisionsRequest.decode(Data(bodyBuffer.readableBytesView))
        } catch let error as DecisionsValidationError {
            throw AppError.invalidRequest(error.description)
        }
        return try DecisionsHandler.handle(decoded)
    }

    // MARK: - LLM Lifecycle. Train + Evaluate

    routes.post("/v1/models/train") { request, context in
        let trainRequest = try await request.decode(as: TrainRequest.self, context: context)
        guard !trainRequest.model.isEmpty else {
            throw AppError.invalidRequest("model must not be empty")
        }
        return try await trainHandler(
            request: trainRequest,
            enginePool: enginePool,
            logger: logger,
        )
    }

    routes.post("/v1/models/evaluate") { request, context in
        let evalRequest = try await request.decode(as: EvalRequest.self, context: context)
        guard !evalRequest.model.isEmpty else {
            throw AppError.invalidRequest("model must not be empty")
        }
        return try await evaluateHandler(
            request: evalRequest,
            enginePool: enginePool,
            logger: logger,
        )
    }

    // MARK: Runtime Parameter Hot-Swap API

    // ONE choke for every route that takes a model id in the path (GET/PATCH/DELETE
    // sampling, GET kv-cache). Those routes capture a recursive wildcard, so the raw id
    // may hold slashes (the verbatim `org/name` `GET /v1/models` publishes) or still carry
    // `%2F` from a client that encoded it; decoding one more time lands both on the same
    // key. Resolve it to the CANONICAL storage key
    // = bare normalized id. Without this, `%2F` ids created ghost keys and
    // GET answered `nil → .default` while the real entry lived under another
    // key (live-observed 10-06: DELETE on %2F id 'reset' nothing. The flag
    // stayed True; GET answered fabricated defaults). Existence validated
    // against resolvableModelIds(). The same truth source the chat acquire
    // uses; prefixed forms (hf:/mscope:) are tolerated in, never stored.
    @Sendable func resolvedPathModelId(raw: String) async throws -> String {
        guard let decoded = raw.removingPercentEncoding else {
            throw AppError.invalidRequest("Invalid percent-encoding in model id")
        }
        let bare = ModelStore.normalizeModelId(decoded)
        if bare == EmbeddingService.canonicalModelId { return bare }
        let resolvable = await enginePool.resolvableModelIds()
        guard
            resolvable.contains(decoded) || resolvable.contains(bare)
                || resolvable.contains("hf:\(bare)") || resolvable.contains("mscope:\(bare)")
        else {
            throw AppError.modelNotFound(raw)
        }
        return bare
    }

    routes.get("/v1/models/**/sampling") { _, context in
        let modelId = try await resolvedPathModelId(
            raw: context.parameters.getCatchAll().joined(separator: "/"))
        let config = await enginePool.getSamplingConfig(modelId: modelId)
        let response = ModelSamplingResponse(config: config)
        return try Response.json(response)
    }

    routes.patch("/v1/models/**/sampling") { request, context in
        let modelId = try await resolvedPathModelId(
            raw: context.parameters.getCatchAll().joined(separator: "/"))
        let patch = try await request.decode(as: ModelSamplingPatch.self, context: context)
        // An out-of-domain knob here is not a bad turn, it is a bad state: the value is stored
        // and every later turn for that model inherits it. Refused by name, same rule and same
        // sentence as the chat wires.
        if let refusal = patch.numericDomainError() {
            throw refusal
        }
        // default_model must point at a CHAT model. The embedder is
        // resolvable but never chatable (chat route fast-400s it); making
        // it default would 400 every model-less request. Same truth source
        // as the chat gate: EmbeddingService.embedderModelIds.
        if patch.defaultModel == true, EmbeddingService.embedderModelIds.contains(modelId) {
            throw AppError.invalidRequest(
                "'\(modelId)' is an embedding model and cannot be the default chat model.")
        }
        // PATCH semantics: merge onto the existing config. A partial patch
        // must not silently wipe unrelated fields (full-replace semantics of
        // `toConfig()` over a fresh default would reset default_model,
        // penalties, context sizes to defaults on any single-field patch).
        let merged = patch.merged(onto: await enginePool.getSamplingConfig(modelId: modelId))
        await enginePool.updateSamplingConfig(modelId: modelId, config: merged)
        let updated = await enginePool.getSamplingConfig(modelId: modelId)
        let response = ModelSamplingResponse(config: updated)
        return try Response.json(response)
    }

    routes.delete("/v1/models/**/sampling") { _, context in
        let modelId = try await resolvedPathModelId(
            raw: context.parameters.getCatchAll().joined(separator: "/"))
        // Reset drops tuning knobs; the config-authored default re-seeds
        // inside the actor (reseedConfigDefaultIfNeeded). Single throat.
        await enginePool.resetSamplingConfig(modelId: modelId)
        let config = await enginePool.getSamplingConfig(modelId: modelId)
        let response = ModelSamplingResponse(config: config)
        return try Response.json(response)
    }

    routes.delete("/v1/models/sampling") { _, _ in
        await enginePool.resetAllSamplingConfig()
        let response = ModelSamplingResponse(config: .default)
        return try Response.json(response)
    }

    routes.get("/v1/models/**/kv-cache") { _, context in
        let modelId = try await resolvedPathModelId(
            raw: context.parameters.getCatchAll().joined(separator: "/"))
        let response = try await enginePool.kvCacheStatus(modelId: modelId)
        return try Response.json(response)
    }

    // `GET /v1/models/{model}`. The standard's retrieve (openai-openapi `openapi.json`
    // `/models/{model}`: get + delete; DELETE is scoped to fine-tuned cloud models and has
    // no local truth source here, so only GET registers). sglang ships the same retrieve
    // (`http_server.py:2089`: one ModelCard, unknown id → 404 `model_not_found`); vllm ships
    // only the list (`models/api_router.py:20`). This row is the standard card, not the
    // inventory row: the per-process delivery ledgers stay on the list, so this row claims
    // nothing they measure. Unknown ids reach 404 through `resolvedPathModelId`, the same
    // truth source the sampling routes and chat acquire use. Registered after every
    // `/v1/models/**/<tail>` route so the specific paths keep matching first.
    routes.get("/v1/models/**") { _, context in
        let id = try await resolvedPathModelId(
            raw: context.parameters.getCatchAll().joined(separator: "/"))
        var object = ModelObject(id: id)
        if id == EmbeddingService.canonicalModelId {
            object.capabilities = ["embed"]
            object.state = EmbeddingService.isLocallyCached ? "ready" : "download_required"
            object.maxModelLen = EmbeddingService.canonicalContextLength
            if object.maxModelLen != nil {
                object.maxModelLenBasis = ContextWindowSource.modelDefined.wireWord
            }
        } else {
            if let ready = ModelStore.discoverReady().first(
                where: { ModelStore.normalizeModelId($0.id) == id })
            {
                object.created = ModelRowClock.created(weightsDir: ready.weightsDir)
                object.vlm = ready.isVlm
                object.weightsDir = ready.weightsDir.path
            }
            let loadedState = await enginePool.listModels().first {
                ModelStore.normalizeModelId($0["id"] ?? "") == id
            }?["state"]
            let refusedHere = await enginePool.unsupportedLoadReasons().keys.contains {
                ModelStore.normalizeModelId($0) == id
            }
            object.state = loadedState ?? (refusedHere ? "unsupported" : "ready")
            let resolved = await enginePool.effectiveContextWindow(modelId: id)
            object.maxModelLen = resolved.tokens
            object.maxModelLenBasis = resolved.tokens == nil ? nil : resolved.source.wireWord
        }
        if let defaultId = await enginePool.defaultModelId(),
            ModelStore.normalizeModelId(defaultId) == id
        {
            object.defaultModel = true
        }
        return try Response.json(object)
    }

    // MARK: Model Download

    routes.post("/v1/models/download") { request, context in
        let downloadRequest = try await request.decode(
            as: DownloadModelRequest.self, context: context,
        )
        return try await modelDownloadHandler(
            request: downloadRequest,
            hfToken: hfToken,
            msToken: msToken,
            logger: logger,
        )
    }

    // MARK: Multimodal (camera / microphone / TTS)

    routes.post("/v1/multimodal/capture") { request, context in
        // The capture face is loopback-only (ruled 12-03): the refusal precedes body
        // decoding, so a remote caller never reaches the parser either.
        if let refusal = captureRemoteRefusal(peer: context.remoteAddress) {
            return try captureWireResponse(refusal)
        }
        let captureRequest = try await request.decode(
            as: CaptureRequest.self, context: context,
        )
        return try await multimodalCaptureHandler(
            request: captureRequest,
            logger: logger,
        )
    }

    routes.post("/v1/multimodal/speak") { request, context in
        let speakRequest = try await request.decode(
            as: SpeakRequest.self, context: context,
        )
        return try await multimodalSpeakHandler(
            request: speakRequest,
            logger: logger,
        )
    }

    routes.post("/v1/multimodal/status") { request, context in
        let statusRequest: StatusRequest? = try? await request.decode(
            as: StatusRequest.self, context: context,
        )
        return try await multimodalStatusHandler(
            request: statusRequest,
            logger: logger,
        )
    }

    // MARK: Audio transcription (speech -> text)

    /// OpenAI-compatible speech-to-text. Raw body (not `request.decode`) because the
    /// accepted shapes differ by Content-Type: multipart/form-data (OpenAI's shape) and
    /// JSON with base64 (extension). See `AudioTranscriptionHandler.swift`.
    routes.post("/v1/audio/transcriptions") { request, context in
        let contentType = request.headers[.contentType]
        let localeHint = request.headers[.acceptLanguage]
        let bodyBuffer: ByteBuffer
        do {
            bodyBuffer = try await request.body.collect(upTo: 25 * 1024 * 1024)
        } catch {
            throw AppError.invalidAudio(
                reason: "Request body is missing or exceeds the 25 MB audio cap")
        }
        return try await audioTranscriptionsHandler(
            contentType: contentType,
            body: Data(bodyBuffer.readableBytesView),
            localeHint: localeHint,
            logger: logger
        )
    }

    // MARK: MCP JSON-RPC Endpoint

    routes.post("/mcp") { request, _ in
        let bodyBuffer = try await request.body.collect(upTo: 64 * 1024)
        guard let message = String(data: Data(bodyBuffer.readableBytesView), encoding: .utf8) else {
            return Response(status: .badRequest)
        }
        guard let response = await mcpBridge.handleLine(message) else {
            return Response(status: .noContent)
        }
        let responseBuffer = ByteBuffer(data: Data(response.utf8))
        var headers: HTTPFields = [:]
        headers[.contentType] = "application/json"
        return Response(
            status: .ok,
            headers: headers,
            body: .init(contentsOf: [responseBuffer]),
        )
    }

    // MARK: Session Management API

    routes.get("/sessions") { request, _ in
        let limit = Int(request.uri.queryParameters["limit"] ?? "") ?? 100
        let modelFilter = request.uri.queryParameters["model"].map(String.init)
        do {
            let sessions = try await sessionCompressor.listSessions(
                modelId: modelFilter, limit: limit,
            )
            return try Response.json(sessions)
        } catch {
            throw AppError.inferenceFailed("Failed to list sessions: \(error)")
        }
    }

    routes.delete("/sessions/:id") { _, context in
        let idParam = try context.parameters.require("id")
        guard let id = Int64(idParam) else {
            throw AppError.invalidRequest("Invalid session ID: \(idParam)")
        }
        do {
            try await sessionCompressor.deleteSession(id)
            return try Response.json(SessionDeleteResponse(deleted: true, id: id))
        } catch {
            throw AppError.inferenceFailed("Failed to delete session: \(error)")
        }
    }

    routes.get("/sessions/:id/memory") { _, context in
        let idParam = try context.parameters.require("id")
        guard let id = Int64(idParam) else {
            throw AppError.invalidRequest("Invalid session ID: \(idParam)")
        }
        do {
            let messages = try await sessionCompressor.hotWindow(id)
            return try Response.json(MemoryResponse(session_id: id, messages: messages))
        } catch {
            throw AppError.inferenceFailed("Failed to load memory: \(error)")
        }
    }

    routes.get("/sessions/search") { request, _ in
        guard let q = request.uri.queryParameters["q"] else {
            throw AppError.invalidRequest("Missing 'q' query parameter")
        }
        let limit = Int(request.uri.queryParameters["limit"] ?? "") ?? 20
        let sessionId = request.uri.queryParameters["session"].flatMap { Int64($0) }
        do {
            let results = try await sessionCompressor.searchFTS5(
                query: String(q), sessionId: sessionId, limit: limit,
            )
            return try Response.json(results)
        } catch {
            throw AppError.inferenceFailed("Search failed: \(error)")
        }
    }

    // MARK: Skills API

    routes.get("/skills") { _, _ in
        let skillsList = await systemPromptBuilder.listSkills()
        return try Response.json(skillsList)
    }

    // MARK: OpenAPI contract

    // Rendered per request, never read from a file: the committed openapi.json is the same
    // bytes re-derived by `make openapi`, and a served copy that could go stale would be the
    // second home this repo keeps deleting. Open by design. Everything it discloses (route
    // set, auth scope) is already public on /v1/capabilities.
    routes.get("/openapi.json") { _, _ in
        let text = OpenAPIDocument.render()
        var headers: HTTPFields = [:]
        headers[.contentType] = "application/json"
        return Response(
            status: .ok,
            headers: headers,
            body: .init { writer in
                try await writer.write(ByteBuffer(string: text))
                try await writer.finish(nil)
            },
        )
    }

    // MARK: Metrics

    let metricsMiddleware = MetricsTrackingMiddleware<OCoreAIContext>(metrics: metrics)
    routes.add(middleware: metricsMiddleware)

    return routes
}

// MARK: - Metrics Tracking Middleware

struct MetricsTrackingMiddleware<Context: RequestContext>: RouterMiddleware {
    private let metrics: MetricsRegistry

    init(metrics: MetricsRegistry) {
        self.metrics = metrics
    }

    func handle(
        _ request: Request, context: Context,
        next: (Request, Context) async throws -> Response,
    ) async throws -> Response {
        let response = try await next(request, context)
        let status = response.status.code
        let path = String(request.uri.path.prefix { $0 != "?" })
        await metrics.incrementHTTPRequest(
            method: request.method.rawValue,
            path: path,
            status: status,
        )
        return response
    }
}

// MARK: - Health Response

struct HealthResponse: Codable {
    let status: String
    let timestamp: Int64
    let engineSummary: EngineSummary
}

/// ``GET /v1/perception`` response. Machine-readable honesty gauge for the
/// perception subsystem. Before this endpoint, verifying "voted lever ==
/// runtime behavior" required an LLM round-trip through observe_state; any
/// script/monitor on this machine now asserts it directly.
///
/// `votedEnabled` = persisted user vote (SettingsStore). `liveEnabled` =
/// the flag the running engine actually acts on (PerceptionEngine.channels).
/// `honest` is the invariant the whole cold-boot saga was about: the vote
/// the user cast IS the value in force. `latestFrameAgeSec` proves the
/// channel isn't just flag-true but actually flowing (nil = no frame yet).
struct PerceptionGaugeResponse: Codable {
    struct ChannelGauge: Codable {
        let votedEnabled: Bool?
        let liveEnabled: Bool
        let latestFrameAgeSec: Double?
        let honest: Bool
    }
    let masterVoted: Bool
    let engineRunning: Bool
    /// Master-vote vs engine-running honesty: running iff voted (or the
    /// documented boot path has not yet fired within a cycle).
    let bootHonest: Bool
    let powerProfile: String
    let channels: [String: ChannelGauge]
    let timestamp: Int64
}

/// ``GET /ready`` response. Readiness state of the inference path.
///
/// `ready` when no session is generating (work can be accepted);
/// `busy` when at least one session is mid-generation.
struct ReadyResponse: Codable {
    let status: String
    let timestamp: Int64
    let activeSessions: Int
    let loadedModels: Int
}

/// ``GET /v1/stats`` response. Structured inference counters/gauges.
///
/// JSON twin of ``GET /metrics`` (Prometheus text). Field names follow the
/// llm-server ``GET /v1/stats`` convention; values come from
/// ``MetricsRegistry`` (same source as Prometheus, different wire shape).
struct StatsResponse: Codable {
    let totalRequests: UInt64
    let totalPromptTokens: UInt64
    let totalGeneratedTokens: UInt64
    let totalInferenceSeconds: Double
    let avgInferenceSeconds: Double
    let ttfbSampleCount: UInt64
    let avgTTFBSeconds: Double
    let activeSessions: Int
    let loadedModels: Int
    let timestamp: Int64
}

struct EngineSummary: Codable {
    let loadedModels: Int
    let activeSessions: Int
    let modelIds: [String]
    let gpuCacheGB: Double
    let specializedModels: Int

    init(
        loadedModels: Int, activeSessions: Int, modelIds: [String] = [], gpuCacheGB: Double,
        specializedModels: Int = 0
    ) {
        self.loadedModels = loadedModels
        self.activeSessions = activeSessions
        self.modelIds = modelIds
        self.gpuCacheGB = gpuCacheGB
        self.specializedModels = specializedModels
    }
}

// MARK: - Session API Response Types

struct MemoryResponse: Codable {
    let session_id: Int64
    let messages: [MessageModel]
}

struct SessionDeleteResponse: Codable {
    let deleted: Bool
    let id: Int64
}

/// `POST /v1/steer` response. Echoes the queue truth after accept.
/// Wire: `{"session_id": …, "queued_count": N}` (snake_case on the wire,
/// consistent with the OpenAI-compatible surface; decoder is snake_case).
struct SteerResponse: Codable {
    let sessionId: String
    let queuedCount: Int

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case queuedCount = "queued_count"
    }
}

// MARK: - Model List Response (OpenAI-Compatible)

struct ModelListResponse: Codable {
    var object: String = "list"
    var data: [ModelObject]
}

/// `state` / `vlm` / `weightsDir` 是 ocoreai 扩展字段,OpenAI 兼容客户端忽略即可。
///
/// 客户端拿这些 id 直接发 chat:MLX 模型已实证, `loadModel` → ModelScope
/// 本地缓存短路在 `~/.ocoreai/models/<org>/<name>/` 平级根命中,秒级加载。
/// The embedder row's one home for the merge decision: fold, never duplicate. A row whose
/// normalized id equals the canonical embedder id absorbs `capabilities: ["embed"]` (and the
/// declared window only where the disk row does not carry one); with no such row the synthetic
/// one is appended so `/v1/embeddings` stays discoverable. `ModelsWireShapeTests` holds the arms.
func publishEmbedderCapability(into objects: inout [ModelObject], embedderRow: ModelObject) {
    let want = ModelStore.normalizeModelId(embedderRow.id)
    if let existing = objects.firstIndex(where: { ModelStore.normalizeModelId($0.id) == want }) {
        objects[existing].capabilities = ["embed"]
        if objects[existing].maxModelLen == nil {
            objects[existing].maxModelLen = embedderRow.maxModelLen
            objects[existing].maxModelLenBasis = embedderRow.maxModelLenBasis
        }
    } else {
        objects.append(embedderRow)
    }
}

struct ModelObject: Codable {
    var id: String
    var object: String = "model"
    /// Epoch seconds a caller may treat as stable across polls. Two sources, both measured:
    /// the weights directory's own creation date where the row has one on disk, else the instant
    /// this process first published a row (`ModelRowClock`). The two references stamp
    /// `int(time.time())` at list time (`sglang/python/sglang/srt/entrypoints/openai/protocol.py:90`,
    /// `vllm/vllm/entrypoints/serve/engine/protocol.py:108`), which makes the same model look
    /// newer on every poll; ours is a fact about the row.
    var created: Int = ModelRowClock.created(weightsDir: nil)
    /// OpenAI's own key, not this object's camelCase. The one field on this row whose spelling
    /// is the spec's: both references publish `owned_by` (cites above) and `openai-python`'s
    /// `Model` reads that name, so a camelCase rename leaves a spec field simply absent for
    /// that client. Every other key here stays camelCase (`weightsDir` is pinned by
    /// `ModelsWireShapeTests`); shape is per-object, spelling of a spec field is not.
    var ownedBy: String = "ocoreai"
    var state: String? = nil
    var vlm: Bool? = nil
    var weightsDir: String? = nil
    /// ocoreai extension: machine-readable capability tags so standard
    /// OpenAI clients can route correctly (`["embed"]` → call /v1/embeddings,
    /// never /v1/chat/completions). Absent = chat model (default).
    var capabilities: [String]? = nil
    /// ocoreai extension: this model is the server-wide default. A chat
    /// request that omits `model` resolves here. Exactly one entry is
    /// flagged at most; absent everywhere means no resolvable default is
    /// configured. Discoverable so clients don't guess via trial requests.
    /// camelCase like every other key THIS object emits (`weightsDir` is
    /// pinned camelCase by ModelsWireShapeTests). PATCH inputs are a
    /// different object and use snake_case there; shape is per-object.
    var defaultModel: Bool? = nil
    /// Served context window in tokens: the ceiling for prompt+completion THIS server
    /// enforces, read from `EnginePool.effectiveContextWindow` (a runtime re-cap wins over
    /// the checkpoint's declaration), never a server-side guess; unknown → field omitted
    /// (unknown ≠ 0). Clients size prompts from this instead of trial-request probing
    /// (same discoverability contract as `capabilities` / `defaultModel`).
    /// It was not always the enforced number: 11-28 measured `max_model_len: 131072` published
    /// while the wall refused at `cap: 4096`. The key is now filled from the same resolver the
    /// wall reads, which is also the references' dialect: `vllm/.../openai/models/serving.py:64-66`
    /// fills it from `model_config.max_model_len`, the CONFIGURED serving limit (read 11-30);
    /// `sglang/python/sglang/srt/entrypoints/openai/protocol.py:94` names it the same. The
    /// older `contextLength` alias left the wire on its one-release promise; `ModelsWireShapeTests`
    /// and probe 03 keep the retired key off.
    var maxModelLen: Int? = nil
    /// Which claim justifies `max_model_len`: `requested` (an operator set the cap — Params
    /// sheet or `PATCH .../sampling` — and the wall enforces that number), `model_defined`
    /// (the number is what the checkpoint declares). Absent exactly when `max_model_len` is
    /// absent. No references field: our server can be re-capped at runtime, and the field that
    /// clients budget against must say whether it is a serving promise or a declared ceiling
    /// (`ContextWindowSource.wireWord`; probe 03 ties both spellings to a live re-cap).
    var maxModelLenBasis: String? = nil
    /// ocoreai extension: what THIS server has measured with video, in a closed
    /// vocabulary, `delivered` (a turn carrying video parts completed against this
    /// model in this process) or `not_observed` (nothing has yet, which is NOT a
    /// statement that the model cannot see video). Never inferred from a config key:
    /// video support is per-checkpoint (`Gemma4Processor` reads `input.videos`,
    /// `Gemma4UnifiedProcessor` does not), and only a completed turn settles it.
    /// See `VideoDeliveryLedger` and probe 08 §4.
    var videoInput: String? = nil
    /// Evidence behind `videoInput` when it is `delivered`: turns, parts and the last
    /// prompt size, so the claim ships with how it was earned.
    var videoEvidence: String? = nil
    /// ocoreai extension: whether a `tools`-declaring request against this model ever
    /// came back as structured `tool_calls` here, `parsed`, `prose_only` (the call
    /// stayed in the answer text), or `not_observed` (no declaring turn yet, which is
    /// NOT a statement that this model cannot call functions). Measured, never inferred
    /// from an architecture name; see `ToolCallDeliveryLedger` and probe 11.
    var toolCallDelivery: String? = nil
    /// Evidence behind `toolCallDelivery`: declaring turns, delivered calls, and the
    /// names that actually came back.
    var toolCallEvidence: String? = nil
    /// ocoreai extension: whether a `reasoning_effort` the caller sends can reach this
    /// checkpoint at all, `honored` (its own chat template read the kwarg), `template_ignores`
    /// (measured: the rendered prompt is identical with and without it, so the word is dropped
    /// before generation and a chat request asking for it gets 400), or `not_observed`
    /// (this process never rendered this checkpoint with the kwarg. NOT a statement that the
    /// model cannot honor it). Measured by rendering at load, never read off a config key;
    /// see `ReasoningEffortLedger` and probe 38.
    var reasoningEffort: String? = nil
    /// ocoreai extension: present ONLY on a row whose `state` is `"loading"`, and then only with
    /// numbers this process actually measured. How long the load has been running, and the
    /// bytes if a hub transfer is in flight (`ModelLoadProgress`). Absent on every ready row, and
    /// absent on a loading row the pool holds no clock for, so the surface cannot imply progress
    /// it has not seen. This is the field a caller polls while a 503 `model_loading` tells it to
    /// wait: the cold first run fetches 3.55 GB at ~4.5 MB/s (794 s, 11-01(101)) and that number
    /// was previously nowhere on the wire.
    var loadProgress: ModelLoadProgress? = nil

    /// Written out rather than synthesized for one key: `owned_by`. Listing every field is the
    /// hazard, and `ModelsWireShapeTests.modelRowCarriesEveryStoredProperty` closes it, that
    /// test reflects the struct and fails if a stored property stops reaching the wire.
    enum CodingKeys: String, CodingKey {
        case id, object, created
        case ownedBy = "owned_by"
        case state, vlm, weightsDir, capabilities, defaultModel
        case maxModelLen = "max_model_len"
        case maxModelLenBasis = "max_model_len_basis"
        case videoInput, videoEvidence, toolCallDelivery, toolCallEvidence
        case reasoningEffort, loadProgress
    }
}

/// Where a `/v1/models` row's `created` comes from. Kept apart from the DTO so the DTO cannot
/// reach for a clock of its own: `now` at list time is the reference stacks' choice and it is a
/// number about the poll, not the model.
enum ModelRowClock {
    /// Fixed the first time this process publishes a row, then reused, so a client that caches
    /// `created` is not told the model changed. Rows with no directory on disk (loaded but not
    /// discovered by the disk scan, the embedder before its first cache) have no earlier honest
    /// instant to name: it is when this server came to know them.
    static let firstRowEpochSeconds = Int(Date().timeIntervalSince1970)

    /// The weights directory's creation date where it exists, `firstRowEpochSeconds` otherwise.
    /// A directory that reports no creation date (a filesystem that does not store one) falls to
    /// the same fallback rather than to 0, which a client reads as 1970.
    static func created(weightsDir: URL?) -> Int {
        guard let dir = weightsDir else { return firstRowEpochSeconds }
        let attributes = try? FileManager.default.attributesOfItem(atPath: dir.path)
        if let created = (attributes?[.creationDate]) as? Date {
            return Int(created.timeIntervalSince1970)
        }
        if let modified = (attributes?[.modificationDate]) as? Date {
            return Int(modified.timeIntervalSince1970)
        }
        return firstRowEpochSeconds
    }
}

// MARK: - Count Tokens Request/Response

/// `POST /v1/count-tokens` request, `model` plus ONE of the three
/// spec-legal ways to say "this prompt":
///
/// | shape | client convention |
/// |---|---|
/// | `{model, prompt}` | this server's original shape (plain string) |
/// | `{model, input}` | OpenAI. String, `[String]`, or `[{role,content}]` |
/// | `{model, messages, system?}` | Anthropic. Message list, system beside it |
///
/// Precedence when a body carries more than one: `messages` → `input` → `prompt`
/// (the most specific description of the prompt wins).
///
/// Hand-decoded on purpose: `{model, prompt}` alone answered
/// `400 Coding key `prompt` not found.` for spec-legal `messages`/`input`
/// bodies (live 10-13), and an unrecognizable `input` shape should name what it
/// expected rather than fall through to "missing prompt".
struct CountTokensRequest: Decodable {
    let model: String

    /// The prompt as a message list, normalized from whichever field arrived.
    /// A bare string becomes one user turn. The pre-existing contract, so
    /// clients already calling this endpoint see identical counts.
    let messages: [Message]

    /// Whether anything here is countable at all (media-only ≠ countable).
    var hasTextToCount: Bool {
        messages.contains { !$0.textContent().isEmpty }
    }

    enum CodingKeys: String, CodingKey {
        case model, prompt, input, messages, system
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(String.self, forKey: .model)

        var list: [Message] = []
        if let chatMessages = try? container.decode([Message].self, forKey: .messages),
            !chatMessages.isEmpty
        {
            // Anthropic keeps the system prompt outside `messages`; the model
            // still reads it, so it counts as part of the prompt.
            let systemText =
                (try? container.decodeIfPresent(AnthropicSystemContent.self, forKey: .system))?
                .text ?? ""
            list =
                systemText.isEmpty
                ? chatMessages
                : [Message(role: "system", content: .text(systemText))] + chatMessages
        } else if let input = try? container.decode(CountTokensInput.self, forKey: .input) {
            switch input {
            case .text(let text):
                list = [Message(role: "user", content: .text(text))]
            case .texts(let parts):
                list = [Message(role: "user", content: .text(parts.joined(separator: "\n")))]
            case .messages(let inputMessages):
                list = inputMessages
            }
        } else if let prompt = try? container.decode(String.self, forKey: .prompt) {
            list = [Message(role: "user", content: .text(prompt))]
        }
        messages = list
    }
}

/// Polymorphic OpenAI `input`: string | `[String]` | `[{role, content}]`.
///
/// Order matters: `[{role,content}]` fails to decode as `[String]`, and
/// `["a","b"]` fails as `[Message]` (`role` is required), so the two array
/// forms cannot be confused, and anything else throws with the shapes named.
enum CountTokensInput: Decodable {
    case text(String)
    case texts([String])
    case messages([Message])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let messages = try? container.decode([Message].self) {
            self = .messages(messages)
        } else if let texts = try? container.decode([String].self) {
            self = .texts(texts)
        } else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: container.codingPath,
                    debugDescription:
                        "`input` must be a string, an array of strings, "
                        + "or an array of {role, content} messages",
                ))
        }
    }
}

struct CountTokensResponse: Codable {
    let model: String
    let tokenCount: Int

    /// Where the number came from: `real` = the model's own tokenizer (chat
    /// template included), `heuristic` = the CJK-aware byte estimate used by
    /// `usage.prompt_tokens` when no tokenizer is registered for this model.
    /// Same vocabulary as `GET /v1/capabilities` → `tokenizerBackend`, so a
    /// client can tell an estimate from a token-exact count without guessing,
    /// the rule this repo learned when a stubbed tokenizer reported real counts
    /// (AGENTS.md → "A stub that replaces a real component must be detectable").
    let tokenizerBackend: String

    enum CodingKeys: String, CodingKey {
        case model
        case tokenCount = "prompt_tokens"
        case tokenizerBackend = "tokenizer_backend"
    }
}

// MARK: - Count Tokens Handler

func countTokensHandler(
    request: CountTokensRequest,
    enginePool: EnginePool,
    logger: Logger,
) async throws -> CountTokensResponse {
    let counted = try await countPromptTokens(
        request.messages,
        modelId: request.model,
        enginePool: enginePool,
        logger: logger,
    )
    return CountTokensResponse(
        model: request.model,
        tokenCount: counted.count,
        tokenizerBackend: counted.backend,
    )
}

/// Count a prompt against a model, and say honestly where the number came from.
///
/// `EnginePool.tokenize` throws `modelNotFound` when the model has no tokenizer
/// registered. A *tokenizer* miss wearing a *model* error, which is exactly
/// what made `/v1/count-tokens` deny models that `GET /v1/models` listed as
/// ready (10-12). Counting is a budget utility, so an estimate answers here
/// instead of a 404, and `backend` labels it.
func countPromptTokens(
    _ messages: [Message],
    modelId: String,
    enginePool: EnginePool,
    logger: Logger,
    tools: [[String: any Sendable]]? = nil,
) async throws -> (count: Int, backend: String) {
    let handle = try await enginePool.acquire(model: modelId)
    defer { Task { await handle.release() } }

    do {
        let tokens = try await handle.tokenize(messages: messages, tools: tools)
        return (tokens.count, "real")
    } catch {
        logger.warning(
            "Token count for \(modelId) fell back to the byte heuristic — \(error.localizedDescription)"
        )
        return (TokenEstimate.promptTokens(messages), "heuristic")
    }
}

// MARK: - Embeddings (OpenAI-compatible)

/// OpenAI `POST /v1/embeddings` request. `input` is polymorphic
/// (string | [string] | [int] | [[int]]) upstream; accepted forms here:
/// string + string array. Token-array inputs are rejected with a clear 400
/// rather than silently re-tokenized (pre-token ids from a foreign tokenizer
/// would produce garbage vectors against the LFM embedding tokenizer,
/// honest reject beats garbage output).
struct EmbeddingsRequest: Codable {
    let model: String?
    let input: EmbeddingsInput
    /// OpenAI spec enum `float | base64` (default `float`). Parsed because a request field the
    /// wire accepts but reinterprets is the surface claiming more than the engine delivered.
    let encodingFormat: String?
    /// Spec: supported "only on text-embedding-3 and later models". This embedder is not one,
    /// and a request for a narrower vector is refused (`embeddingsWireEncoding`), never truncated.
    let dimensions: Int?
    let user: String?

    enum CodingKeys: String, CodingKey {
        case model, input
        case encodingFormat = "encoding_format"
        case dimensions
        case user
    }
}

/// Which wire shape the `data[].embedding` field carries: a float array, or base64 of the
/// contiguous little-endian float32 bytes (the OpenAI spec's second shape,
/// `Embedding.embedding` is `anyOf: [array<float>, string(base64)]` in `openai/openai-openapi`).
enum EmbeddingsEncoding: Equatable, Sendable {
    case float
    case base64
}

/// Pure so both refusals are decidable without the embedder's weights. Absent or `"float"` keeps
/// today's float array; `"base64"` gets the spec's base64 string; any other word is a named 400.
/// A `dimensions` this embedder cannot answer is refused the same way rather than silently
/// reinterpreted. The shape every comparator that implements these fields ships (ollama
/// refuses an unknown format in `middleware/openai.go:409-410`, sglang in
/// `serving_embedding.py:46-49`), Rapid-MLX truncates then re-normalizes
/// (`routes/embeddings.py:303-321`). We refuse instead, since nothing measured here says this
/// embedder's cosine tolerates truncation).
func embeddingsWireEncoding(
    encodingFormat: String?,
    dimensions: Int?,
    nativeDimension: Int,
    modelName: String
) throws -> EmbeddingsEncoding {
    let format = encodingFormat ?? "float"
    guard format == "float" || format == "base64" else {
        throw AppError.invalidRequest(
            "encoding_format must be 'float' or 'base64' (got '\(format)')")
    }
    if let dimensions {
        guard dimensions >= 1 else {
            throw AppError.invalidRequest(
                "dimensions must be an integer >= 1 (got \(dimensions))")
        }
        guard dimensions == nativeDimension else {
            throw AppError.invalidRequest(
                "dimensions=\(dimensions) is not supported by \(modelName): its embeddings are "
                    + "\(nativeDimension)-dim. Omit 'dimensions' for the full vector.")
        }
    }
    return format == "base64" ? .base64 : .float
}

/// Polymorphic input field: single string or array of strings. Decodes
/// raw JSON ([.string, .array]) without requiring clients to normalize.
enum EmbeddingsInput: Codable {
    case text(String)
    case texts([String])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            self = .text(s)
        } else if let a = try? c.decode([String].self) {
            self = .texts(a)
        } else {
            throw DecodingError.dataCorruptedError(
                in: c,
                debugDescription:
                    "input must be a string or an array of strings (token-id arrays are not accepted)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .texts(let a): try c.encode(a)
        }
    }

    var texts: [String] {
        switch self {
        case .text(let s): [s]
        case .texts(let a): a
        }
    }
}

/// One `data[]` element. The base64 shape rides the SAME `embedding` key as a string, not a
/// `b64_json` field: that is what the fetched spec says (`Embedding.embedding` =
/// `anyOf: [array<float>, string(base64)]`, `openai/openai-openapi openapi.yaml` ~:51627), and
/// every comparator that implements `encoding_format` puts the string there. Ollama
/// `openai/openai.go:533-549`, vllm `pooling/embed/protocol.py:206-209` (its own example decodes
/// `data["embedding"]`, `embedding_requests_base64_online.py:56`), sglang `EmbeddingObject`,
/// Rapid-MLX `EmbeddingData`. (`b64_json` exists in the spec, but only on images.)
struct EmbeddingDatum: Codable, Equatable {
    let object: String  // "embedding"
    let index: Int

    enum Payload: Equatable, Sendable {
        case floats([Float])
        case base64(String)
    }
    let payload: Payload

    init(object: String, index: Int, embedding: [Float]) {
        self.object = object
        self.index = index
        payload = .floats(embedding)
    }

    init(object: String, index: Int, base64: String) {
        self.object = object
        self.index = index
        payload = .base64(base64)
    }

    /// base64 of the contiguous LITTLE-ENDIAN float32 bytes. The spec's base64 shape. Packed from
    /// each value's `bitPattern` rather than re-emitting the resident blob, so the wire never
    /// inherits the host's byte order (sglang's explicit `<Nf` pack, `serving_embedding.py:275-279`).
    /// `bitPattern.littleEndian` over `Float.littleEndian`: the byte-swap property on a floating
    /// type is newer than the CLT compiler this repo also builds against, and a wire format must
    /// not depend on which toolchain produced it.
    static func base64Embedding(of floats: [Float]) -> String {
        var bytes = Data(capacity: floats.count * MemoryLayout<Float>.size)
        for value in floats {
            var littleEndianBits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &littleEndianBits) { bytes.append(contentsOf: $0) }
        }
        return bytes.base64EncodedString()
    }

    private enum CodingKeys: String, CodingKey {
        case object, index, embedding
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(object, forKey: .object)
        try c.encode(index, forKey: .index)
        switch payload {
        case .floats(let floats): try c.encode(floats, forKey: .embedding)
        case .base64(let string): try c.encode(string, forKey: .embedding)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        object = try c.decode(String.self, forKey: .object)
        index = try c.decode(Int.self, forKey: .index)
        if let floats = try? c.decode([Float].self, forKey: .embedding) {
            payload = .floats(floats)
        } else {
            payload = .base64(try c.decode(String.self, forKey: .embedding))
        }
    }
}

struct EmbeddingsUsage: Codable {
    let promptTokens: Int
    let totalTokens: Int

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case totalTokens = "total_tokens"
    }
}

struct EmbeddingsResponse: Codable {
    let object: String  // "list"
    let data: [EmbeddingDatum]
    let model: String
    let usage: EmbeddingsUsage
}

// MARK: - Embeddings Handler

/// Embed via the shared EmbeddingService actor (one breaker / one endpoint).
/// The response `model` field reports the ACTUAL embedder that ran
/// (LFM2.5-Embedding-350M-4bit), not an echo of the request. Truthful wire
/// (a client choosing "text-embedding-ada-002" must not be told it got it).
func embeddingsHandler(
    request: EmbeddingsRequest,
    semanticSearch: SemanticSearch,
) async throws -> EmbeddingsResponse {
    let encoding = try embeddingsWireEncoding(
        encodingFormat: request.encodingFormat,
        dimensions: request.dimensions,
        nativeDimension: EmbeddingService.embeddingDimension,
        modelName: EmbeddingService.canonicalModelId)

    let texts = request.input.texts
    guard !texts.isEmpty else {
        throw AppError.invalidRequest("input must not be empty")
    }
    guard texts.allSatisfy({ !$0.isEmpty }) else {
        throw AppError.invalidRequest("input entries must not be empty strings")
    }

    let (datas, tokenCounts): ([Data], [Int])
    do {
        (datas, tokenCounts) = try await semanticSearch.embedTextsDetailed(texts)
    } catch {
        // Breaker open / load failure: surface as 503 with the underlying
        // reason logged. The client can distinguish retry-later from never.
        EmbeddingService.logger.warning(
            "embeddings wire request failed offline-degraded: \(error.localizedDescription)")
        throw AppError.engineUnavailable
    }

    let data = datas.enumerated().map { (i, d) -> EmbeddingDatum in
        // The embedder's float32 blobs, read in the shape the caller asked for: float array,
        // or base64 of the same values packed little-endian (OpenAI wire shapes).
        let floats = d.withUnsafeBytes { buf in
            [Float](buf.bindMemory(to: Float.self))
        }
        switch encoding {
        case .float:
            return EmbeddingDatum(object: "embedding", index: i, embedding: floats)
        case .base64:
            return EmbeddingDatum(
                object: "embedding", index: i,
                base64: EmbeddingDatum.base64Embedding(of: floats))
        }
    }
    let total = tokenCounts.reduce(0, +)
    return EmbeddingsResponse(
        object: "list",
        data: data,
        model: EmbeddingService.canonicalModelId,
        usage: EmbeddingsUsage(promptTokens: total, totalTokens: total)
    )
}
