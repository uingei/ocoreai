// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
// ModelManager.swift. Single source of truth for all model management.
//
// Replaces ModelRepositoryState + ModelsState with one @Observable class.
//
// Responsibilities:
//  1. Hub search (HF / ModelScope). Via dedicated SearchClients
//  2. Model load/download via EnginePool. Unified progress tracking
//  3. Local model list. Single [ModelID] array, always fresh
//  4. Error state. Typed RepositoryError
//
// Uses ModelIdentity for prefix-free model identifiers.

import Foundation
import Observation

// MARK: - Unified Error Type

enum RepositoryError: LocalizedError {
    case engineUnavailable
    /// A hub search failed. `hub` names WHICH hub, `reason` carries the
    /// underlying error verbatim. Codex TUI shape: the user reads what
    /// actually broke, not "An error occurred" (the previous dead-end).
    case hubSearchFailed(hub: HubSource, reason: String)
    case loadFailed(String)
    case deleteFailed(String)
    case errorOccurred
    /// Search completed fine; the query just matched nothing. Deliberately
    /// distinct from .hubSearchFailed. "nothing found" and "couldn't
    /// search" are different states with different remedies (HIG).
    case noResults

    var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            return StringKey.engineNotAvailable.l
        case .hubSearchFailed(let hub, let reason):
            var s = String(
                format: StringKey.modelSearchFailedFormat.l,
                hub == .huggingFace ? "Hugging Face" : "ModelScope",
                reason)
            // Name the lever that fixes this exact failure (the mirror
            // toggle lives in Settings; env-first users keep HF_ENDPOINT).
            s +=
                " "
                + (hub == .huggingFace
                    ? StringKey.modelSearchFailedHFHint.l
                    : StringKey.modelSearchFailedMSHint.l)
            return s
        case .loadFailed(let msg):
            return "\(StringKey.modelLoadError.l): \(msg)"
        case .deleteFailed(let msg):
            return "\(StringKey.modelDeleteError.l): \(msg)"
        case .errorOccurred:
            return StringKey.modelErrorOccurred.l
        case .noResults:
            return StringKey.modelSearchNoResults.l
        }
    }
}

// MARK: - Wait Face

/// What the Models page owes the user for one model id, decided from the progress store and
/// this window's task. Never from `downloadingModelId` alone. A boot prewarm or a
/// wire-triggered load lands gigabytes for minutes while `downloadingModelId` stays empty, and a
/// page gated on it rendered no wait at all to exactly the user the failure banner routes here.
/// `stoppable` stays with the window that owns the task: observing an engine-initiated fetch
/// honestly includes saying you cannot stop it from here (the pool's prewarm task has no cancel
/// affordance, that half stays open in `docs/agent/open-items.md`).
enum ModelWaitFace: Equatable {
    /// Nothing is landing for this id and no window is waiting on it. Show the action.
    case idle
    /// Bytes are in flight, measured by the store, whoever began the fetch.
    case downloading(progress: OcoreaiDownloadProgressState, stoppable: Bool)
    /// This window waits on a load that has reported no bytes yet. A local read, or the hub
    /// resolving config before it fetches. The spinner claims no size it has not measured.
    case loadingWithoutBytes(stoppable: Bool)

    /// Whether a wait is live for this id. What the resumable badge and the row's `.task(id:)`
    /// ask. Not the face itself: a face carries moving bytes, and keying `.task(id:)` on it would
    /// re-fire the row's disk walk on every tick.
    var isLive: Bool {
        switch self {
        case .idle: return false
        case .downloading, .loadingWithoutBytes: return true
        }
    }

    /// Pure: three inputs, no environment, so the exact render decision is reachable from a test
    /// with an isolated store instead of `.shared` (process-global state is leased, never set).
    /// Both ids normalize the way the store is keyed (prefix-stripped), or a `mscope:` row finds
    /// nothing and reports silence as absence.
    static func resolve(
        modelId: String,
        ownedModelId: String,
        hasOwnedTask: Bool,
        store: OcoreaiDownloadProgress,
    ) -> ModelWaitFace {
        let key = ModelStore.normalizeModelId(modelId)
        let owned = hasOwnedTask && ModelStore.normalizeModelId(ownedModelId) == key
        if let progress = store.progress(for: key), progress.active {
            return .downloading(progress: progress, stoppable: owned)
        }
        if owned { return .loadingWithoutBytes(stoppable: true) }
        return .idle
    }
}

// MARK: - Unified Model Manager

@Observable
@MainActor
final class ModelManager {
    // MARK: - Shared instance

    /// Singleton shared across all views. Ensures model list, progress
    /// and download state are consistent no matter which tab is active.
    static let shared = ModelManager()

    private init() {}

    // MARK: - Quick Load recommended models

    /// Recommended models for first-time users and empty-state quick load.
    /// Curated list of lightweight-to-medium models available on both HF and ModelScope.
    struct RecommendedQuickModel: Identifiable, Sendable {
        let id: String
        let descriptionKey: StringKey
        let hub: HubSource
    }

    /// Returns recommended models. The first-run default leads (a stranger who
    /// reaches the Models page must be able to quick-load the very model the
    /// first-run flow names — it led here only until 12-11, when the default
    /// moved to LFM3 and this list did not follow), then the Qwen family, then
    /// Gemma; the set spans lightest (0.8B) to heaviest (35B MoE).
    static var recommendedModels: [RecommendedQuickModel] {
        [
            // The first-run default (LiquidAI/LFM3-1.7B-MLX-4bit, ruling 12-03 / d7b14d97) —
            // resolves on ModelScope, verified Code 200 at the 12-05 move.
            RecommendedQuickModel(
                id: "LiquidAI/LFM3-1.7B-MLX-4bit",
                descriptionKey: .quickModelLFM3,
                hub: .modelScope
            ),
            // Qwen 系列 → ModelScope 为主
            RecommendedQuickModel(
                id: "mlx-community/Qwen3.5-0.8B-4bit",
                descriptionKey: .quickModelQwen35,
                hub: .modelScope
            ),
            RecommendedQuickModel(
                id: "mlx-community/Qwen3.8-27B-4bit",
                descriptionKey: .quickModelQwen38,
                hub: .modelScope
            ),
            RecommendedQuickModel(
                id: "mlx-community/Qwen3.6-35B-A3B-4bit",
                descriptionKey: .quickModelQwen36,
                hub: .modelScope
            ),
            // Qwen4-35B-A3B (mlx-community oQ4e-mtp, self-spec MTP head). The quant
            // is HF-side (mlx-community); the size on the card is the live tree
            // measurement, not an estimate. Qwen3.8-Flash-Next is deliberately NOT
            // here: its oQ4h-ngram-mtp quant measures 178 GB (43 shards, measured
            // 12-21) — a stranger's empty state must not lead to that download;
            // it loads by id like any other model and runs on this host daily.
            RecommendedQuickModel(
                id: "mlx-community/Qwen4-35B-A3B-oQ4e-mtp",
                descriptionKey: .quickModelQwen4A3B,
                hub: .huggingFace
            ),
            // Gemma 系列 → HuggingFace 为主
            RecommendedQuickModel(
                id: "mlx-community/gemma-4-e2b-it-4bit",
                descriptionKey: .quickModelGemmaE2B,
                hub: .huggingFace
            ),
            RecommendedQuickModel(
                id: "mlx-community/gemma-4-26b-a4b-it-4bit",
                descriptionKey: .quickModelGemma26B,
                hub: .huggingFace
            ),
        ]
    }

    // MARK: - Search state

    /// A query and its results are one fact. The search field writes `searchQuery` straight
    /// through, so the rule lives with the state and not in a helper the view never called: a box
    /// the user emptied must not keep rendering the search it just cleared.
    var searchQuery: String = "" {
        didSet {
            guard searchQuery.isEmpty else { return }
            hfResults = []
            msResults = []
            currentError = nil
        }
    }
    /// Leaving a hub drops the list of the hub left behind; arriving somewhere does not invent one.
    var selectedSource: HubSource = .huggingFace {
        didSet {
            guard oldValue != selectedSource else { return }
            if selectedSource == .huggingFace {
                msResults = []
            } else {
                hfResults = []
            }
        }
    }
    var isSearching: Bool = false

    var hfResults: [HFHubModel] = []
    var msResults: [MSHubModel] = []

    // MARK: - Download state

    var isDownloading: Bool = false
    var downloadingModelId: String = ""
    /// Live download task. The GUI's Stop button cancels exactly this task.
    /// Cancellation propagates through EnginePool.acquire into the downloader,
    /// which KEEPS the temp bytes: next attempt resumes from offset, no
    /// re-download (user intent is "pause", not "delete").
    private var downloadTask: Task<Bool, Never>?
    /// Identity token for downloadTask (Task is a struct, no ===).
    private var downloadTaskID: UInt?

    /// Bumped by ``runWaitTicker`` while any wait is live. `OcoreaiDownloadProgress` is
    /// deliberately not `@Observable` (its writers are downloader threads. See its header), so a
    /// row that renders live bytes must be re-rendered by someone; this is that someone, and the
    /// only reason a view reads it. Without it the ring sat at the 0%/0 B sampled when the fetch
    /// began for the whole 794 s of a cold default-model download.
    var waitTick: Int = 0

    /// The face this page renders for `modelId` right now. Reads ``waitTick`` inside so every
    /// caller re-renders as bytes move. The Observation tracker records reads made inside a
    /// method of the observed object. `store` is injectable for tests, mirroring
    /// `ModelLoadProgress.measure`.
    func waitFace(
        for modelId: String,
        store: OcoreaiDownloadProgress = .shared,
    ) -> ModelWaitFace {
        _ = waitTick
        return ModelWaitFace.resolve(
            modelId: modelId,
            ownedModelId: downloadingModelId,
            hasOwnedTask: downloadTask != nil,
            store: store,
        )
    }

    /// One loop for the whole Models page: fast while a wait is live (this window's task OR the
    /// store's own rows. The prewarm lands bytes with neither flag set here), a presence check
    /// when nothing moves. The idle branch costs one lock and a `contains` per 2 s.
    ///
    /// It also ends the waits honestly: disk and pool facts (the resumable badge, a pool
    /// "loading" card) only move on a refresh, so the loop re-reads them once when a transfer
    /// ends, and re-reads on the slow tick ONLY while a pool "loading" card is on screen. A
    /// disk-backed load shows no store row and no window task, and this bounds how long its
    /// "启动中" can outlive the load it names. The condition is self-limiting: the refresh that
    /// reports ready clears the flag it polls.
    func runWaitTicker(store: OcoreaiDownloadProgress = .shared) async {
        var wasLive = false
        while !Task.isCancelled {
            if store.hasActiveDownloads() || isDownloading {
                waitTick &+= 1
                wasLive = true
                try? await Task.sleep(for: .milliseconds(500))
            } else {
                if wasLive || localModels.contains(where: \.isPoolLoading) {
                    wasLive = false
                    await refreshLocalModels()
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: - Local models (single source of truth)

    var localModels: [ModelID] = []

    /// M7: ready-model directory (就绪模型目录) shown in the Models tab footer.
    var readyRootPath: String = ModelStore.root.path

    /// Models currently serving inference requests (activeSessions > 0).
    /// Updated alongside localModels during refresh.
    var servingModelIds: Set<String> = []

    // MARK: - Error state (typed)

    var currentError: RepositoryError?

    // MARK: - EnginePool accessor

    private var _enginePool: EnginePool? {
        OcoreaiEngine.shared.activeEnginePool
    }

    // MARK: - Search

    /// Search the selected Hub source and populate the corresponding results array.
    func search(_ query: String) async {
        guard !query.isEmpty else {
            hfResults = []
            msResults = []
            return
        }

        // Guard against concurrent searches. Skip if one is already running
        guard !isSearching else { return }

        isSearching = true
        currentError = nil

        switch selectedSource {
        case .huggingFace:
            let results = await _searchHF(query)
            hfResults = results
            // Honest split: a failed search already set .hubSearchFailed in
            // the catch. Empty-results-overwrite would bury "couldn't
            // search" under "nothing found" (two different remedies).
            if results.isEmpty && currentError == nil {
                currentError = .noResults
            }
        case .modelScope:
            let results = await _searchMS(query)
            msResults = results
            if results.isEmpty && currentError == nil {
                currentError = .noResults
            }
        }

        isSearching = false
    }

    private func _searchHF(_ query: String) async -> [HFHubModel] {
        let client = HuggingFaceSearchClient()
        do {
            return try await client.search(query: query, limit: 30)
        } catch {
            currentError = .hubSearchFailed(hub: .huggingFace, reason: error.localizedDescription)
            return []
        }
    }

    private func _searchMS(_ query: String) async -> [MSHubModel] {
        // Inject MODELSCOPE_TOKEN so search hits (including gated repos) work correctly
        // Priority: env var > UserDefaults (persisted from Settings UI)
        let msToken = SettingsStore.shared.modelScopeToken
        let client = ModelScopeSearchClient(token: msToken)
        do {
            let result = try await client.search(keyword: query, pageSize: 30)
            return result.models
        } catch {
            currentError = .hubSearchFailed(hub: .modelScope, reason: error.localizedDescription)
            return []
        }
    }

    // MARK: - Load / Download

    /// Acquire a model from the EnginePool (triggers download if needed), then release.
    /// Refreshes the local model list afterwards.
    ///
    /// Uses `selectedSource` to determine the Hub source. Prevents ModelScope results
    /// from being routed to HuggingFace due to bare "org/repo" string ambiguity.
    @discardableResult
    func load(_ modelId: String) async -> Bool {
        await trackedLoad(modelId, hub: selectedSource)
    }

    /// Quick-load a recommended model by its identity.
    @discardableResult
    func quickLoad(_ model: RecommendedQuickModel) async -> Bool {
        await trackedLoad(model.id, hub: model.hub)
    }

    /// Wrap the acquire/download in a cancellable task the Stop button can
    /// reach. Awaiting `task.value` inside the same call keeps the existing
    /// semantics for every caller while giving cancellation a handle.
    private func trackedLoad(_ modelId: String, hub: HubSource?) async -> Bool {
        let task = Task { await self.load(modelId, hub: hub) }
        let id = UInt.random(in: UInt.min ... UInt.max)
        downloadTask = task
        downloadTaskID = id
        let ok = await task.value
        if downloadTaskID == id {
            downloadTask = nil
            downloadTaskID = nil
        }
        return ok
    }

    /// Cancel the in-flight download (GUI Stop button). The downloader keeps
    /// its `.download-*` temp bytes on cancellation, so pressing download
    /// again resumes from the byte offset instead of restarting (HIG:
    /// long-running operations are cancellable AND resumable; deleting 20
    /// GB of progress because the user paused would be a data-loss lie).
    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    /// Acquire a model from the EnginePool with an explicit Hub source override.
    /// - Parameters:
    ///   - modelId: The raw model ID (with or without prefix)
    ///   - hub: Override Hub source. When nil, ModelIdentity.parse uses its own heuristic.
    @discardableResult
    private func load(_ modelId: String, hub: HubSource?) async -> Bool {
        guard let pool = _enginePool else {
            currentError = .engineUnavailable
            return false
        }

        // Resolve identity with hub override
        let identity: ModelIdentity
        if let hub {
            identity = ModelIdentity.parse(modelId, hub: hub)
        } else {
            identity = ModelIdentity.parse(modelId)
        }
        let normalizedId = identity.prefixedId

        // Progress key = repoId (no prefix). Aligns UI with MLXBridge callbacks
        let progressKey = identity.repoId

        // EnginePool.acquire handles the cache check internally, so we route everything
        // through _downloadAndLoad for consistent progress tracking and semaphore gating.
        return await _downloadAndLoad(
            normalizedId: normalizedId, progressKey: progressKey, pool: pool)
    }

    private func _downloadAndLoad(
        normalizedId: String,
        progressKey: String,
        pool: EnginePool
    ) async -> Bool {
        // Acquire a download slot. Prevents concurrent downloads from
        // saturating disk I/O and rejects duplicate downloads of the same model.
        guard await DownloadSemaphore.shared.acquireOrWait(for: progressKey) else {
            currentError = .loadFailed("Model is already being downloaded")
            return false
        }
        defer { DownloadSemaphore.shared.release(for: progressKey) }

        isDownloading = true
        downloadingModelId = progressKey
        currentError = nil
        // No progress-store write here. The transfer lane (`MLXBridge.loadFromHub`) opens and
        // closes the row for this id. This caller is frequently just WAITING behind a load
        // someone else began (a boot prewarm holds the pool slot); its `finish` evicted a row
        // whose bytes the ring and `/v1/models`' `loadProgress` both still had to show.

        do {
            let handle = try await pool.acquire(model: normalizedId)
            // Use handle.release(). Real UUID sessionId from acquire()
            // (same fix as P0-2 above)
            await handle.release()

            await refreshLocalModels()

            isDownloading = false
            downloadingModelId = ""
            return true
        } catch {
            // User-initiated cancel is NOT an error to report, no banner.
            // Temp bytes are kept by the downloader; next tap resumes.
            if !(error is CancellationError) {
                currentError = .loadFailed(error.localizedDescription)
            }
            isDownloading = false
            downloadingModelId = ""
            return false
        }
    }

    // MARK: - Local models

    /// Refresh the list of currently loaded models from EnginePool,
    /// applying persisted sampling configs.
    func refreshLocalModels() async {
        guard let pool = _enginePool else { return }

        // The model set on disk may have changed since the last refresh (download
        // completed, model deleted/replaced), so the pool's cache of windows parsed
        // from each model's config.json must not survive it. A stale digit would
        // silently budget a re-downloaded model at its predecessor's capacity.
        await pool.invalidateDeclaredContextWindows()

        let entries = await pool.listModels()
        let store = SettingsStore.shared

        var models: [ModelID] = []
        var serving: Set<String> = []
        var configBatch: [String: ModelSamplingConfig] = [:]

        for entry in entries {
            let model = ModelID.fromListModels(entry)
            let config = store.loadSamplingConfig(for: model.id)
            configBatch[model.id] = config
            var info = model
            info.paramsCustomized = !config.isDefault
            models.append(info)
            // Track active inference sessions
            if let activeStr = entry["active_sessions"],
                let active = Int(activeStr), active > 0
            {
                serving.insert(model.id)
            }
        }

        // M7 (omlx 对齐): merge "ready but not loaded" models from the ready-model
        // directory. **Canonical dedup**. Loaded id is the EnginePool key (bare
        // `org/repo`, e.g. `mlx-community/Qwen3.5-4B-MLX-4bit`); discoverReady id
        // may carry `mscope:`/`hf:` prefix. Dedup on the canonical (prefix-stripped)
        // id or the same physical model shows twice and unload/delete no-op.
        let merged = Self.mergeLocalModels(
            loaded: models,
            ready: ModelStore.discoverReady(),
            samplingConfig: { store.loadSamplingConfig(for: $0) })
        localModels = merged.0
        servingModelIds = serving

        // Batch-apply all configs in a single actor mailbox round-trip
        if !configBatch.isEmpty {
            await pool.updateSamplingConfigs(configBatch)
        }
    }

    /// Pure merge of loaded models + disk-ready models, dedup by canonical id
    /// (prefix-stripped). Extracted from `refreshLocalModels` for unit test
    /// without EnginePool. `nonisolated`, no MainActor state touched, keeps it
    /// callable from synchronous unit tests.
    nonisolated static func mergeLocalModels(
        loaded: [ModelID],
        ready: [ModelStore.ReadyModel],
        samplingConfig: (String) -> ModelSamplingConfig
    ) -> ([ModelID], [String: ModelSamplingConfig]) {
        func canonical(_ id: String) -> String {
            if id.hasPrefix("mscope:"), id.count > 7 { return String(id.dropFirst(7)) }
            if id.hasPrefix("hf:"), id.count > 3 { return String(id.dropFirst(3)) }
            if id.hasPrefix("huggingface:"), id.count > 12 { return String(id.dropFirst(12)) }
            return id
        }
        var out: [ModelID] = []
        var configs: [String: ModelSamplingConfig] = [:]
        var seen = Set<String>()
        // Loaded entries first. They carry real metadata (max_context/vocab).
        for m in loaded {
            let key = canonical(m.id)
            guard seen.insert(key).inserted else { continue }
            out.append(m)
        }
        // Ready. Fill the roster; display id = canonical bare repo path
        // (same key space EnginePool.acquire/loadModel/sampling configs use).
        for r in ready {
            let key = canonical(r.id)
            guard seen.insert(key).inserted else { continue }
            let config = samplingConfig(key)
            configs[key] = config
            out.append(
                ModelID(
                    id: key,
                    maxContext: r.contextLength ?? 0,
                    isVlm: r.isVlm,
                    paramsCustomized: !config.isDefault,
                    isDrafterOnly: r.isDrafterOnly))
        }
        return (out, configs)
    }

    /// Load models on view appearance. Thin wrapper for .task{} usage.
    func loadModels() async {
        await refreshLocalModels()
    }

    /// Effective context window for a model. Override, else the window the model
    /// declares, else unknown.
    ///
    /// Forwarded to `EnginePool.effectiveContextWindow` rather than re-resolved
    /// here: the GUI and the engine must read ONE number, or the watermark shows a
    /// budget the engine is not enforcing. Without a pool (engine not up) the
    /// answer is unknown, which the callers render as "no number". Never a guess.
    func resolvedContextWindow(for modelId: String) async -> ResolvedContextWindow {
        guard let pool = _enginePool, !modelId.isEmpty else {
            return ResolvedContextWindow(tokens: nil, source: .unknown)
        }
        return await pool.effectiveContextWindow(modelId: modelId)
    }

    /// The same measured template capabilities used by the engine, or nil when
    /// unknown/ignored. The picker must not invent a word table for a model.
    func reasoningEffortOptions(for modelId: String) async -> ReasoningEffortOptions? {
        guard let pool = _enginePool, !modelId.isEmpty else { return nil }
        return await pool.reasoningEffortOptions(modelId: modelId)
    }

    /// Get model IDs as plain strings, for ChatView toolbar picker. The picker's claim is
    /// "this model can take a turn", so non-generating artifacts stay off it
    /// (``chatSelectableIds(_:)'`); the Models page reads `localModels` directly and keeps
    /// the full inventory — an artifact is still installed, and the user must see it there.
    func modelIdStrings() -> [String] {
        Self.chatSelectableIds(localModels)
    }

    /// Whether a turn for `modelId` can start without beginning a download: the model is
    /// resident or on disk (the picker's own list — loaded ∪ disk-ready), or the engine is
    /// not up yet, in which case the turn's own path answers the engine's absence honestly
    /// and the gate must not preempt it.
    ///
    /// A hub id with no weights on disk is NOT ready: starting it would begin an unconfirmed
    /// download. P12 makes a stranger's download a confirmed act — the first-run flow's
    /// button or the Models page's load — and the GUI's turn boundaries refuse this state
    /// instead of transferring gigabytes behind a chat spinner.
    func isReadyWithoutDownload(_ modelId: String) -> Bool {
        guard _enginePool != nil else { return true }
        return Self.isLocallyReady(modelId, localModels: localModels)
    }

    /// Pure half of ``isReadyWithoutDownload(_:)``: canonical (prefix-stripped) membership in
    /// the picker's list. `nonisolated`, so a unit test decides the fact with no EnginePool,
    /// no disk and no window — the same extraction shape `mergeLocalModels` uses.
    nonisolated static func isLocallyReady(_ modelId: String, localModels: [ModelID]) -> Bool {
        let canonical = ModelStore.normalizeModelId(modelId)
        return localModels.contains { ModelStore.normalizeModelId($0.id) == canonical }
    }

    /// Whether `modelId` names a known non-generating artifact: an embedding model, per the
    /// wire's one home (``EmbeddingService/embedderModelIds``), normalized first — picker ids
    /// carry `mscope:`/`hf:` prefixes while the id set holds bare ids, so a raw `contains`
    /// would not fire (the caveat registered 12-11). Such a container loads and then answers
    /// nothing (live-observed 10-06: 90 s no-return behind a chat spinner), which is why the
    /// GUI's chat surfaces never offer or run one.
    nonisolated static func isEmbedderModel(_ modelId: String) -> Bool {
        EmbeddingService.embedderModelIds.contains(ModelStore.normalizeModelId(modelId))
    }

    /// The chat picker's own list: what a turn may be handed. Artifacts stay off it — the
    /// picker's default selection is its first row, and an embedder id sorts ahead of the
    /// chat checkpoints, so the first row of an unfiltered list can be a model that can never chat.
    /// Two artifact kinds are known before any load: an embedder (``isEmbedderModel(_:)``, an id
    /// table) and a drafter-only checkpoint (`ModelStore.drafterOnlyModelTypes`, read from the
    /// checkpoint's own `model_type`) — the second was measured live 12-15 on the shipped bundle,
    /// where an MTP companion sat second in this picker. The Models page still lists both: an
    /// artifact is installed, and the wire's 400 `model_unsupported` stays the backstop for a
    /// third kind this filter does not know.
    /// Pure and `nonisolated` for the same reason as ``isLocallyReady(_:localModels:)``.
    nonisolated static func chatSelectableIds(_ models: [ModelID]) -> [String] {
        models.filter { !$0.isDrafterOnly && !isEmbedderModel($0.id) }.map { $0.id }
    }

    // MARK: - Convenience

    /// Unload a model from memory without removing cached files.
    @discardableResult
    func unload(_ modelId: String) async -> Bool {
        guard let pool = _enginePool else {
            currentError = .engineUnavailable
            return false
        }
        let ok = await pool.unloadModel(modelId)
        if ok {
            await SettingsStore.shared.resetSamplingConfig(for: modelId)
            await refreshLocalModels()
        }
        return ok
    }

    /// Delete a model: unload from memory, remove cached files from disk, clear settings.
    /// Returns true if the model was successfully removed.
    @discardableResult
    func deleteModel(_ modelId: String) async -> Bool {
        guard let pool = _enginePool else {
            currentError = .engineUnavailable
            return false
        }

        // 1. Unload from memory (best-effort. Continue even if not loaded)
        _ = await pool.unloadModel(modelId)
        await pool.clearUnsupportedLoad(modelId: modelId)

        // 2. Remove cached files from disk
        let identity = ModelIdentity.parse(modelId)
        do {
            try await deleteCachedFiles(for: identity)
        } catch {
            currentError = .errorOccurred
            return false
        }

        // 3. Clear persisted sampling config
        await SettingsStore.shared.resetSamplingConfig(for: modelId)

        // 4. Clear download progress state
        OcoreaiDownloadProgress.shared.finish(modelId: identity.repoId, success: false)

        currentError = nil
        await refreshLocalModels()
        return true
    }

    private func deleteCachedFiles(for identity: ModelIdentity) async throws {
        // M7: single source of truth. ModelStore.removeReady covers new root
        // + legacy Caches locations (discovery/clean only, never moved).
        switch identity.source {
        case .huggingFace(let repoId):
            try ModelStore.removeReady(repoId: repoId, source: "huggingFace")
        case .modelScope(let repoId):
            try ModelStore.removeReady(repoId: repoId, source: "modelScope")
        case .local(let path):
            // M7: user models registered under the ready root (local/<name>/)
            // are removed; external paths are left untouched.
            let fm = FileManager.default
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let readyLocal = ModelStore.localRoot.standardizedFileURL
            let target = url.standardizedFileURL
            guard fm.fileExists(atPath: target.path) else { return }
            if target.path == readyLocal.path || target.path.hasPrefix(readyLocal.path + "/") {
                try fm.removeItem(at: target)
            }
        }
    }

    /// Check if a specific model is currently downloading.
    func isDownloading(_ modelId: String) -> Bool {
        isDownloading && downloadingModelId == modelId
    }

}
