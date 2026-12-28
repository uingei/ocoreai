// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// EnginePool.swift. The engine-pool orchestration actor: state, initialization, model
/// loading, session acquire/release, tokenization, inspection, shutdown. Inference execution
/// is the same actor's extension in `EngineInference.swift`.

import Atomics
import Foundation
import Logging
import MLXLLM
import MLXLMCommon
import MLXVLM

#if canImport(CoreAI)
import CoreAI
#endif

#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import MLXFoundationModels
import FoundationModels
#endif

/// A hub repo id the request layer hands to the pool: "hf:org/model",
/// "mscope:org/model", or bare "org/model". Distinguished from local file
/// paths (which contain '/'. Absolute "/a/b" or relative "a/b/model.safetensors").
/// Pure shape check, shared by every build so the routing decision is
/// always unit-testable.
func isHubModelIdentifier(_ modelId: String) -> Bool {
    if modelId.hasPrefix("hf:") || modelId.hasPrefix("mscope:") { return true }
    let slash = modelId.firstIndex(of: "/")
    guard let slash else { return false }
    // Exactly one '/' segment ⇒ "org/model"; two or more ⇒ file path.
    return !modelId[modelId.index(after: slash)...].contains("/")
}

/// A model id that is structurally unresolvable: neither a valid hub repo id
/// (both hubs require org/name. A bare name like "gemma-4e2b" exists on
/// neither) nor a local model (no ready weights dir, no file at the given
/// path). Used by ``EnginePool.loadModel`` to throw ``AppError.modelNotFound``
/// (HTTP 404) before spending config+download attempts whose failure used to
/// surface as 503 "Engine unavailable". A transient/retry code that made
/// clients retry forever on what is a permanent client error.
func structurallyUnresolvableModelId(_ modelId: String) -> Bool {
    guard !isHubModelIdentifier(modelId) else { return false }
    if MLXModelLoader.readyWeightsDir(for: modelId) != nil { return false }
    let localPath = (modelId as NSString).expandingTildeInPath
    if localPath.hasPrefix("/"),
        FileManager.default.fileExists(atPath: localPath)
    {
        return false
    }
    return true
}

/// The upstream model factory's permanent architecture refusals, in the framework's
/// own words, or nil for any error that might succeed on another attempt. A refused
/// `model_type` repeats identically, so the caller memoizes it, fails later attempts
/// fast, and answers 400 `model_unsupported` instead of the catch-all 503 that made
/// clients retry forever (same permanent-client-error rationale as
/// ``structurallyUnresolvableModelId``; measured 12-09 with an MTP drafter-only
/// checkpoint requested as a chat target).
func permanentModelTypeRefusal(_ error: Error) -> String? {
    guard let factoryError = error as? ModelFactoryError else { return nil }
    switch factoryError {
    case .unsupportedModelType, .unsupportedProcessorType:
        return factoryError.localizedDescription
    default:
        return nil
    }
}

/// The on-disk weights directory for a local model id. An absolute or `~/`
/// path to an existing directory. A filesystem path is NOT a hub repo id: a
/// hub config fetch 404s on it, and the macOS-27 FM load route calls
/// `loadFromHub` directly, so the failure surfaces as 503 "Engine
/// unavailable" (transient/retry) on a permanent client error. Non-nil ⇒
/// load from disk; nil ⇒ hub routing.
func localWeightsDirectory(for modelId: String) -> URL? {
    let path = (modelId as NSString).expandingTildeInPath
    guard path.hasPrefix("/") || path.hasPrefix("~"),
        FileManager.default.fileExists(atPath: path + "/")
    else { return nil }
    return URL(fileURLWithPath: path)
}

/// Build the CoreAI engine `configData` from a bundle's `metadata.json`
/// (`language.vocab_size` / `language.max_context_length`), serialized into the
/// FLAT shape `InternalModelConfig.parseModelConfig` already decodes
/// (`vocab_size`/`max_context_length`/`name` top-level).
///
/// Mirrors upstream coreai-models `llm-runner` L504-508: `ModelConfig(
/// vocabSize: bundle.vocabSize, maxContextLength: bundle.maxContextLength)`.
/// The LLM export's `language` section is the source of truth. A hardcoded
/// default colliding with the asset's real logit dimension is a hard fault in
/// CoreAIRuntime (observed: `Shape at dimension 2 of 32768 is not a valid
/// substitution for source shape 151936`), so these two integers must come
/// from the bundle.
/// `nil` when no readable `language` section is found on this platform. The
/// caller keeps its previous fallback.
///
/// Pure filesystem/JSON: no CoreAI imports, unit-testable on every build.
func coreAIConfigData(from directory: URL) -> Data? {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
        return nil
    }
    // The bundle ROOT (metadata.json + tokenizer/ + <name>.aimodel/) is the
    // `coreai.llm.export` surface that carries the `language` section; a
    // direct-asset path (`<name>.aimodel`) may sit one level deeper. Check
    // both, first hit wins.
    let candidates: [URL]
    if directory.pathExtension == "aimodel" || directory.pathExtension == "aimodelc" {
        candidates = [directory.deletingLastPathComponent(), directory]
    } else {
        candidates = [directory]
    }
    for dir in candidates {
        let metaURL = dir.appendingPathComponent("metadata.json")
        guard let meta = try? Data(contentsOf: metaURL),
            let obj = try? JSONSerialization.jsonObject(with: meta),
            let dict = obj as? [String: Any],
            let language = dict["language"] as? [String: Any],
            let vocabSize = language["vocab_size"] as? Int,
            vocabSize > 0
        else { continue }
        let maxContextLength = (language["max_context_length"] as? Int) ?? 32_768
        let name = (dict["name"] as? String) ?? directory.lastPathComponent
        let flat: [String: Any] = [
            "name": name,
            "vocab_size": vocabSize,
            "max_context_length": maxContextLength,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: flat) {
            return data
        }
    }
    return nil
}

/// Resolve a model id to the local directory that carries a CoreAI
/// `.aimodel`/`.aimodelc` asset. Sole owner of the id→dir resolution for the
/// CoreAI gate AND the load path that consumes its result (gate and load can
/// never disagree about whether a model is CoreAI-local).
///
/// Accepted shapes (all must end in a real asset dir; absence ⇒ `nil`):
///   1) absolute or `~`-relative local path. Any depth;
///   2) root-relative id (`org/model` …) under `ModelStore.root`. The
///      `/v1/models` canonical id, the same `org/model` shape as an MLX id.
///
/// Rejected: `hf:`/`mscope:` hub prefixes (hub routes are downloads, and the
/// flat hub layout has no `org/name` dirs. A same-named dir under root is how
/// the CoreAI model store is laid out), empty ids, and anything without a
/// resolvable CoreAI asset.
///
/// Pure filesystem: no CoreAI imports, unit-testable on every build.
func localCoreAIModelDir(for modelId: String) -> String? {
    if modelId.isEmpty { return nil }
    if modelId.hasPrefix("hf:") || modelId.hasPrefix("mscope:") { return nil }
    let path = (modelId as NSString).expandingTildeInPath
    let candidates: [String]
    if path.hasPrefix("/") {
        // Shape 1: already a filesystem path (absolute or /-relative from tilde).
        candidates = [path]
    } else {
        // Shape 2: the canonical root-relative id.
        candidates = [ModelStore.root.appendingPathComponent(path).path]
    }
    for candidate in candidates {
        if ModelStore.hasCoreAIAsset(at: URL(fileURLWithPath: candidate)) {
            return candidate
        }
    }
    return nil
}

/// Convert ContentPolymorphic to String for tokenization input.
/// - Returns: (text to tokenize, count of non-text parts silently dropped)
func contentToString(_ content: ContentPolymorphic?) -> (String, Int) {
    guard let content else { return ("", 0) }
    switch content {
    case .text(let s): return (s, 0)
    case .parts(let parts):
        let texts = parts.compactMap(\.text)
        let dropped = parts.count - texts.count
        return (texts.joined(separator: " "), dropped)
    }
}

/// The chat-template dict the count seam renders for one wire message, keyed the way the
/// engine feed keys it (upstream `MessageGenerator.addToolMetadata`). A `(role, content)`
/// pair alone drops the tool pairing, and a template that correlates calls to results then
/// renders no exchange at all: measured 11-29, 892 counted for a prompt the engine itself
/// prefilled at 2 781. An assistant run adds `tool_calls` (arguments as the parsed object,
/// the feed's shape); a result adds `tool_call_id`/`name` (caller name first, correlation
/// rung below it — the same ladder `ToolResultNameTests` pins); plain turns stay exactly
/// `role`+`content` so nothing else pays for keys the template never reads.
nonisolated func countTemplateDict(
    _ msg: Message,
    flattened: String,
    toolNamesByID: [String: String]
) -> [String: any Sendable] {
    var dict: [String: any Sendable] = ["role": msg.role, "content": flattened]
    if let tcs = msg.toolCalls, !tcs.isEmpty {
        dict["tool_calls"] = tcs.map { call -> [String: any Sendable] in
            [
                "type": "function",
                "function": [
                    "name": call.function.name,
                    "arguments": sendableJSONArguments(from: call.function.arguments),
                ] as [String: any Sendable],
                "id": call.id,
            ]
        }
    } else if msg.role == "tool", let tid = msg.toolCallID {
        dict["tool_call_id"] = tid
        if let name = msg.name ?? toolNamesByID[tid] {
            dict["name"] = name
        }
    }
    return dict
}

// MARK: - Engine Pool Actor

/// Shared engine pool with ``actor`` isolation for mutable ``loadedModels``.
///
/// Responsible for:
/// - Lazy model loading on first request
/// - Tokenization/detokenization via ``TokenizerManager``
/// - Session acquisition/release bookkeeping
/// - TaskGroup inference dispatch (never blocks the actor)
/// - Runtime sampling parameter hot-swap
/// - Graceful shutdown
actor EnginePool {
    // MARK: - State

    /// Immutable pool configuration
    let config: EnginePoolConfig

    /// Logger for observability
    let logger: Logger

    /// Tokenizer registry (shared, thread-safe actor)
    let tokenizerManager: TokenizerManager

    /// Loaded model instances keyed by model ID
    var loadedModels: [String: LoadedModel] = [:]

    /// Permanent architecture refusals this process has observed (model id →
    /// the upstream factory's own words, e.g. "Unsupported model type: qwen3_5_mtp").
    /// The only basis on which `/v1/models` may say `state: "unsupported"`, and what
    /// makes a second load attempt for the same id fail fast instead of repeating a
    /// refusal that can never succeed (live 12-09: the refusal rode a catch-all 503
    /// and openclaw retried the identical load 8 times). Cleared at unload, so a
    /// re-installed checkpoint gets a fresh attempt.
    var unsupportedLoads: [String: String] = [:]

    /// Measured prefix-reuse accounting, per model (PrefixReuseLedger.swift).
    /// Recorded from upstream's own `cachedPromptTokenCount` on completed turns and
    /// published on `GET /v1/models/:model/kv-cache`, so a client can read whether reuse
    /// happens on this model instead of guessing from per-response usage fields.
    var prefixReuse = PrefixReuseLedger()

    /// Video turns this process has completed, per model. The only basis on which
    /// `/v1/models` may say anything about video input (see ``VideoDeliveryLedger``).
    var videoDeliveries = VideoDeliveryLedger()

    /// Tool-declaring turns this process has completed, per model. The only basis on
    /// which `/v1/models` may say anything about function calling (see
    /// ``ToolCallDeliveryLedger``). Recorded at the wire edge, where delivered means
    /// the client actually received `tool_calls`.
    var toolCallDeliveries = ToolCallDeliveryLedger()
    /// Per checkpoint: whether its own chat template reads the `reasoning_effort` kwarg.
    /// Measured at load, dropped at unload, published by `/v1/models` and consulted by the
    /// chat faces before they spend a turn on a word the template cannot see.
    var reasoningEfforts = ReasoningEffortLedger()

    /// Snapshot for the wire layer: which models this process has completed a video turn
    /// with, and the evidence line each claim carries (`/v1/models` publishes from this).
    func videoDeliverySnapshot() -> [String: VideoDeliveryRecord] {
        videoDeliveries.deliveries
    }

    /// Snapshot for the wire layer: per-model tool-call delivery and its evidence line.
    func toolCallDeliverySnapshot() -> [String: ToolCallDeliveryRecord] {
        toolCallDeliveries.deliveries
    }

    /// Snapshot for the wire layer: per-model `reasoning_effort` honesty
    /// (`honored` / `template_ignores` / `not_observed`), measured at load by rendering the
    /// checkpoint's own template. `/v1/models` publishes from this, and a chat request asks it
    /// before spending a turn on a word the template cannot see.
    func reasoningEffortSnapshot() -> [String: ReasoningEffortMode] {
        reasoningEfforts.modes
    }

    /// The mode for one model id, as the wire sees it (unknown degrades to `notObserved`).
    func reasoningEffortMode(modelId: String) -> ReasoningEffortMode {
        reasoningEfforts.mode(modelId: modelId)
    }

    /// Measured intensity choices for the GUI. A loaded model uses its cached
    /// load-time measurement. An unloaded ready model may use only its local
    /// tokenizer; this never loads weights or publishes a new wire claim.
    func reasoningEffortOptions(modelId: String) async -> ReasoningEffortOptions? {
        switch reasoningEfforts.mode(modelId: modelId) {
        case .honored, .templateIgnores:
            return reasoningEfforts.options(modelId: modelId)
        case .notObserved:
            break
        }
        let tokenizerPath = MLXModelLoader.readyWeightsDir(for: modelId)?.path
        let measurement = await tokenizerManager.reasoningEffortMeasurement(
            for: modelId, tokenizerPath: tokenizerPath)
        return measurement.options
    }

    /// The wire edge records one completed tool-declaring turn here. Kept on the pool
    /// (not a global) so an unload drops the claim together with the weights.
    func recordToolCallDelivery(
        modelId: String, outcome: ToolCallTurnOutcome, calledNames: [String] = []
    ) {
        toolCallDeliveries.record(modelId: modelId, outcome: outcome, calledNames: calledNames)
    }

    /// Models currently being loaded. Prevents concurrent duplicate loads.
    private var loadingModels: Set<String> = []

    /// When each load in flight entered the slot: engine id → instant.
    ///
    /// Kept apart from ``loadingModels`` on purpose: that set is also the mutex
    /// ``unloadModel(_:)`` borrows while it drains sessions, so clocking membership in it would
    /// put a progress read behind a teardown and make `/v1/models` promise bytes for a model on
    /// its way out. A clock here means "a load is being paid for". Precisely what
    /// ``ModelLoadProgress`` is allowed to say.
    private var loadClocks: [String: ContinuousClock.Instant] = [:]

    /// Models currently being prewarmed at startup. Distinct from
    /// `loadingModels` so that `acquire()`'s `waitForLoading` gate (which keys
    /// off `loadingModels` only) never blocks a user request behind a
    /// background prewarm. Prewarm load failures are logged, not thrown.
    private var prewarmingModels: Set<String> = []

    /// Model last-access timestamps for LRU eviction (modelId → Instant)
    private var modelLastAccess: [String: ContinuousClock.Instant] = [:]

    /// Active session registry. SessionId → modelId mapping:
    /// markSessionActive needs to find the model by sessionId, and
    /// releaseSession must verify the session actually existed for that model.
    private var sessionRegistry: [String: String] = [:]

    /// Maximum models to keep in memory before LRU eviction kicks in
    let maxLoadedModels: Int

    /// How often ``waitForLoading`` re-checks a load that another caller owns.
    /// A model load is seconds-long, so a 100 ms tick is imperceptible to the
    /// waiting request while keeping the actor mailbox free of busy polling.
    static let loadingPollInterval: Duration = .milliseconds(100)

    /// Memory tracker. Reports GPU memory allocations to MemoryTracker.
    let memoryTracker: MemoryTracker?

    // MARK: - Model Loading

    #if canImport(CoreAI)
    // Type-erased storage. CoreAIModelLoader is @available(macOS 27.0, iOS 27.0, *)
    // so it leaks transitively into EnginePool (dep target 26).
    private var _coreAIPreparedModelLoader: Any?
    #endif

    let mlxModelLoader: MLXModelLoader
    let sessionPool: MLXSessionPool?
    /// Shared draft model for speculative decoding. Loaded once, reused across all models.
    private var draftModelHandle: (any MLXModelHandle)?

    // MARK: - Runtime Parameter Store (hot-swappable)

    private var modelSamplingDefaults: [String: ModelSamplingConfig] = [:]

    /// Declared context windows read from each ready model's own `config.json`
    /// (`ModelStore.contextLength`), keyed by BOTH the discovery id (`hf:org/repo`)
    /// and its canonical bare form so a request resolves whichever spelling it
    /// arrives with. Positive values only. A model that declares nothing stays
    /// absent, so the next lookup rescans and a later download is picked up without
    /// needing an invalidation event. Backs `effectiveContextWindow(modelId:)`.
    private var declaredContextWindows: [String: Int] = [:]

    /// Tracked inference tasks. Used by ``shutdown()`` to cancel + await all running inferences
    private var trackedTasks: [Task<Void, Never>] = []

    /// Token for ModelScope Hub API (used by HubConfigFetcher + MLXModelLoader)
    private let modelScopeToken: String?

    /// Runtime hardware-aware routing. Nil when HardwareRouter is not available.
    /// When set, every inference request queries the router for recommendedChannel
    /// before dispatching to a backend.
    internal let hardwareRouter: HardwareRouter?

    /// Tool registry for bridging to ChatSession tool dispatch.
    internal let toolRegistry: ToolRegistry?

    init(
        config: EnginePoolConfig,
        logger: Logger,
        tokenizerManager: TokenizerManager,
        coreAILoadingConfig: Any? = nil,
        memoryTracker: MemoryTracker? = nil,
        modelScopeToken: String? = nil,
        hfToken: String? = nil,
        hardwareRouter: HardwareRouter? = nil,
        toolRegistry: ToolRegistry? = nil,
    ) {
        // Resolve the shader library before anything can touch Metal: a SwiftPM test/dev
        // layout leaves the payload outside the signed .xctest bundle, where MLX's own
        // path search cannot reach it (MetalShaderLibrary). Cheap, once per process.
        MetalShaderLibrary.ensureResolved(logger: logger)
        self.modelScopeToken = modelScopeToken
        self.toolRegistry = toolRegistry
        self.hardwareRouter = hardwareRouter
        // clamp instead of precondition (engine pool config must not release-crash)
        // Config values validated at construction; no precondition on init path
        self.config = config
        // Config-authored default must SURVIVE restart: `models.default` in
        // config.yaml is the persistent truth; without this seed,
        // defaultModelId() sees an empty map after every restart and the
        // strict PATCH gate (6c95a2c) would 400 every model-less request
        // ("no default configured") despite a configured default. Live-
        // reproduced on restart at 6c95a2c: fresh boot → no-model chat 400.
        if !config.defaultModelId.isEmpty {
            var seeded = ModelSamplingConfig()
            seeded.defaultModel = true
            modelSamplingDefaults[ModelStore.normalizeModelId(config.defaultModelId)] = seeded
        }
        self.logger = logger
        self.tokenizerManager = tokenizerManager
        self.memoryTracker = memoryTracker
        self.maxLoadedModels = 4
        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *) {
            _coreAIPreparedModelLoader = CoreAIModelLoader(
                config: coreAILoadingConfig as? CoreAILoadingConfig ?? CoreAILoadingConfig(),
                logger: logger,
            )
            logger.info("CoreAIModelLoader initialized (v15 two-phase specialization)")
        } else {
            logger.info(
                "CoreAI SDK present but platform < macOS 27 / iOS 27 — skipping CoreAI backend")
        }
        #endif
        mlxModelLoader = MLXModelLoader(
            logger: logger,
            modelScopeToken: modelScopeToken,
            hfToken: hfToken,
        )
        logger.info("MLXModelLoader initialized (MLXLLM backend)")

        if let poolConfig = config.sessionPoolConfig,
            SessionPoolPolicy.enabled(config: poolConfig)
        {
            var wiredPoolConfig = poolConfig
            wiredPoolConfig.vlmImageResize = config.vlmImageResize
            sessionPool = MLXSessionPool(config: wiredPoolConfig, logger: logger)
            logger.info(
                "MLXSessionPool enabled (max=\(poolConfig.maxSessions), ttl=\(poolConfig.sessionTTLSeconds)s)"
            )
            // Wire HardwareRouter pressure events → SessionPool aggressive eviction
            // P1: Fan-out to AppState for UI toast + state sync
            if let router = hardwareRouter {
                router.setThermalCallback({ [weak self] event in
                    guard let self else { return }
                    Task {
                        // Corroborate before spending anything: the poller's verdict
                        // is machine-wide, and on Apple Silicon `wire_count` includes
                        // every process's GPU-wired pages. Measured 10-12: a stray
                        // python/MLX process holding ~79 GB on a 128 GB host read as
                        // level-3 pressure here while this app sat at 3.5 GB of a
                        // 70 GB budget. Flushing the prefix cache for that cost
                        // re-prefill on every following request and freed nothing
                        // that mattered. Only our own utilisation may flush it.
                        let (ours, ownGB, budgetGB) = await self.pressureCorroboration()
                        let pressureLevel = ours ? (event.to == .cpu ? 3 : 2) : 0
                        if pressureLevel < 2 {
                            self.logger.info(
                                "Memory pressure (\(event.trigger)) ignored: ours \(ownGB)/\(budgetGB) GB of budget — prefix caches kept"
                            )
                        }
                        await self.sessionPool?.onMemoryPressure(
                            level: pressureLevel,
                            trigger: event.trigger
                        )
                        // The badge/toast may only claim a lane change when the
                        // engine really degraded something. See AppState.
                        await AppState.shared.onThermalPressureEvent(
                            event, actioned: pressureLevel >= 2)
                    }
                })
                router.startPolling()
                logger.info("HardwareRouter pressure callback wired to SessionPool")
            }
        } else {
            sessionPool = nil
            // Name which switch flipped it: an operator who set the escape hatch has to be
            // able to see it took effect, and probe 17 reads this line as its own premise
            // (the lane under test is unpooled only if the server says so).
            let override = SessionPoolPolicy.environmentOverride()
            let suffix = override.map { " — \(SessionPoolPolicy.environmentVariable)=\($0)" } ?? ""
            logger.info(
                "MLXSessionPool disabled (create-and-destroy per request)\(suffix)")
        }

        // The rewind reserve's non-default bases name themselves: an operator who set the
        // override, or whose override was refused. Sees which number the caches got.
        if kvCacheRewindReserveResolution.basis != "default" {
            logger.info(
                """
                KV rewind reserve (\(kvCacheRewindReserveResolution.basis)): \
                \(KVCacheRewindReservePolicy.environmentVariable)=\
                \(kvCacheRewindReserveResolution.rawEnvironment ?? "") \
                → \(kvCacheRewindReserveResolution.tokens) tokens
                """)
        }

        // Log speculative decoding status
        if config.specDecoding.enabled {
            if let draftId = config.specDecoding.draftModelId {
                logger.info(
                    "Speculative decoding enabled (draft: \(draftId), lazy load on first model)")
            } else {
                logger.info("Speculative decoding enabled (draft model ID not set)")
            }
        } else {
            logger.info("Speculative decoding disabled")
        }
        // No drafter registration is owed: MTPDrafterModelFactory discovers the
        // architectures through the MLXLLM/MLXVLM trampoline classes (qwen3.5, lfm2d,
        // qwen4exp LLM; qwen3.5-vlm, qwen4moe, gemma4-assistant VLM). The former
        // `<Family>MTPRegistration.register()` calls are deprecated upstream no-ops.
    }

    // MARK: - Tokenization

    /// Render a feed (plus this turn's tool surface, if any) through the model's chat
    /// template and count it.
    ///
    /// `tools` must be the resolved surface, not the raw declaration: the same dicts
    /// ``resolveToolSurface`` returns, because that is what the engine turn renders. A
    /// count without them under-reads a tool-bearing prompt by the whole schema block
    /// (measured 11-27: 5 410 counted against 12 577 prefilled on a 12-tool request).
    func tokenize(
        modelId: String,
        messages: [Message],
        tools: [[String: any Sendable]]? = nil
    ) async throws -> [Int32] {
        guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
            throw AppError.modelNotFound(modelId)
        }
        let toolNames = toolResultNamesByID(in: messages)
        let dicts: [[String: any Sendable]] = messages.map { msg in
            let (text, dropped) = contentToString(msg.content)
            if dropped > 0 {
                self.logger.warning(
                    "Dropped \(dropped) non-text content part(s) for \(msg.role) message")
            }
            return countTemplateDict(msg, flattened: text, toolNamesByID: toolNames)
        }
        return try await provider.tokenize(messages: dicts, tools: tools)
    }

    func detokenize(modelId: String, tokens: [Int32]) async throws -> String {
        guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
            throw AppError.modelNotFound(modelId)
        }
        return try await provider.detokenize(tokenIds: tokens)
    }

    /// Content tokens of one raw string, no chat-template framing. The size a persisted
    /// message row should carry.
    ///
    /// `nil` when this model has no tokenizer registered or the encoder refused. The caller
    /// then degrades to the byte heuristic, and that substitution stays nameable:
    /// ``TokenizerManager/isRealTokenizerBackend`` says whether the build has a real backend at
    /// all, and this returning nil says *this model* had none for this row.
    func countContentTokens(modelId: String, text: String) async -> Int? {
        guard let provider = await tokenizerManager.getTokenizer(for: modelId) else {
            return nil
        }
        return try? await provider.countContentTokens(text: text)
    }

    // MARK: - Acquire / Release

    func acquire(model modelId: String) async throws -> EngineHandle {
        // Scripted lane: a script is the model, so nothing is resident and nothing needs to be.
        // The handle still carries the id, so log lines and ledger keys keep their usual shape,
        // `engineBackend: scripted` on /v1/capabilities is what marks the turn as not measured.
        if ScriptedInference.isEnabled {
            return ScriptedInference.handle(modelId: modelId, pool: self)
        }
        try await ensureModelLoaded(modelId: modelId)
        return try await _acquireSession(modelId: modelId)
    }

    /// One home for "this id must be resident before anything touches the engine": fast
    /// path, wait out a concurrent load, else perform the load. `acquire(model:)` and
    /// ``mlxContainer(modelId:)`` both route through here, so every endpoint that needs the
    /// model gets the same lazy load a chat turn gets.
    ///
    /// This extraction exists because residency was not the same thing as availability at the
    /// two LoRA endpoints: their old accessor only *inspected* `loadedModels` and returned
    /// `nil` for a model that merely was not resident yet, so `/v1/models/train` and
    /// `/v1/models/evaluate` answered
    /// "Model not found" for the very id `/v1/models` advertises. Measured live 10-21 on
    /// a cold process: `/health` reported `loadedModels: 0`, `/v1/chat/completions` on the
    /// same id answered normally, both LoRA endpoints refused it. A model that exists on
    /// disk is not "not found"; it is not resident *yet*, and only a loader can fix that.
    func ensureModelLoaded(modelId: String) async throws {
        // Fast path: already loaded and ready.
        if loadedModels[modelId] != nil { return }

        // A refusal this process already observed is final: answer it directly
        // instead of repeating the load that produced it.
        if let reason = unsupportedLoads[modelId] {
            throw AppError.modelUnsupported(modelId: modelId, reason: reason)
        }

        // Another caller is loading this model. Wait for it to finish. Waits
        // `config.loadWaitSeconds`, then answers 503 with the measurement attached: the wait
        // window is a policy, and 120 s is what it has always been (the fetch it waits out is
        // 794 s on the shipping default, 11-01(101), so the answer a waiter gets is designed
        // to be pollable, not to cover the load).
        try await waitForLoading(modelId: modelId, timeoutSeconds: config.loadWaitSeconds)
        if loadedModels[modelId] != nil { return }

        // Not loaded. Start the load. Double-check after registering (another caller may
        // have finished between the check and the insert).
        beginLoad(modelId)
        defer { endLoad(modelId) }
        if loadedModels[modelId] != nil { return }

        // One chokepoint for both outcomes: every way a load can die (structural 404, config,
        // download, specialization) counts as a load failure, so an operator never reads
        // "never failed" for a model that was never actually loadable here.
        do {
            let loaded = try await loadModel(modelId)
            loadedModels[modelId] = loaded
            await MetricsRegistry.shared.recordModelLoad()
        } catch {
            await MetricsRegistry.shared.recordModelLoadFailure()
            if let reason = permanentModelTypeRefusal(error) {
                unsupportedLoads[modelId] = reason
                throw AppError.modelUnsupported(modelId: modelId, reason: reason)
            }
            throw error
        }
    }

    /// Acquire a session for an already-loaded model.
    /// Reads `loadedModels[modelId]` at call time to get the latest reference.
    private func _acquireSession(modelId: String) async throws -> EngineHandle {
        guard let model = loadedModels[modelId] else {
            throw AppError.engineUnavailable
        }
        return try await _acquireSession(model: model, modelId: modelId)
    }

    private func _acquireSession(model: LoadedModel, modelId: String) async throws -> EngineHandle {
        // Touch model access time for LRU tracking
        touchModelAccess(modelId)

        // Evict idle models if pool is full
        await evictIdleModelsIfNeeded()

        try await model.prewarmIfNeeded(config.warmupTokens)
        model.acquireSession()

        let sessionId = UUID().uuidString

        // register sessionId → modelId for validation at release + markActive
        sessionRegistry[sessionId] = modelId

        logger.info(
            "Session acquired",
            metadata: [
                "model": .string(modelId),
                "active": .string(String(model.activeSessions)),
                "session": .string(sessionId),
            ],
        )

        return EngineHandle(modelId: modelId, sessionId: sessionId, pool: self)
    }

    func releaseSession(modelId: String, sessionId: String) async {
        // verify sessionId was actually registered for this model
        guard let registeredModelId = sessionRegistry.removeValue(forKey: sessionId) else {
            logger.warning(
                "releaseSession: unregistered session \(sessionId) — skipped",
                metadata: ["model": .string(modelId)]
            )
            return
        }
        guard registeredModelId == modelId else {
            logger.warning(
                "releaseSession: session \(sessionId) registered for \(registeredModelId) but released against \(modelId)",
                metadata: ["expected": .string(registeredModelId), "actual": .string(modelId)]
            )
            return
        }
        loadedModels[registeredModelId]?.releaseSession()
    }

    /// mark session active by touching model last-access timestamp.
    /// Prevents premature LRU eviction while inference tokens are still flowing.
    func markSessionActive(sessionId: String) async {
        guard let modelId = sessionRegistry[sessionId] else {
            // Late markActive after a completed release stays tolerated: a detached
            // task can still call markActive after the underlying session finished
            // (until 12-10 this was SummarizerActor's delayed summary; the class of
            // late caller outlives that one instance).
            /// demote to debug. A late-signal masquerades as a real "session
            /// dropped" bug when it is a normal late-signal from a background task.
            logger.debug(
                "markSessionActive: session \(sessionId) already released (late signal, no-op)")
            return
        }
        touchModelAccess(modelId)
    }

    /// Whether the boot prewarm may act on this id right now: an existing local
    /// path, or a hub id whose weights are already on disk. Prewarm LOADS; it
    /// never DOWNLOADS — the stranger's download is the first-run flow's confirmed
    /// act (P12), and a silent gigabyte at boot is the 794 s first screen wearing
    /// a disguise (measured 12-05: a cold bundle opened its transfer before any
    /// confirmation). `nonisolated` and pure, so the gate reads disk truth
    /// without a pool.
    nonisolated static func prewarmEligible(_ modelId: String) -> Bool {
        if modelId.hasPrefix("/") || modelId.hasPrefix("~/") {
            return FileManager.default.fileExists(
                atPath: (modelId as NSString).expandingTildeInPath)
        }
        // Any other spelling answers through the ready dirs alone: a garbage id
        // has no bytes under any layout, so it is ineligible without a shape rule.
        return ModelStore.hasReadyWeights(ModelStore.normalizeModelId(modelId))
    }

    /// Best-effort prewarm: load ``modelId`` ahead of the first real request.
    ///
    /// Runs on a background task at startup so the user's first inference
    /// (historically: full weight load + Metal compile) sees a cache hit.
    /// Errors are logged, never propagated. A failed prewarm simply means the
    /// first request pays the load cost itself, exactly as before.
    ///
    /// A model under prewarm IS registered in ``loadingModels`` (the slot held
    /// below), so a concurrent real request waits on ``waitForLoading`` instead
    /// of starting a second heavy load of the same weights. The wait releases as
    /// soon as the slot is free: the prewarm registers the model in
    /// ``loadedModels`` before running its warmup trip, so a request arriving
    /// mid-prewarm pays the load, not the warmup. The warmup trip
    /// (``prewarmIfNeeded``) is idempotent and session-safe. It never
    /// registers a session, so the racing paths cannot double-warm or leak a
    /// session.
    func prewarmDefaultModel(_ modelId: String) async {
        guard !loadedModels.keys.contains(modelId) else { return }
        guard !prewarmingModels.contains(modelId) else { return }
        // A script is the model: prewarming the configured default here would load real weights and
        // need Metal, which is exactly what this lane exists to avoid.
        if ScriptedInference.isEnabled { return }
        guard Self.prewarmEligible(modelId) else {
            logger.debug(
                "Prewarm skipped: \((modelId).prefix(24)) has no weights on disk — prewarm loads, it never downloads"
            )
            return
        }
        prewarmingModels.insert(modelId)
        defer { prewarmingModels.remove(modelId) }
        // Hold the loading slot so a concurrent acquire() takes the
        // waitForLoading wait path instead of starting a second heavy load.
        // (acquire() → waitForLoading() spins on loadingModels membership.)
        // Clock it too: a prewarm IS the load a startup request is waiting behind, so
        // `/v1/models` must be able to say how far along it is.
        beginLoad(modelId)
        defer { endLoad(modelId) }
        do {
            let start = ContinuousClock.now
            logger.info("Prewarming model: \((modelId))")
            let model = try await loadModel(modelId)
            // Register immediately after load (before the warmup pass) so a
            // concurrent acquire() sees the model in the pool and takes the
            // fast path instead of starting a second heavy load. Warmup is
            // CAS-idempotent (wasPrewarmed), so racing warm passes are no-ops.
            if let existing = loadedModels[modelId] {
                // A real request won the race first. Warm THAT instance.
                try? await existing.prewarmIfNeeded(config.warmupTokens)
                let elapsed = start.duration(to: .now)
                let elapsedSecs =
                    Int(elapsed.components.seconds)
                    + (elapsed.components.attoseconds > 5_000_000_000_000_000_000 ? 1 : 0)
                if existing.prewarmFullySucceeded {
                    logger.info(
                        "Prewarm attached to already-loaded model \(modelId) after \(elapsedSecs)s — first request will be fast"
                    )
                } else {
                    logger.warning(
                        "Prewarm attached to already-loaded model \(modelId) after \(elapsedSecs)s — warmup trip was skipped (non-fatal), first request may pay full cold-start cost"
                    )
                }
                return
            }
            touchModelAccess(modelId)
            await evictIdleModelsIfNeeded()
            loadedModels[modelId] = model
            // Warmup trip (Metal shader compile + tokenizer + N warmup tokens)
            // Non-fatal: a model that fails warmup is still usable cold;
            // the first real request (via acquire → _acquireSession) retries
            // prewarmIfNeeded once more with identical CAS semantics.
            try? await model.prewarmIfNeeded(config.warmupTokens)
            let elapsed = start.duration(to: .now)
            let secs =
                Int(elapsed.components.seconds)
                + (elapsed.components.attoseconds > 5_000_000_000_000_000_000 ? 1 : 0)
            if model.prewarmFullySucceeded {
                logger.info("Model \(modelId) prewarmed in \(secs)s — first request will be fast")
            } else {
                logger.warning(
                    "Model \(modelId) loaded in \(secs)s — warmup trip was skipped (non-fatal), first request may pay full cold-start cost"
                )
            }
        } catch is CancellationError {
            logger.info("Prewarm cancelled: \((modelId))")
        } catch {
            // Record the final refusal even on this request-less route, so
            // `/v1/models` says `unsupported` before anyone pays a wire attempt.
            if let reason = permanentModelTypeRefusal(error) {
                unsupportedLoads[modelId] = reason
            }
            logger.warning(
                "Prewarm failed for \((modelId)): \((error)) — first request will pay the full load"
            )
        }
    }

    /// Wait for another caller to finish loading ``modelId``.
    ///
    /// Each tick: check cancellation, check the deadline, then sleep
    /// ``loadingPollInterval``. The actor mailbox is NOT blocked during the
    /// sleep. Swift actors yield at each suspend point.
    ///
    /// A tick sleeps one poll interval, capped at the deadline. Never the
    /// deadline itself. Sleeping to the deadline (the previous revision) parked
    /// every request that arrived while a load was in flight for the entire
    /// window, so a model ready after 3 s still cost the first chat request the
    /// full ``timeoutSeconds``: 120 s, measured 5/5 cold processes on 10-13
    /// (dispatch → "Session acquired" landed exactly at +120 s).
    ///
    /// Internal rather than private so the gate's release timing is testable
    /// without a Metal device or a model download.
    func waitForLoading(modelId: String, timeoutSeconds: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while loadingModels.contains(modelId) {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < deadline else {
                // Still loading past the wait window → transient: the load is
                // in flight, not dead. Tell the client to poll, not to give up, and say what
                // the wait has measured, because "still loading" alone is not an answer a
                // caller can plan around when the load is a multi-minute fetch (11-01(101)).
                throw AppError.modelLoading(modelId, measuredLoadProgress(modelId: modelId))
            }
            let nextTick = min(deadline, now + Self.loadingPollInterval)
            try await Task.sleep(until: nextTick, clock: .continuous)
        }
    }

    /// Test seam: enter / leave the "load in flight" state for ``modelId``
    /// without loading anything, so the acquire-side wait gate can be exercised
    /// off-device. Production reaches this state through ``acquire(model:)``
    /// and ``prewarmDefaultModel(_:)``.
    ///
    /// Entering through the same ``beginLoad(_:)`` the loads use, so a test that drives the wait
    /// gate drives the disclosure path with it. A seam that set the slot without the clock would
    /// let the gate pass while `/v1/models` had nothing to say.
    func setLoadingForTesting(_ modelId: String, loading: Bool) {
        if loading {
            beginLoad(modelId)
        } else {
            endLoad(modelId)
        }
    }

    /// Take the load slot for ``modelId`` and start its clock. The only pair that may publish
    /// ``ModelLoadProgress``, so it is the only pair a load should use.
    private func beginLoad(_ modelId: String) {
        loadingModels.insert(modelId)
        if loadClocks[modelId] == nil {
            loadClocks[modelId] = .now
        }
    }

    /// Release the slot and drop the clock together, so no surface can read a progress number for
    /// a load that has already ended (a stale clock keeps ticking and a rising `elapsedSeconds`
    /// on an idle pool is a claim with nothing behind it).
    private func endLoad(_ modelId: String) {
        loadingModels.remove(modelId)
        loadClocks.removeValue(forKey: modelId)
        // The weights row closes with the load it belongs to, under the key the reporter opened it
        // with. Otherwise a later read shows a finished load still at 40 % of its weights.
        OcoreaiDownloadProgress.shared.finishWeights(modelId: ModelStore.normalizeModelId(modelId))
    }

    /// What the loads this process owns have measured so far, keyed by BOTH the engine's own id
    /// and its normalized wire form, `/v1/models` strips the source prefix off the id it
    /// publishes, and a lookup that keyed one form only answers `nil` for whichever spelling the
    /// row carries (the same double-keying `declaredContextWindows` does, for the same reason).
    ///
    /// An id with no clock is absent, not zero: `unloadModel(_:)` holds the slot without loading
    /// anything, and nothing published from here may imply bytes for a teardown.
    func loadProgressSnapshot() -> [String: ModelLoadProgress] {
        var out: [String: ModelLoadProgress] = [:]
        for (id, enteredAt) in loadClocks {
            let measured = ModelLoadProgress.measure(modelId: id, enteredAt: enteredAt)
            out[id] = measured
            out[ModelStore.normalizeModelId(id)] = measured
        }
        return out
    }

    /// One id's measurement, for the site that refuses a waiter with it.
    private func measuredLoadProgress(modelId: String) -> ModelLoadProgress? {
        guard let enteredAt = loadClocks[modelId] else { return nil }
        return ModelLoadProgress.measure(modelId: modelId, enteredAt: enteredAt)
    }

    // MARK: - Model LRU Eviction

    /// Record a timestamped access for LRU tracking.
    private func touchModelAccess(_ modelId: String) {
        modelLastAccess[modelId] = .now
    }

    /// When the model pool reaches capacity, evict the least-recently-used idle model.
    /// Only models with zero active sessions are eligible.
    private func evictIdleModelsIfNeeded() async {
        guard loadedModels.count >= maxLoadedModels else { return }

        // Find idle models (zero active sessions) sorted by last access (oldest first)
        var idleModels: [(id: String, accessed: ContinuousClock.Instant)] = []
        for (id, model) in loadedModels {
            if model.activeSessions == 0 {
                let access = modelLastAccess[id] ?? ContinuousClock.now
                idleModels.append((id, access))
            }
        }

        // Sort by access time. Oldest first
        idleModels.sort { $0.accessed < $1.accessed }

        // Evict the oldest idle model
        if let target = idleModels.first {
            logger.info(
                "LRU eviction: model \(target.id) (pool: \(loadedModels.count)/\(maxLoadedModels))")
            await unloadModel(target.id)
        }
    }

    // MARK: - Model Loading

    /// Check whether this model ID refers to a remote hub model.
    /// Exposed for ModelManager cache-check optimization.
    nonisolated func isHubModel(_ modelId: String) -> Bool {
        // Bare "org/repo" pattern: contains a slash and is not an absolute/local path
        return modelId.contains("/") && !modelId.hasPrefix("/") && !modelId.hasPrefix("~/")
    }

    /// MLXLanguageModel capabilities are set downstream at loadModel() time:
    /// `.reasoning` is gated via `ReasoningHeuristics.isLikelyReasoningModel(modelId)`
    /// (see L436). The authoritative reasoning gate during inference is
    /// `configuration.reasoningConfig` in `_runInferenceWithMessages()`.

    private func loadModel(_ modelId: String) async throws -> LoadedModel {
        logger.info("Loading model: \(modelId)")

        // Resolve repo id. Strip hf: / huggingface: / mscope: prefix if present
        let repoId: String =
            if modelId.hasPrefix("hf:") {
                String(modelId.dropFirst(3))
            } else if modelId.hasPrefix("huggingface:") {
                String(modelId.dropFirst(12))
            } else if modelId.hasPrefix("mscope:") {
                String(modelId.dropFirst(7))
            } else {
                modelId
            }

        // Structural 404 guard: a bare name is neither a
        // valid hub repo id (hubs require org/name) nor a local model when
        // neither a ready dir nor a file exists. Without this, config+download
        // attempts burn and the failure surfaces as 503 "Engine
        // unavailable" (transient/retry). Callers retry forever.
        if structurallyUnresolvableModelId(modelId) {
            throw AppError.modelNotFound(modelId)
        }

        // Fetch remote config. Hf: prefix → HF, otherwise defaultHub (modelscope)
        let isHF = modelId.hasPrefix("hf:")
        // Local-directory model (absolute/~/ path to an existing weights dir):
        // repoId is a filesystem path, NOT a hub repo. A config fetch would
        // 404/timeout and burn network. Defaults apply; weights come from disk
        // (the FM-path load closure and the MLXModelLoader.local branch below).
        let localDir = localWeightsDirectory(for: modelId)
        let resolved: (vocabSize: Int, maxContextLength: Int)?
        if localDir != nil {
            resolved = nil
        } else if isHF {
            resolved = await HubConfigFetcher.fetchHuggingFaceConfig(repoId: repoId, logger: logger)
        } else {
            resolved = await HubConfigFetcher.fetchModelScopeConfig(
                repoId: repoId, token: modelScopeToken, logger: logger)
        }

        let modelConfig = ModelConfig(
            name: modelId,
            function: "default",
            vocabSize: resolved?.vocabSize ?? 151_936,
            maxContextLength: resolved?.maxContextLength ?? 131_072,
            chunkThreshold: 8,
            prefillChunkSize: 4096,
        )
        // A bare hub id is a RELATIVE path, and URL(fileURLWithPath:)
        // absolutizes it against the process CWD. Yielding a phantom
        // dir `file:///Users/t/Projects/ocoreai/mlx-community/...`
        // (visible in the CoreAI warmup warning: "Asset at
        // mlx-community/gemma-4-e2b-it-4bit -- file:///Users/t/Projects/ocoreai/
        // is malformed: Missing hash file"). Every isVLMModel(at: modelURL) check
        // (L581 + post-load re-detect) then probed a directory that never holds
        // processor_config.json → loaded.isVlm=false for the true VLM, while the
        // downloader/MLXLanguageModel load closure resolved the REAL ready dir
        // (ModelStore.root) and built the VLM container. The container was always
        // correct; the flag was always wrong. Resolve the ready weights dir first
        // (the directory that actually holds the weights), keeping the raw path
        // for genuine local-folder models (readyWeightsDir returns nil there).
        let modelURL =
            MLXModelLoader.readyWeightsDir(for: modelId)
            ?? URL(fileURLWithPath: modelId)
        // Stub configData for coreai path; actual weights come from hub download
        let configData = "{}".data(using: .utf8) ?? Data()
        logger.info(
            "Model \(modelId) is a hub model — MLXModelLoader will resolve \(resolved != nil ? "(remote config resolved)" : "(using defaults)")"
        )

        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *),
            let loader = _coreAIPreparedModelLoader as? CoreAIModelLoader
        {
            // CoreAI gate: a model id is eligible when a CoreAI `.aimodel`/
            // `.aimodelc` asset is resolvable for it. Three shapes (mirrors
            // `PreparedModel.hasCoreAIAsset`, which is exactly why
            // ModelStore.discoverReady enumerates them):
            //  1) a direct `.aimodel`/`.aimodelc` asset (file or bundle dir);
            //  2) a bundle ROOT dir (the `coreai.llm.export` surface:
            //      metadata.json + tokenizer/ + <name>.aimodel/ inside);
            //  3) a `org/model` (or deeper) id relative to ModelStore.root,
            //      the `/v1/models` canonical shape (source-agnostic, same
            //      shape as MLX `org/model`).
            // The old gate required `localPath.hasPrefix("/")`, which
            // mis-routed shape 3 to the MLX path (the dir holds main.mlirb +
            // main.hash, not safetensors → load fail → 503). One helper owns
            // the resolution so the gate and the load path below can never
            // diverge.
            if let localPath = localCoreAIModelDir(for: modelId) {
                let assetURL = PreparedModel.resolveCoreAIModelURL(
                    from: URL(fileURLWithPath: localPath))
                let preparedModel = try await loader.load(
                    modelURL: assetURL,
                    modelId: modelId,
                )

                // Engine config from the bundle's `language` section (upstream
                // llm-runner parity. Never a hardcoded default): the CoreAI
                // runtime substitutes `config.vocabSize` into the asset's
                // dynamic logit dimension, so a wrong value is a hard fault
                // ("32768 is not a valid substitution for source shape 151936").
                let coreAIConfigData =
                    coreAIConfigData(from: URL(fileURLWithPath: localPath))
                    ?? Data("{}".utf8)

                let loadTag =
                    preparedModel.isSpecialized ? "specialized" : "fallback (EngineFactory)"
                logger.info(
                    "Model \(modelId) prepared: \(loadTag)",
                    metadata: [
                        "specialized": .string(String(preparedModel.isSpecialized))
                    ],
                )

                // Register the bundle's chat tokenizer (CoreAI bundles ship a
                // `tokenizer/` dir with tokenizer.json. Same on-disk format the
                // MLX branch registers at L928). The ANE inference lane calls
                // tokenize/detokenize via TokenizerManager, so without this
                // registration every CoreAI request fails with
                // "No tokenizer registered for model".
                let tokenizerDir = URL(fileURLWithPath: localPath)
                    .appendingPathComponent("tokenizer")
                do {
                    try await tokenizerManager.registerTokenizer(
                        for: modelId,
                        tokenizerPath: tokenizerDir.path
                    )
                    logger.info("CoreAI tokenizer registered for \(modelId)")
                } catch {
                    logger.warning(
                        "CoreAI tokenizer registration failed for \(modelId): \(error.localizedDescription)"
                    )
                }

                // modelURL: MUST be the real bundle root (which carries the
                // `.aimodel` asset), NOT the `?? URL(fileURLWithPath: modelId)`
                // relative fallback in the hub branch above (L700). That fallback
                // is a RELATIVE path (e.g. `Qwen2.5-1.5B-CoreAI/qwen2_5_...`
                // resolved against CWD) that hasCoreAIAsset=false. The dispatch
                // ANE gate (EngineInference L1609) and prewarm (LoadedModel L435)
                // both call PreparedModel.hasCoreAIAsset(at: modelURL) and would
                // fall back to GPU → "MLX model handle not loaded" for a model
                // that has no MLX handle. The bundle root is the authoritative.
                let bundleRoot = URL(fileURLWithPath: localPath)
                return LoadedModel(
                    configData: coreAIConfigData,
                    modelURL: bundleRoot,
                    modelConfig: modelConfig,
                    preparedModel: preparedModel,
                    logger: logger,
                )
            } else {
                logger.info(
                    "CoreAI specialization skipped for \(modelId) — routing to MLX download+load"
                )
            }
        } else {
            logger.info("CoreAI unavailable on this platform version — falling back to MLX")
        }
        #endif
        // VLM detection: check processor_config.json before loading
        let isVlmModel = MLXModelLoader.isVLMModel(at: modelURL)
        logger.info(
            "MLX model \(modelId) \(isVlmModel ? "VLM" : "LLM") detected via isVLMModel",
        )

        // Note: mlxHandleToSet declared outside the #if block so
        // the #else branch (no FoundationModels) and L477 can both see it.
        var mlxHandleToSet: any MLXModelHandle
        // Note: mlxLM hoisted so we can persist it in LoadedModel after creation.
        // In the macOS-27 path it holds the MLXLanguageModel whose executor
        // configuration/capabilities/configurationResolver drive respond();
        // in the fallback path it stays nil.
        #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
        // Use Any? to bridge @available(macOS 27.0, iOS 27.0, *) MLXLanguageModel,
        // the struct is @available-gated so it cannot be declared outside
        // if #available() when deploying to macOS 15.
        var mlxLM: Any? = nil

        if #available(macOS 27.0, iOS 27.0, *) {
            // Primary hub provider. MLXModelLoader defaults to "modelscope", hf: prefix means HF
            let hubProviderStr: String = isHF ? "huggingface" : "modelscope"

            /// MLXLanguageModel capabilities.
            /// Declare `.toolCalling` + `.reasoning` unconditionally. ocoreai is a generic
            /// runtime. It cannot know a priori whether each loaded model tools or reasons.
            /// The SDK capability gate (Executor.respond()) rejects a session that carries
            /// tools when `.toolCalling` is not declared: the SDK rejects the
            /// session with "doesn't have the capabilities needed for this
            /// operation" (0 tokens, 500 in 6ms). A capability gate, not a
            /// runtime choice.
            /// Upstream baseline (mlx-swift-lm MLXLanguageModel.swift:37 example
            /// `capabilities: [.guidedGeneration, .toolCalling]`, :307 default
            /// `[.guidedGeneration]`) declares `.guidedGeneration` for every model that
            /// exposes tools. Capability is a request-shape contract, not a per-model
            /// knowledge the runtime has in advance.
            /// Same logic for `.reasoning`: the FM path gate (Executor.respond() L1060)
            /// requires both `declaresReasoning` AND `resolved.reasoningConfig`; a model
            /// without reasoning capability has `reasoningConfig == nil` so the let-bind
            /// is nil and the pipeline naturally falls through. Declaring it here ensures
            /// models whose factory DID inject a `reasoningConfig` (via
            /// ChatConventionsRegistry or the model's own `reasoningConfig` declaration)
            /// are not blocked by `isLikelyReasoningModel` name-heuristic misses
            /// (community re-uploads, ModelScope mirrors, etc.) on macOS 27/iOS 27 where
            /// the FM path is the exclusive active route.
            let modelConfig = ModelConfiguration(id: modelId)
            //  .vision declared unconditionally, same as .toolCalling / .reasoning
            // above (ocoreai is a generic runtime that cannot know a priori
            // whether each loaded model supports it; cf. the rationale below
            // and the SDK's own example declaring .toolCalling for every model
            // that exposes tools). Upstream MLXLanguageModel.swift:675's
            // `.vision` gate only throws when a request carries images AND the
            // capability is absent. A no-op for plain-text requests. The
            // authoritative model-specific guard is EngineInference:1485
            // (reads post-download model.isVlm after the L726 re-detect), so a
            // text-only model is still blocked there before any routing.
            // The pre-download `isVlmModel` flag (L581) is unreliable on a
            // first download. The directory is incomplete when it runs, so
            // we no longer condition the capability on it.
            let baseCaps: [LanguageModelCapabilities.Capability] = [
                .guidedGeneration, .toolCalling, .reasoning, .vision,
            ]
            mlxLM = MLXLanguageModel(
                configuration: modelConfig,
                capabilities: baseCaps,
                configurationResolver: DefaultConfigurationResolver(),
                weightsLocation: { _ in modelURL },
                load: {
                    [
                        weak self, logger, providerName = hubProviderStr, rId = repoId,
                        mId = modelId, localDir
                    ]
                    cfg, progress in
                    guard let self else {
                        throw AppError.engineUnavailable
                    }
                    // Local weights dir (absolute/~/ path): load from disk. The
                    // hub-only route below 404s on a filesystem path and used to
                    // surface as 503 "Engine unavailable" (live 09-19: a valid
                    // local Qwen3.5-4B dir). Disk first, hub never.
                    if let localDir {
                        logger.info("FM route: local weights dir \(localDir.path) — disk load")
                        return try await self.mlxModelLoader.loadContainer(
                            from: localDir, repoId: mId)
                    }
                    let actualProvider: MLXModelLoader.HubProvider =
                        providerName == "huggingface" ? .huggingFace : .modelScope
                    do {
                        let container = try await self.mlxModelLoader.loadFromHub(
                            actualProvider, repoId: rId, modelId: mId,
                            progressHandler: progress.download)
                        return container
                    } catch {
                        logger.warning(
                            "\(actualProvider == .modelScope ? "ModelScope" : "HuggingFace") failed for \(mId) — falling back: \(error.localizedDescription)"
                        )
                        let fb: MLXModelLoader.HubProvider =
                            actualProvider == .modelScope ? .huggingFace : .modelScope
                        let container = try await self.mlxModelLoader.loadFromHub(
                            fb, repoId: rId, modelId: mId,
                            progressHandler: progress.download)
                        return container
                    }
                }
            )

            // preload() → loadContainer() single call.
            // upstream: MLXLanguageModel.preload() L585: public func preload() async throws
            //         internally is just `_ = try await loadContainer()` (L587).
            // ModelCache.load has a guard dedup. Second loadContainer() call
            // (by respond(), here, or warmUp()) returns cached container.
            if let mlLM = mlxLM as? MLXLanguageModel {
                try await mlLM.preload()
                // loadContainer() here is a cache hit. Preload() already cached it.
                // We still call it to get the container reference for MLXModelHandleImpl.
                let container = try await mlLM.loadContainer()
                mlxHandleToSet = MLXModelHandleImpl(modelContainer: container, modelId: modelId)
                logger.info("MLX model \(modelId) loaded via ModelCache.preload()")
            } else {
                // Fallback if cast fails. Unlikely but defensive
                mlxHandleToSet = try await mlxModelLoader.load(
                    modelURL: modelURL,
                    modelId: repoId,
                )
                logger.warning("MLX model \(repoId) loaded via fallback loader (cast failed)")
            }
        } else {
            // FoundationModelsIntegration trait enabled but macOS < 27. Fall back to direct loader
            mlxHandleToSet = try await mlxModelLoader.load(
                modelURL: modelURL,
                modelId: repoId,
            )
            logger.info("MLX model \(repoId) loaded via MLXModelLoader (macOS < 27 fallback)")
        }
        #else
        // Fallback: direct MLXModelLoader path when FoundationModelsIntegration is not available
        mlxHandleToSet = try await mlxModelLoader.load(
            modelURL: modelURL,
            modelId: repoId,
        )
        logger.info("MLX model \(repoId) loaded via MLXModelLoader")
        #endif

        #if canImport(CoreAI)
        var model: LoadedModel
        if #available(macOS 27.0, iOS 27.0, *) {
            let prepared = CoreAIPreparedModel.fallback()
            model = LoadedModel(
                configData: configData,
                modelURL: modelURL,
                modelConfig: modelConfig,
                preparedModel: prepared,
                logger: logger,
            )
        } else {
            model = LoadedModel(
                configData: configData,
                modelURL: modelURL,
                modelConfig: modelConfig,
                preparedModel: nil,
                logger: logger,
            )
        }
        #else
        var model = LoadedModel(
            configData: configData,
            modelURL: modelURL,
            modelConfig: modelConfig,
            logger: logger,
        )
        #endif
        model.setMLXHandle(mlxHandleToSet)
        // Re-detect AFTER the container is loaded: on a first download the
        // directory is incomplete when L581 ran (only .download-* fragments),
        // so the preload-time flag froze to .false while loadContainer()
        // (post-download) correctly detected the VLM container. Re-evaluating
        // here. Directory now complete. Keeps model.isVlm aligned with the
        // real container (guard at EngineInference:1485, perception injection,
        // UI icons, engineSummary). Hot loads see the same value as L581.
        model.isVlm = MLXModelLoader.isVLMModel(at: modelURL)
        model.kvCacheQuantization = config.kvCacheQuantization
        // Register the model's tokenizer with the shared TokenizerManager so
        // context validation, prompt precheck (EngineInference:890/1089),
        // and logprobs (EnginePool.tokenize:235) resolve the REAL tokenizer
        // instead of the 4-chars/token heuristic fallback.
        // Non-fatal: models without a loadable tokenizer.json keep the
        // existing heuristic fallback exactly as before. At this point all
        // three branches (FM preload / <27 fallback / no-FM fallback) have
        // finished their download+load, so modelURL holds the complete dir.
        do {
            try await tokenizerManager
                .registerTokenizer(for: modelId, tokenizerPath: modelURL.path)
            // Honest claim only: on builds where `TokenizerManager` is the stub
            // (swift-transformers not linked), registering is a no-op and every
            // count downstream is a byte heuristic. Saying "real token counts"
            // there is what let the stubbed tokenizer hide on macOS 26 (10-12).
            logger.info(
                TokenizerManager.isRealTokenizerBackend
                    ? "Tokenizer registered for \(modelId) — context wall on real token counts"
                    : """
                    Tokenizer backend unavailable for \(modelId) — token counts are \
                    byte-heuristic estimates, not real counts (swift-transformers not linked)
                    """
            )
        } catch {
            logger.warning(
                "Tokenizer registration failed for \(modelId) (\(error.localizedDescription)) — falling back to heuristic token estimates"
            )
        }
        // Measure, for this checkpoint, whether its own chat template declares tools. The
        // fact that decides whether MessageBuilder's `## Tool:` prose is a declaration or a
        // duplicate (probe 16 measured 116 delivered prompt_tokens for one tool where our
        // prose accounted for 65). Ran after the container exists; the answer belongs to
        // these weights, so unloadModel() drops it.
        do {
            let proseMode = await ToolProseLedger.shared.record(
                modelId: modelId,
                templateRendersTools: mlxHandleToSet.chatTemplateRendersTools()
            )
            logger.info("\(proseMode.logLine(modelId: modelId))")
        }
        // The same template probe supplies the wire honesty mode and the GUI's
        // per-checkpoint intensity choices. The result is cached with these weights.
        do {
            let measurement =
                await mlxHandleToSet
                .chatTemplateReasoningEffortMeasurement()
            let effortMode = reasoningEfforts.record(
                modelId: modelId, measurement: measurement)
            logger.info("\(ReasoningEffortWire.logLine(modelId: modelId, mode: effortMode))")
        }
        // Persist MLXLanguageModel so executor.respond() can route through
        // capability gates, ToolCallingModeResolution, and ConfigurationResolver
        // on macOS 27. The instance was constructed above and hoisted into mlxLM.
        #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
        if #available(macOS 27.0, iOS 27.0, *), let lm = mlxLM {
            model._mlxLanguageModelRef = lm
        }
        #endif
        // Configure speculative decoding. Lazy-load draft model on first model load
        model.setSpecDecodingConfig(config.specDecoding)
        if config.specDecoding.enabled {
            // MTP mode: load drafter via MLXModelLoader.
            // Guard: only families with a drafter architecture upstream discovers may
            // self-spec:
            //  - Gemma-4: separate assistant checkpoint (gemma4_assistant / gemma4_unified_assistant)
            //  - Qwen3.5/3.6/3.8: the `qwen3_5` MTP arch (model_type "qwen3_5"/"qwen3_5_text"
            //     with mtp_num_hidden_layers); upstream resolves by model_type, not generation.
            //  - Qwen3.8-Flash-Next (qwen4_exp) and Qwen4-35B-A3B (qwen4_moe): their own
            //     Qwen4ExpMTPDraftModel, same model_type resolution.
            // Unknown families skip loading to prevent token-table mismatch.
            // The container lives on the model that earned it, so this guard is per-model:
            // a second admitted model cannot overwrite the first drafter, and a model
            // that was refused here can never reach the MTP lane with foreign weights.
            if config.specDecoding.mode == "mtp" && model.mtpDrafterContainer == nil {
                // Admission + drafter selection is extracted to a pure, exact-value-tested
                // seam (pureMTPDrafterSelection) so the generation whitelist can't silently
                // regress. Only families with a known compatible drafter may self-spec;
                // unknown families skip to prevent token-table mismatch.
                //  - Qwen (3.5/3.6/3.8 incl. Flash-Next, and Qwen4-35B-A3B): self-spec. The
                //     mtp.* weights live in the main model's own checkpoint; the drafter class
                //     resolves by model_type, so drafterModelId reuses the main model id.
                //  - Gemma-4: a distinct assistant checkpoint, selected by size marker.
                // The head-embedded fact is read post-load, so a first-run hub
                // model sees its real weights here (modelURL is resolved before
                // the download).
                let selection = pureMTPDrafterSelection(
                    modelId: modelId,
                    targetIsVlm: model.isVlm,
                    embeddedMTPHead: MLXModelLoader.mtpHeadEmbedded(
                        inTargetWeightsAt:
                            MLXModelLoader.readyWeightsDir(for: modelId) ?? modelURL))
                if !selection.admit {
                    logger.warning(
                        "Speculative decoding in 'mtp' mode requires a Gemma-4 or Qwen (3.5–3.8, Qwen4) model — model \(modelId) has no discovered MTP drafter, skipped. Set specDecoding.mode to 'traditional' or disable specDecoding."
                    )
                } else if let drafterModelId = selection.drafterModelId {
                    do {
                        model.setMTPDrafter(
                            try await mlxModelLoader.loadMTPDrafter(
                                modelId: drafterModelId,
                                usesVisionLanguageRegistry: selection.usesVisionLanguageRegistry))
                        logger.info("MTP Drafter loaded for \(modelId): \(drafterModelId)")
                    } catch {
                        logger.warning("MTP Drafter load failed: \(error)")
                    }
                }
            }
            // Traditional mode: lazy-load draft model. Gated on mode — 'mtp' mode
            // runs the family-selected drafter above, and draftModelId names a
            // traditional draft LM only.
            if config.specDecoding.mode != "mtp" {
                if let draft = self.draftModelHandle {
                    model.setDraftModel(draft)
                } else if self.draftModelHandle == nil,
                    let draftId = config.specDecoding.draftModelId
                {
                    // Lazy-load draft model once
                    // Draft models default to HF, no source param needed
                    let draftURL = URL(fileURLWithPath: draftId)
                    do {
                        let draftHandle = try await mlxModelLoader.load(
                            modelURL: draftURL,
                            modelId: draftId,
                        )
                        self.draftModelHandle = draftHandle
                        model.setDraftModel(draftHandle)
                        logger.info("Speculative decoding draft model loaded: \(draftId)")
                    } catch {
                        logger.warning("Speculative decoding draft model load failed: \(error)")
                    }
                } else {
                    logger.warning(
                        "Speculative decoding enabled but no draft model — falling back to standard generation"
                    )
                }
            }
        }
        return model
    }

    // MARK: - Inspection

    /// Snapshot model list without holding actor projection on live LoadedModel entries.
    /// Returns an independent copy. Safe to call from @MainActor without risking
    /// EXC_BAD_ACCESS from concurrent LRU eviction / updateSamplingConfig.
    /// The permanent refusals observed so far (id → the upstream's own words).
    /// `/v1/models` renders these rows as `state: "unsupported"`; nothing else may
    /// claim or deny this from config or naming.
    func unsupportedLoadReasons() -> [String: String] {
        unsupportedLoads
    }

    /// Drops a memoized refusal so a re-installed checkpoint is attempted anew.
    /// Called by the delete route; a process restart clears the memo regardless.
    func clearUnsupportedLoad(modelId: String) {
        unsupportedLoads[modelId] = nil
    }

    func listModels() async -> [[String: String]] {
        var result: [[String: String]] = []
        // Grab stable model IDs first. Keys are isolated to this actor, but a Dictionary's key
        // order is randomized per process, so "stable here" is not stable across boots. This list
        // is the `/v1/models` surface: unsorted, a client that falls back to `data[0]` gets a
        // different model every restart. Sorted by id is the honest order for a published list.
        let ids = loadedModels.keys.sorted()
        for id in ids {
            if let model = loadedModels[id] {
                let active = model.activeSessions
                var entry: [String: String] = [
                    "id": id,
                    "max_context_length": String(model.modelConfig.maxContextLength),
                    "vocab_size": String(model.modelConfig.vocabSize),
                    "tokenizer": model.modelConfig.tokenizer,
                    "active_sessions": String(active),
                ]
                #if canImport(CoreAI)
                if #available(macOS 27.0, iOS 27.0, *) {
                    entry["specialized"] = String(
                        (model._preparedModel as? CoreAIPreparedModel)?.isSpecialized ?? false
                    )
                }
                #endif
                entry["vlm"] = String(model.isVlm)
                // A prewarm is in flight for this exact model → not yet ready;
                // surface it so clients can poll instead of blind-timing-out.
                entry["state"] = prewarmingModels.contains(id) ? "loading" : "ready"
                result.append(entry)
            }
        }
        // In-flight loads/prewarms for models NOT yet registered: expose them
        // as state="loading" so a client sees the model exists and is warming.
        var seen = Set(ids)
        for id in prewarmingModels.union(loadingModels) where !seen.contains(id) {
            result.append(["id": id, "state": "loading"])
            seen.insert(id)
        }
        return result
    }

    func engineSummary() async -> EngineSummary {
        // Measured off the pools that hold the caches, so `/metrics` and the dashboard's GPU
        // tile say what is resident instead of what this function used to hardcode (0.0).
        let residentKVBytes = await sessionPool?.residentKVBytesTotal ?? 0
        let gpuCacheGB = Double(residentKVBytes) / 1_073_741_824.0
        #if canImport(CoreAI)
        var specializedCount: Int
        if #available(macOS 27.0, iOS 27.0, *) {
            specializedCount = loadedModels.values.count(
                where: { ($0._preparedModel as? CoreAIPreparedModel)?.isSpecialized == true }
            )
        } else {
            specializedCount = loadedModels.values.count(where: { $0.isVlm })
        }
        #else
        let specializedCount = loadedModels.values.count(where: { $0.isVlm })
        #endif
        let modelIds = loadedModels.keys.sorted()
        return EngineSummary(
            loadedModels: loadedModels.count,
            activeSessions: loadedModels.values.reduce(0) { $0 + $1.activeSessions },
            modelIds: modelIds,
            gpuCacheGB: gpuCacheGB,
            specializedModels: specializedCount,
        )
    }

    /// Check if a model is currently loaded in the pool.
    func isModelLoaded(_ modelId: String) -> Bool {
        loadedModels[modelId] != nil
    }

    /// Check if a model is currently being loaded (download + warmup in progress).
    func isModelLoading(_ modelId: String) -> Bool {
        loadingModels.contains(modelId)
    }

    /// Return the first loaded model ID (useful for fallback/summarization).
    func firstLoadedModelId() -> String? {
        loadedModels.keys.first
    }

    /// The MLX lane for `modelId`, **loading the model on demand** (``ensureModelLoaded(modelId:)``).
    ///
    /// Refuses with the reason it actually hit: `modelNotFound` when the id cannot be
    /// resolved to a model, and a named 400 when the model resolved but has no MLX lane
    /// (a CoreAI-native model cannot take LoRA adapters). Neither is "not loaded". The
    /// caller never has to guess whether it misspelled the id or merely arrived early.
    func mlxContainer(modelId: String) async throws -> MLXLMCommon.ModelContainer {
        try await ensureModelLoaded(modelId: modelId)
        guard let loaded = loadedModels[modelId] else {
            throw AppError.modelNotFound(modelId)
        }
        guard let handle = loaded.mlxModelHandle else {
            throw AppError.invalidRequest(
                "Model has no MLX lane (CoreAI-native): \(modelId) — LoRA train/eval need the MLX path"
            )
        }
        return handle.modelContainer
    }

    // MARK: - Runtime Parameter API (hot-swap)

    func getSamplingConfig(modelId: String) -> ModelSamplingConfig {
        modelSamplingDefaults[modelId] ?? .default
    }

    /// The context window this model ACTUALLY gets: a human override if one was
    /// set, otherwise the window the model declares in its own `config.json`,
    /// otherwise unknown (`nil`. Never a fabricated budget).
    ///
    /// Before this existed, every budget surface. The chat watermark, the
    /// `get_context_remaining` tool, auto-compaction, the 400 wall. Read
    /// `getSamplingConfig(modelId:).maxContextWindow`, i.e. `nil` unless a human
    /// sent an HTTP `PATCH` (no UI sets that field). A 131072-token model therefore
    /// behaved as if its capacity were unknowable: meter hidden, agent told
    /// "unknown tokens left", compaction inert, oversized prompts walking into the
    /// engine. While the truth sat on disk and on `/v1/models`.
    ///
    /// Callers that enforce a cap use THIS rather than the raw override, so the
    /// wire path and the Fast Path budget identically. Provenance travels with the
    /// number so UI and logs distinguish "auto from model" vs "set by hand".
    func effectiveContextWindow(modelId: String) -> ResolvedContextWindow {
        ContextWindowPolicy.resolve(
            override: overrideContextWindow(for: modelId),
            declared: declaredContextWindow(for: modelId))
    }

    /// Drop cached declared windows. Called when the model set changes on disk
    /// (delete / replace) so a re-downloaded model with a different window cannot be
    /// shadowed by a stale cached digit.
    func invalidateDeclaredContextWindows() {
        declaredContextWindows.removeAll()
    }

    /// User override for a model, tolerating both id spellings (bare canonical vs
    /// `hf:`/`mscope:` prefixed) via the pure `ContextWindowPolicy` helper.
    private func overrideContextWindow(for modelId: String) -> Int? {
        ContextWindowPolicy.overrideTokens(
            in: modelSamplingDefaults, for: modelId
        ) { $0.maxContextWindow }
    }

    /// Declared window for a model, taken from the ready-model discovery scan.
    /// Cached on a positive hit; a miss rescans, so a model downloaded after the
    /// first lookup resolves on its next turn without an event. The scan lists
    /// already-materialized config directories. The same work `resolvableModelIds()`
    /// performs on every `PATCH`.
    private func declaredContextWindow(for modelId: String) -> Int? {
        let canonical = ModelStore.normalizeModelId(modelId)
        if let hit = declaredContextWindows[modelId] ?? declaredContextWindows[canonical] {
            return hit
        }
        for ready in ModelStore.discoverReady() {
            guard let tokens = ready.contextLength, tokens > 0 else { continue }
            declaredContextWindows[ready.id] = tokens
            let readyCanonical = ModelStore.normalizeModelId(ready.id)
            if readyCanonical != ready.id { declaredContextWindows[readyCanonical] = tokens }
        }
        return declaredContextWindows[modelId] ?? declaredContextWindows[canonical]
    }

    /// Resolve the default model (first with `defaultModel == true`).
    /// Deterministic: ties broken by ascending model id.
    func defaultModelId() -> String? {
        if ScriptedInference.isEnabled { return ScriptedInference.modelId }
        return pureDefaultModelId(defaults: modelSamplingDefaults)
    }

    /// Which engine a served turn would actually come from, derived from what is resident. Never
    /// asserted from a build trait. `scripted` wins while a script is loaded, because a replayed
    /// turn publishes no measurement; `unloaded` is the honest answer when nothing is resident
    /// (weights on disk are not an engine).
    func loadedBackendKind() -> String {
        if ScriptedInference.isEnabled { return ScriptedInference.backendName }
        guard let first = firstLoadedModelId(), let model = loadedModels[first] else {
            return "unloaded"
        }
        return model.isCoreAIAsset ? "coreai" : "mlx"
    }

    /// Every id a request could resolve to RIGHT NOW (loaded registered +
    /// on-disk ready). The PATCH sampling gate validates against exactly
    /// this set. Writing config for an unresolvable id would pollute the
    /// default-model slot (a ghost default 404s every model-less request,
    /// live-observed 10-06).
    func resolvableModelIds() async -> Set<String> {
        var ids = Set(loadedModels.keys)
        for r in ModelStore.discoverReady() { ids.insert(r.id) }
        // The fixture id is resolvable exactly while a script is loaded, so the sampling gate and
        // the chat route validate against the same truth, and it disappears with the env var.
        if ScriptedInference.isEnabled { ids.insert(ScriptedInference.modelId) }
        return ids
    }

    /// Reflect the current pin set into the session pool so TTL/LRU
    /// eviction skips pinned models. Called on every config mutation.
    private func syncPinnedModelsToPool() {
        let pinned = Set(
            modelSamplingDefaults
                .compactMap { $0.value.pinned ? $0.key : nil }
        )
        Task { [sessionPool] in
            await sessionPool?.setPinnedModels(pinned)
        }
    }

    /// Per-model sampling config override (lazy, single actor mailbox hop).
    /// Default-uniqueness invariant: if `config.defaultModel == true`, every
    /// OTHER entry's `defaultModel` is cleared here. Two defaults would
    /// tie-break by ascending id and silently pick the wrong one (a stale
    /// ghost default 404s every model-less request; live-observed 10-06).
    func updateSamplingConfig(modelId: String, config: ModelSamplingConfig) {
        if config.defaultModel {
            for (otherId, other) in modelSamplingDefaults
            where otherId != modelId && other.defaultModel {
                var cleared = other
                cleared.defaultModel = false
                modelSamplingDefaults[otherId] = cleared
                logger.info("Previous default cleared: \(otherId)")
            }
        }
        modelSamplingDefaults[modelId] = config
        syncPinnedModelsToPool()
        logger.info("Sampling config updated for model: \(modelId)")
    }

    /// Batch-update sampling configs in a single actor mailbox round-trip.
    func updateSamplingConfigs(_ configs: [String: ModelSamplingConfig]) {
        for (modelId, config) in configs {
            modelSamplingDefaults[modelId] = config
        }
        syncPinnedModelsToPool()
        logger.info("Batch sampling config updated for \(configs.count) models")
    }

    func resetSamplingConfig(modelId: String) {
        modelSamplingDefaults.removeValue(forKey: modelId)
        reseedConfigDefaultIfNeeded()
        syncPinnedModelsToPool()
        logger.info("Sampling config reset to defaults for model: \(modelId)")
    }

    func resetAllSamplingConfig() {
        modelSamplingDefaults.removeAll()
        reseedConfigDefaultIfNeeded()
        syncPinnedModelsToPool()
        logger.info("All sampling configs reset to defaults")
    }

    /// config.yaml `models.default` is the persistent truth. A sampling
    /// reset must drop tuning knobs, never the config-authored default
    /// (a reset that eats the default 400s every model-less request until
    /// reboot, contradicting the restart-seed in init at 43a59c3).
    private func reseedConfigDefaultIfNeeded() {
        guard pureDefaultModelId(defaults: modelSamplingDefaults) == nil else { return }
        guard !config.defaultModelId.isEmpty else { return }
        var seeded = ModelSamplingConfig()
        seeded.defaultModel = true
        modelSamplingDefaults[ModelStore.normalizeModelId(config.defaultModelId)] = seeded
    }

    // MARK: - Tracked Task Management

    func registerTrackedTask(_ task: Task<Void, Never>) async {
        trackedTasks.append(task)
    }

    func removeTrackedTask(_ task: Task<Void, Never>) async {
        trackedTasks.removeAll { $0 == task }
    }

    // MARK: - Single Model Unload (hot-switch support)

    /// Unload a single model from the pool, releasing GPU memory.
    /// Waits for active sessions to drain before removing.
    ///
    /// Keeps model in `loadingModels` during the entire drain + cleanup
    /// window so that concurrent `acquire()` calls will wait rather than trigger
    /// a reload of a model being actively cleaned up.
    /// Respects `Task.isCancelled` throughout the drain loop. Cancelling
    /// the unload aborts cleanup and puts the model back in `loadedModels`.
    ///
    /// - Parameter modelId: The model to unload
    /// - Returns: `true` if the model was unloaded, `false` if it wasn't loaded
    @discardableResult
    func unloadModel(_ modelId: String) async -> Bool {
        guard let model = loadedModels.removeValue(forKey: modelId) else {
            logger.info("Model not loaded, skip unload: \(modelId)")
            return false
        }

        // mark as loading so concurrent acquire() won't trigger reload.
        // Deliberately the raw slot, not beginLoad(): this is a teardown borrowing the mutex,
        // and a clock on it would make the load-disclosure surface report progress for bytes
        // that are being freed, not fetched.
        loadingModels.insert(modelId)
        defer { loadingModels.remove(modelId) }

        logger.info("Unloading model: \(modelId)")

        // Wait for active sessions to naturally drain (up to 30s)
        // Responds to Task cancellation, if cancelled, restore model and abort.
        let deadline = ContinuousClock.now + .seconds(30)
        while model.activeSessions > 0, ContinuousClock.now < deadline {
            do {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                // Task was cancelled. Restore model to loaded state and abort cleanup
                loadedModels[modelId] = model
                logger.info("Unload cancelled, model restored: \(modelId)")
                return false
            }
        }

        if model.activeSessions > 0 {
            logger.warning(
                "Model \(modelId) still has \(model.activeSessions) active sessions — force releasing"
            )
        }

        model.cleanup()

        // Also clear cached tokenizer to free memory
        await tokenizerManager.removeTokenizer(for: modelId)

        // Clear sampling overrides so next load uses defaults
        modelSamplingDefaults.removeValue(forKey: modelId)

        // Clear session pool to prevent dangling GPU weight references
        await sessionPool?.clear(modelId: modelId)

        // Clear LRU access timestamp
        modelLastAccess.removeValue(forKey: modelId)

        // Observations made under this model's previous cache topology no longer describe
        // it. A reload can land on different quantization/capacity, so the published
        // `prefixReuse` must go back to `not_observed` rather than keep the old claim.
        prefixReuse.forget(modelId: modelId)
        // Same rule for video: the weights that earned the claim are gone, so the
        // claim goes back to `not_observed` rather than outlive them.
        videoDeliveries.forget(modelId: modelId)
        // And for function calling: `tool_call_delivery` goes back to `not_observed`.
        toolCallDeliveries.forget(modelId: modelId)
        // And for the template measurement: whether this checkpoint renders tools was read
        // off these weights. A reload may be a different checkpoint under the same id, so
        // the answer is re-measured at load rather than trusted from before.
        await ToolProseLedger.shared.forget(modelId: modelId)
        // And for thinking control: `reasoningEffort` goes back to `not_observed`, so a
        // reload re-measures instead of refusing on an answer from weights that are gone.
        reasoningEfforts.forget(modelId: modelId)
        // And for the KV price: the bytes that earned it are gone, so a reload re-prices
        // rather than reserving at a checkpoint that may no longer be the one loaded.
        await KVCachePriceLedger.shared.forget(modelId: modelId)

        logger.info("Model unloaded: \(modelId)")
        return true
    }

    // MARK: - Prefix reuse accounting

    /// Account one completed turn against the prefix cache: fold it into the per-model ledger
    /// the surface publishes, and say out loud which way it went.
    ///
    /// Both halves read the same upstream `GenerateCompletionInfo` pair
    /// (`promptTokenCount` / `cachedPromptTokenCount`), so the log line and
    /// `GET /v1/models/:model/kv-cache` cannot disagree about a turn. Taking the pair in one
    /// call is also what keeps the two generation paths from drifting: the MTP speculative
    /// path recorded into the ledger while the standard path alone warned about a full
    /// re-prefill, so a warm MTP turn was silent either way.
    ///
    /// Wording rules and why both outcomes must be spoken: `PrefixReuseStatement`
    /// (PrefixReuseLedger.swift). Gate: `PrefixReuseLedgerTests` + probe 01, which counts
    /// these lines and requires them to add up against the wire per turn.
    func accountPrefixReuse(
        convKey: String,
        modelId: String,
        withheldMessages: Int,
        prefilled: Int,
        cached: Int,
        promptSeconds: Double
    ) {
        prefixReuse.record(
            modelId: modelId,
            warm: PrefixReuseLedger.isWarm(withheld: withheldMessages, cached: cached),
            prefilled: prefilled,
            cached: cached,
            promptSeconds: promptSeconds)

        switch PrefixReuseStatement.decide(
            convKey: convKey,
            withheld: withheldMessages,
            prefilled: prefilled,
            cached: cached,
            promptMs: Int(promptSeconds * 1000)
        ) {
        case .nothing:
            break
        case .reused(let message):
            logger.notice("\(message)")
        case .noReuse(let message):
            logger.warning("\(message)")
        }
    }

    // MARK: - Graceful Shutdown

    func shutdown() async {
        let tasksToWait = trackedTasks
        trackedTasks.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for task in tasksToWait {
                group.addTask {
                    task.cancel()
                    _ = await Task { await task.value }.value
                }
            }
        }
        logger.info("All tracked inference tasks cancelled")

        // upstream: MLXLanguageModel.evictAll() L498. Clear global ModelCache
        #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
        if #available(macOS 27.0, iOS 27.0, *) {
            await MLXLanguageModel.evictAll()
        }
        #endif

        if let pool = sessionPool {
            await pool.clear()
        }

        for model in loadedModels.values {
            model.cleanup()
        }
        loadedModels.removeAll()
    }
}

// MARK: - Pure Per-Model Settings helpers (testable without a live pool)

/// Resolve the default model id from a set of per-model configs.
///
/// Deterministic: the lexicographically-smallest model id flagged `defaultModel == true`
/// wins. Returns `nil` when no model has been flagged as default.
internal func pureDefaultModelId(defaults: [String: ModelSamplingConfig]) -> String? {
    defaults
        .sorted { $0.key < $1.key }
        .first(where: { $0.value.defaultModel })?.key
}

/// Pure, exact-value-testable MTP-drafter admission + drafter-model-id selection, factored
/// out of `EnginePool`'s self-spec path so the generation whitelist is a single source of
/// truth (and can never silently regress in two places). Mirrors upstream mlx-swift-lm,
/// which discovers drafter architectures and resolves them by `model_type`, so the
/// admission here decides only family and companion id, never a drafter class.
///
/// - Returns `(admit: false, drafterModelId: nil)` for families with no known compatible
///   drafter (unknown → skip, to prevent token-table mismatch).
/// - Qwen self-spec (3.5/3.6/3.8, Qwen3.8-Flash-Next, Qwen4-35B-A3B): the `mtp.*` weights
///   live in the target's own checkpoint; `model_type` (`qwen3_5`, `qwen4_exp`,
///   `qwen4_moe`) picks the architecture, so `drafterModelId == modelId` — no separate
///   assistant repo.
/// - Gemma-4: a distinct assistant checkpoint selected by size marker (12B/31B/26B-default),
///   per upstream mlx-swift-lm#415 (78eaa5b).
internal func pureMTPDrafterSelection(
    modelId: String,
    targetIsVlm: Bool = false,
    embeddedMTPHead: Bool = true
) -> (admit: Bool, drafterModelId: String?, usesVisionLanguageRegistry: Bool) {
    let lower = modelId.lowercased()
    let isGemma = lower.contains("gemma")
    let isQwen =
        lower.contains("qwen3.5") || lower.contains("qwen3.6") || lower.contains("qwen3.8")
        || lower.contains("qwen4")
    if !isGemma && !isQwen {
        return (false, nil, false)
    }
    if isQwen {
        // A checkpoint without its own head drafts from the standalone companion
        // repo upstream registers in the `<main>-MTP-4bit` shape
        // (MTPDrafterRegistry.qwen3_8_27b_mtp_4bit; the 35B-A3B pair on disk is
        // mlx-community/Qwen3.6-35B-A3B-MTP-4bit). The VLM registry half is the
        // engine decision upstream leaves to the caller: standalone Qwen MTP
        // checkpoints carry an empty vision_config for both target families, so
        // only the loaded target says which drafter class fits it.
        let drafter = embeddedMTPHead ? modelId : standaloneMTPCompanionId(for: modelId)
        return (true, drafter, targetIsVlm)
    }
    let drafter: String
    if lower.contains("12") {
        drafter = "mlx-community/gemma-4-12B-it-assistant-bf16"
    } else if lower.contains("31") {
        drafter = "mlx-community/gemma-4-31B-it-assistant-bf16"
    } else {
        drafter = "mlx-community/gemma-4-26B-A4B-it-assistant-bf16"
    }
    // The Gemma-4 assistant lives in the shared registry whatever the target
    // family (its type declares no visionLanguage override), so VLM never
    // re-routes it.
    return (true, drafter, false)
}

/// Standalone companion id: `X-4bit` → `X-MTP-4bit`, plain `X` → `X-MTP-4bit`.
/// The registered companion keeps the main repo's quantization marker
/// (`Qwen3.8-27B` → `Qwen3.8-27B-MTP-4bit`), so the marker is carried, not guessed.
private func standaloneMTPCompanionId(for modelId: String) -> String {
    let lower = modelId.lowercased()
    guard let range = lower.range(of: #"-\d+(\.\d+)?bit$"#, options: .regularExpression) else {
        return modelId + "-MTP-4bit"
    }
    let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
    let insertAt = modelId.index(modelId.startIndex, offsetBy: offset)
    return modelId[..<insertAt] + "-MTP" + modelId[insertAt...]
}

// MARK: - Pressure corroboration

extension EnginePool {
    /// Is a machine-level pressure reading actually attributable to this app?
    ///
    /// Returns the verdict plus the numbers for the log line so the operator can
    /// see why a pressure event did or did not cost anything. No tracker means we
    /// cannot tell, and "cannot tell" protects memory: assume it is ours.
    func pressureCorroboration() async -> (ours: Bool, ownGB: String, budgetGB: String) {
        guard let tracker = memoryTracker else { return (true, "unknown", "unknown") }
        let own = await tracker.gpuActiveMemoryBytes()
        let budget = await tracker.getBudget()
        let fraction = budget > 0 ? Double(own) / Double(budget) : 0
        let ours = HardwareRouter.pressureIsOurs(
            gpuFraction: fraction,
            reclaimableBytes: HardwareRouter.reclaimableMemoryBytes(),
            memSizeBytes: HardwareRouter.physicalMemoryBytes()
        )
        return (ours, Self.gigabytesText(own), Self.gigabytesText(budget))
    }

    private static func gigabytesText(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1_073_741_824)
    }
}
