// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
// MLXBridge.swift. MLX inference bridge
//
// Compiled only when 'mlx' trait is active. Implements:
//  - MLXModelLoader (actor). Loads models via ModelScope, HF, or local path
//  - Sampling parameter bridge. MLXSamplingConfig → GenerateParameters
//  - Message conversion. ocoreai Message → mlx-swift-lm Chat.Message
//
// ### Architecture:
// - Models can be loaded from:
//  1. Local path: `/path/to/model/` or `~/path/to/model/`
//  2. ModelScope Hub: `mscope:Qwen/Qwen2.5-7B-Instruct`
//  3. HuggingFace Hub: `hf:mlx-community/Qwen3.5-4B`
//
// ### MLX Stack (mlx-swift-lm):
//  Auto-detect VLM via the processor config the checkpoint ships
//  (`preprocessor_config.json` or `processor_config.json`. See
//  `ModelStore.hasVisionProcessor`, the canonical predicate):
//    - VLM → VLMModelFactory.loadContainer(...). Supports images/video/audio
//    - LLM → LLMModelFactory.loadContainer(...). Text only
//
// Reference: MLXChatExample/Services/MLXService.swift (ml-explore upstream)
// Gold standard for native MLX loading pattern.

// MARK: - Imports

import Foundation
import HuggingFace
import Logging
import MLX
import MLXEmbedders
/// Native MLX download + tokenizer via swift-huggingface macros.
/// Auth auto-detected by HubClient from HF_TOKEN env var / filesystem.
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import MLXVLM
import Tokenizers

// MARK: - MLX Core (MLXArray, stacked. Needed by EmbeddingService)

// MARK: - MLXEmbedders Integration

// MARK: - HuggingFace Integration

// MARK: - MLXFoundationModels (gated: trait)
// SamplingModeMapper (MLXSamplingMode, resolveSamplingParameters) has only
// #if FoundationModelsIntegration, no _version guard, so it compiles on
// macOS 26 SDK too. MLXLanguageModel and other types use _version: 2 +
// @available(macOS 27.0, iOS 27.0, *) which gate them to macOS 27+.

#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import MLXFoundationModels
#endif

// MARK: - MLX Model Handle

/// Protocol for an MLX-loaded model handle. Hides MLX-specific types
/// so EngineManager can talk to it without directly importing MLXLLM.
protocol MLXModelHandle: Sendable {
    var modelContainer: MLXLMCommon.ModelContainer { get }
    var modelId: String { get }
    var layerCount: Int { get }
}

final class MLXModelHandleImpl: MLXModelHandle {
    let modelContainer: MLXLMCommon.ModelContainer
    let modelId: String
    let layerCount: Int

    init(modelContainer: MLXLMCommon.ModelContainer, modelId: String) {
        self.modelContainer = modelContainer
        self.modelId = modelId
        layerCount = 0
    }
}

extension MLXModelHandle {
    /// Does this checkpoint's own chat template write a tool declaration into the prompt?
    ///
    /// Measured by rendering, not by reading a config key: the same one-message feed goes
    /// through `applyChatTemplate` twice, once with no tools and once with a probe tool, and
    /// the token counts are compared. A template that iterates `tools` (Gemma-4 renders
    /// `<|tool>…<tool|>` per entry, `chat_template.jinja:196-203`) necessarily renders
    /// longer with the tool than without it; a template that ignores `tools` renders the
    /// same text twice.
    ///
    /// `nil` means the probe could not run. A template that throws on a toolless feed, or
    /// on any feed at all. That is *not* "does not render": the caller keeps the existing
    /// behaviour and says it never measured (AGENTS.md invariant 2).
    ///
    /// Cost: two template renders per model load, cached by ``ToolProseLedger``.
    ///
    /// - Returns: `true` when the checkpoint declares tools itself, `false` when it ignores
    ///   them, `nil` when the measurement did not run.
    nonisolated func chatTemplateRendersTools() async -> Bool? {
        let feed: [[String: any Sendable]] = [["role": "user", "content": "x"]]
        let probeTool: [String: any Sendable] = [
            "type": "function",
            "function": [
                "name": "__ocoreai_probe__",
                "description": "probe",
                "parameters": [
                    "type": "object", "properties": [:] as [String: any Sendable],
                ] as [String: any Sendable],
            ] as [String: any Sendable],
        ]
        let tokenizer = await modelContainer.tokenizer
        guard
            let bare = try? tokenizer.applyChatTemplate(messages: feed),
            let withTool = try? tokenizer.applyChatTemplate(messages: feed, tools: [probeTool])
        else {
            return nil
        }
        return withTool.count > bare.count
    }

    /// Does this checkpoint's own chat template read the `reasoning_effort` kwarg?
    ///
    /// Same evidence shape as ``chatTemplateRendersTools``: render one probe feed twice and
    /// compare, rather than reading a config key or grepping the jinja. The value handed in is
    /// ``ReasoningEffortWire.probeValue``. A string no effort table contains, so a template
    /// that reads the kwarg must either interpolate it (render differs) or reject it
    /// (validation raises); both count as "read it". A template that never names the variable
    /// renders the same bytes twice.
    ///
    /// Ambiguity fails OPEN: a render that cannot run at all, or that fails on the probe for
    /// a reason unrelated to the kwarg, returns nil. The caller keeps passing the caller's
    /// word through and says it never measured. Refusing a turn on an inference is the worse
    /// error (`ReasoningEffortLedger` header).
    ///
    /// Cost: one extra template render per model load, cached by ``ReasoningEffortLedger``.
    nonisolated func chatTemplateReadsReasoningEffort() async -> Bool? {
        let feed: [[String: any Sendable]] = [["role": "user", "content": "x"]]
        let tokenizer = await modelContainer.tokenizer
        guard let bare = try? tokenizer.applyChatTemplate(messages: feed) else {
            return nil
        }
        do {
            let probe = try tokenizer.applyChatTemplate(
                messages: feed,
                tools: nil,
                additionalContext: [ReasoningEffortWire.key: ReasoningEffortWire.probeValue]
            )
            return probe != bare
        } catch {
            return true
        }
    }
}

// MARK: - MLX Model Loader

/// Load an MLX model from local filesystem, ModelScope Hub, or HuggingFace.
///
/// VLM auto-detection: if the model directory declares a vision processor
/// (`preprocessor_config.json` or `processor_config.json`), it uses
/// `VLMModelFactory` instead of `LLMModelFactory`.
///
/// HF path: native `#hubDownloader()` + `#huggingFaceTokenizerLoader()` (zero handwritten code)
/// MS path:  custom `ModelScopeDownloader` (upstream has no ModelScope support)
/// Local:   auto-detect VLM vs LLM then load accordingly
actor MLXModelLoader {
    // MARK: - Configuration

    private let logger: Logger
    private let defaultHub: String
    private let modelScopeToken: String?

    init(
        logger: Logger,
        cacheBase _: URL? = nil,
        defaultHub: String = "modelscope",
        modelScopeToken: String? = nil,
        hfToken _: String? = nil,
    ) {
        // Single owner of MLX's recyclable buffer-cache limit for the whole process.
        //
        // App boot used to write its scheduler budget here too (70 GB on a 128 GB
        // host) and this line silently overwrote it. See App.swift. The value is
        // measured, not guessed: on M5 Max / 128 GB with
        // mlx-community/gemma-4-e2b-it-4bit, greedy 160-token completions ran
        // 42-46 tok/s at 256 MB versus 23.7 tok/s at 4 GB, because a larger cache
        // keeps freed device buffers resident instead of handing them back.
        //
        // Same value as upstream `MLXLanguageModel.configureGPUCacheOnce`
        // (mlx-swift-lm Libraries/MLXFoundationModels/MLXLanguageModel.swift:130),
        // applied here for the paths that have no MLXLanguageModel wrapper
        // (macOS <27 MLX lane + CoreAI lane).
        MLX.Memory.cacheLimit = 256 * 1024 * 1024
        self.logger = logger
        self.defaultHub = defaultHub
        self.modelScopeToken = modelScopeToken
        // hfToken is auto-detected by HubClient from HF_TOKEN env var. Kept for API compat
    }

    // MARK: - VLM Detection

    /// VLM detection for the loader. Delegates to ``ModelStore/hasVisionProcessor(at:fileManager:)``,
    /// the app's single canonical predicate.
    ///
    /// It used to test `processor_config.json` ALONE, while discovery
    /// (`ModelStore.discoverReady`) tested `preprocessor_config.json` alone. Two
    /// partial predicates on one fact meant loader and discovery could disagree in
    /// either direction: a Gemma 4 / Qwen3.5-style checkpoint (only
    /// `processor_config.json`) loaded as a real VLM but was advertised `vlm:false`,
    /// and a Gemma 3 / Qwen2.5-VL-style checkpoint (only
    /// `preprocessor_config.json`) was advertised as a VLM but loaded as a
    /// text-only LLM that cannot take images. Accepted set mirrors upstream
    /// `VLMModelFactory.loadProcessorConfig`
    /// (Libraries/MLXVLM/VLMModelFactory.swift:549-556).
    nonisolated static func isVLMModel(at directory: URL) -> Bool {
        ModelStore.hasVisionProcessor(at: directory)
    }

    /// The measured weights-read handler, booking into the store the wait face and `/v1/models`
    /// already read. Installed whenever the loader can name the id. Upstream creates no reporter
    /// at all when the handler is nil, so a route that leaves it out is not "less chatty", it is
    /// unmeasured. The store drops a sample whose denominator was never measured, so no synthetic
    /// completion can publish a byte count the loader did not read.
    private static func storeWeights(for repoId: String) -> @Sendable (Foundation.Progress) -> Void
    {
        let key = ModelStore.normalizeModelId(repoId)
        return { progress in
            OcoreaiDownloadProgress.shared.updateWeights(progress, for: key)
        }
    }

    /// Load container auto-detecting VLM vs LLM from directory.
    ///
    /// `repoId` is what makes the read measurable: pass it and the byte count reaches
    /// ``ModelLoadProgress``; omit it and upstream reads the weights with nothing installed, which
    /// is how every ready-directory load was booked until 11-07 (the route is 6.8 s of mapping on
    /// the shipping default, and the wait said only "elapsed").
    @inline(never)
    func loadContainer(
        from directory: URL,
        repoId: String? = nil
    ) async throws -> MLXLMCommon.ModelContainer {
        var progress = LoadProgressHandlers()
        if let repoId {
            progress.weights = Self.storeWeights(for: repoId)
        }
        if MLXModelLoader.isVLMModel(at: directory) {
            logger.info("VLM model detected — using VLMModelFactory")
            return try await MLXVLM.VLMModelFactory.shared.loadContainer(
                from: directory,
                using: #huggingFaceTokenizerLoader(),
                progress: progress
            )
        }
        // LLM path
        return try await LLMModelFactory.shared.loadContainer(
            from: directory,
            using: #huggingFaceTokenizerLoader(),
            progress: progress
        )
    }

    // MARK: - Ready model dirs

    /// M7 (omlx 对齐):weights dir for a model that is already ready (就绪),or nil.
    /// `hf:`/`huggingface:` → HF ready dir;`mscope:` → MS ready dir;bare id → try HF then MS.
    static func readyWeightsDir(for modelId: String) -> URL? {
        if modelId.hasPrefix("hf:") {
            return ModelStore.hubReadyDir(String(modelId.dropFirst(3)))
        }
        if modelId.hasPrefix("huggingface:") {
            return ModelStore.hubReadyDir(String(modelId.dropFirst(12)))
        }
        if modelId.hasPrefix("mscope:") {
            return ModelStore.msReadyDir(String(modelId.dropFirst(7)))
        }
        // Bare repo id. Legacy convention defaulted org/repo to HF.
        if let hub = ModelStore.hubReadyDir(modelId) { return hub }
        return ModelStore.msReadyDir(modelId)
    }

    /// Does this target checkpoint carry its own MTP head? An embedded head shows
    /// up as `mtp.*` keys in the weights index; a standalone companion carries the
    /// head in its own 46-tensor repo (`fc`/`layers.*`, measured 12-15 on the
    /// 35B-A3B pair, whose main index holds zero `mtp.*` keys). An unreadable
    /// index answers `true`: that keeps the self-spec choice this seam shipped
    /// with, and a wrong `true` fails at the drafter's own load ladder — a wrong
    /// `false` would fetch a companion repo a checkpoint never had.
    nonisolated static func mtpHeadEmbedded(inTargetWeightsAt directory: URL) -> Bool {
        let index = directory.appendingPathComponent("model.safetensors.index.json")
        guard let data = try? Data(contentsOf: index),
            let doc = try? JSONDecoder().decode(SafetensorsIndex.self, from: data)
        else { return true }
        return doc.weightMap.keys.contains { $0.hasPrefix("mtp.") || $0.contains(".mtp.") }
    }

    private struct SafetensorsIndex: Decodable {
        let weightMap: [String: String]
        enum CodingKeys: String, CodingKey {
            case weightMap = "weight_map"
        }
    }

    /// Recursively sum directory size in bytes. Omlx-style: used for
    /// progress estimation during HF downloads where we can't inject a callback.
    private static func directoryByteCount(_ url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        var total: Int64 = 0
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.fileSizeKey])
            for item in contents {
                let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if item.hasDirectoryPath {
                    total += directoryByteCount(item)
                } else {
                    total += Int64(size)
                }
            }
        } catch {
            // Directory may have changed. Return what we got so far
        }
        return total
    }

    /// Start polling HF cache directory to estimate download progress.
    /// Returns a cancellable Task. Cancel it when download completes.
    /// Reports real disk bytes via `updateBytes` so UI shows honest progress.
    ///
    /// **mtime stall detection**: In addition to byte-count, track the
    /// modification date of the newest file. If byte count is flat AND
    /// newest file hasn't changed for `stallTimeout`, abort. Prevents
    /// false-positive stall warnings during multi-file sequential downloads
    /// where one file finishes before the next starts.
    private static func startHFProgressPolling(
        cacheDir: URL,
        modelId: String,
        logger: Logger
    ) -> Task<Void, Never> {
        Task.detached {
            let pollInterval: TimeInterval = 2
            // Seed initial state so the first update fires immediately
            var lastBytes: Int64 = directoryByteCount(cacheDir)
            var peakBytes: Int64 = lastBytes
            var expectedBytes: Int64 = max(lastBytes, 1)
            var idleCount = 0  // consecutive polls with no growth
            var lastMtime: Date? = newestModificationDate(in: cacheDir)
            let mtimeStallTimeout: TimeInterval = 90  // 90s mtime stagnation = stall

            // Report seed bytes immediately so UI can show from the start
            if lastBytes > 0 {
                OcoreaiDownloadProgress.shared.updateBytes(
                    completed: lastBytes,
                    total: max(expectedBytes, lastBytes + 1),
                    for: modelId
                )
            }

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pollInterval))

                let currentBytes = directoryByteCount(cacheDir)

                if currentBytes > lastBytes {
                    // Directory growing. Update expected based on observed growth curve
                    peakBytes = max(peakBytes, currentBytes)
                    // Refine expected size from growth rate; cap at 4x current to avoid wild overestimates
                    expectedBytes = min(max(expectedBytes, peakBytes * 2), currentBytes * 4)
                    OcoreaiDownloadProgress.shared.updateBytes(
                        completed: currentBytes,
                        total: max(expectedBytes, currentBytes + 1),
                        for: modelId
                    )
                    lastBytes = currentBytes
                    idleCount = 0
                    lastMtime = newestModificationDate(in: cacheDir)
                } else {
                    idleCount += 1
                    // mtime-based stall: if newest file hasn't changed,
                    // the downloader is truly stuck (not just between files)
                    if let currentMtime = newestModificationDate(in: cacheDir),
                        let last = lastMtime,
                        currentMtime.timeIntervalSince(last) == 0,
                        Date().timeIntervalSince(last) > mtimeStallTimeout
                    {
                        logger.warning(
                            "HF download stalled — mtime unchanged for ~\(Int(mtimeStallTimeout))s")
                        break
                    }
                    // Byte-count timeout. Catches empty cache edge case
                    if idleCount > 15 {
                        logger.warning("HF download polling stopped — no growth for ~30s")
                        break
                    }
                }
            }
        }
    }

    /// Return the newest modification date among files in `directory`.
    private static func newestModificationDate(in directory: URL) -> Date? {
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        do {
            var newest: Date? = nil
            let items = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey]
            )
            for item in items {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: item.path),
                    let mtime = attrs[.modificationDate] as? Date,
                    mtime > newest ?? Date(timeIntervalSince1970: 0)
                {
                    newest = mtime
                }
                // Recurse into subdirectories
                if item.hasDirectoryPath,
                    let subMtime = newestModificationDate(in: item),
                    subMtime > newest ?? Date(timeIntervalSince1970: 0)
                {
                    newest = subMtime
                }
            }
            return newest
        } catch {
            return nil
        }
    }

    // MARK: - Public Load

    /// Primary load entry point. Called by ``EnginePool``.
    /// Hub routing is handled by the loader's `defaultHub` configuration property,
    /// except for explicit "hf:" prefix override.
    func load(
        modelURL: URL,
        modelId: String,
        progressHandler: (@Sendable (Progress) -> Void)? = nil,
    ) async throws -> (any MLXModelHandle) {
        logger.info("Loading MLX model \(modelId) from \(modelURL.path)")
        let start = ContinuousClock.now

        // Local path
        if modelId.hasPrefix("/") || modelId.hasPrefix("~/") {
            logger.info("Loading local model: \(modelId)")
            let container = try await loadLocal(Path(modelId), modelId: modelId)
            logElapsed("MLX model \(modelId) loaded", start)
            return MLXModelHandleImpl(modelContainer: container, modelId: modelId)
        }

        // Ready-model shortcut。就绪模型目录(M7):weights already on disk under the
        // ready root (or a legacy location) load directly from disk, no download. M7:
        // omlx 对齐。就绪模型 = 目录里能直接 load. "no download" never meant "no
        // measurement": this is the route the shipping default takes on every warm start,
        // so it books the weights axis like every other one.
        if let readyDir = Self.readyWeightsDir(for: modelId) {
            logger.info("Loading ready model \(modelId) from \(readyDir.path)")
            let container = try await loadContainer(from: readyDir, repoId: modelId)
            logElapsed("MLX model \(modelId) loaded (ready dir)", start)
            return MLXModelHandleImpl(modelContainer: container, modelId: modelId)
        }

        // Determine hub provider. DefaultHub property decides, hf: prefix overrides
        let provider: HubProvider
        let repoId: String

        if modelId.hasPrefix("hf:") || defaultHub == "huggingface" {
            provider = .huggingFace
            repoId = modelId.hasPrefix("hf:") ? String(modelId.dropFirst(3)) : modelId
        } else {
            provider = .modelScope
            repoId = modelId
        }

        // Try configured provider, fall back to the other on failure
        func loadFromHubWithFallback() async throws -> MLXLMCommon.ModelContainer {
            let primaryName = provider == .modelScope ? "ModelScope" : "Hugging Face"
            do {
                return try await loadFromHub(
                    provider, repoId: repoId, modelId: modelId, progressHandler: progressHandler)
            } catch {
                let primaryFailure = error.localizedDescription
                logger.warning(
                    "\(primaryName) failed for \(modelId) — falling back: \(primaryFailure)")
                let fallback: HubProvider = provider == .modelScope ? .huggingFace : .modelScope
                let fallbackHub: HubReachability.Hub =
                    fallback == .huggingFace ? .huggingFace : .modelScope
                // The hub client owns no deadline we control, so ask the fallback whether it
                // can answer before spending the request on it. Measured 10-21 on a network
                // where huggingface.co is a black hole: this route never returned (no answer
                // after 300 s), and the id sat in EnginePool.loadingModels while it waited.
                // Existence is cheap (a reachable hub answers in <1 s); silence is not.
                switch await HubReachability.probe(hub: fallbackHub, repoId: repoId) {
                case .present:
                    return try await loadFromHub(
                        fallback, repoId: repoId, modelId: modelId,
                        progressHandler: progressHandler)
                case .absent(let status):
                    logger.warning(
                        "\(fallbackHub.name) has no repo \(repoId) (HTTP \(status)) — refusing instead of waiting"
                    )
                    throw AppError.modelNotFound(modelId)
                case .unreachable(let reason):
                    let unavailable = "\(fallbackHub.name) unreachable (\(reason))"
                    logger.warning("\(fallbackHub.name) unreachable for \(repoId): \(reason)")
                    throw AppError.modelUnavailable(
                        modelId: modelId,
                        reason:
                            "\(primaryName): \(primaryFailure); \(unavailable). Retry later, or point HF_ENDPOINT at a reachable mirror."
                    )
                }
            }
        }

        let container: MLXLMCommon.ModelContainer = try await loadFromHubWithFallback()

        logElapsed("MLX model \(modelId) loaded", start)

        return MLXModelHandleImpl(modelContainer: container, modelId: modelId)
    }

    // MARK: - Local Load

    func loadLocal(_ path: Path, modelId: String) async throws -> MLXLMCommon.ModelContainer {
        logger.info("Using local path for \(modelId): \(path.rawValue)")
        let directory = URL(fileURLWithPath: path.rawValue)
        do {
            return try await loadContainer(from: directory, repoId: modelId)
        } catch {
            logger.error("Local load failed for \(modelId): \(error.localizedDescription)")
            // An architecture refusal is final and must keep its type: stringed into
            // `localLoadFailed` it reaches the wire as the catch-all 503 again (measured
            // 12-09 on a local-path request for a refused checkpoint).
            if permanentModelTypeRefusal(error) != nil { throw error }
            throw MLXLoadError.localLoadFailed(
                path: path.rawValue, error: error.localizedDescription)
        }
    }

    func loadLocal(url: URL, fallback modelId: String) async throws -> MLXLMCommon.ModelContainer {
        do {
            return try await loadLocal(Path(url.path), modelId: modelId)
        } catch {
            // A refused architecture does not become loadable over the network: the hub
            // carries the same model_type, and the fallback would spend a full download
            // to receive the identical refusal.
            if permanentModelTypeRefusal(error) != nil { throw error }
            logger.warning(
                "Local path failed for \(modelId), trying hub: \(error.localizedDescription)")
        }

        let repoId = url.lastPathComponent
        return try await loadFromHub(.modelScope, repoId: repoId, modelId: modelId)
    }

    // MARK: - Hub Load

    enum HubProvider { case modelScope, huggingFace }

    /// Fetch and load from a hub.
    ///
    /// `progressHandler` stays the download axis (our poller/downloader owns it); the weights axis
    /// is booked by ``storeWeights(for:)`` off `repoId` on every route, so a stranger's very first
    /// cold load reports its own second half instead of leaving it to `elapsedSeconds`.
    @inline(never)
    func loadFromHub(
        _ provider: MLXModelLoader.HubProvider, repoId: String, modelId: String,
        progressHandler: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> MLXLMCommon.ModelContainer {
        let start = ContinuousClock.now

        // Strip prefix for progress tracking. UI components query by the plain repo id
        let progressKey =
            modelId.hasPrefix("mscope:")
            ? String(modelId.dropFirst(7))
            : modelId.hasPrefix("hf:")
                ? String(modelId.dropFirst(3))
                : modelId.hasPrefix("huggingface:")
                    ? String(modelId.dropFirst(12))
                    : modelId

        switch provider {
        case .modelScope:
            logger.info("Fetching from ModelScope (local-cache hit possible): \(repoId)")
            // Notify UI that download started. Store is thread-safe & synchronous;
            // no MainActor hop on the hot path (see DownloadProgressStore doc).
            OcoreaiDownloadProgress.shared.start(modelId: progressKey)
            let msDownloader = ModelScopeDownloader(token: modelScopeToken)
            let directory = try await msDownloader.download(
                id: repoId, revision: nil, matching: ModelStore.modelDownloadPatterns,
                useLatest: false,
                progressHandler: { [progressKey] progress in
                    // Forward to upstream progressHandler (e.g. MLXDownloadProgress on macOS 27)
                    progressHandler?(progress)
                    // Synchronous, thread-safe, no Task spawn on the progress tick.
                    OcoreaiDownloadProgress.shared.update(progress, for: progressKey)
                },
            )
            logElapsed("ModelScope download \(repoId) completed", start)
            do {
                // VLM auto-detection: loadContainer() probes the processor config
                let container = try await loadContainer(from: directory, repoId: repoId)
                OcoreaiDownloadProgress.shared.finish(modelId: progressKey, success: true)
                return container
            } catch {
                OcoreaiDownloadProgress.shared.finish(modelId: progressKey, success: false)
                throw error
            }

        case .huggingFace:
            // M7: 就绪模型目录。HubCache(cacheDirectory:) pins snapshots to
            // ModelStore.hubRoot (native blobs/snapshots layout, resume intact).
            // Same semantics as the #hubDownloader() macro, but addressable,
            // progress polling, discovery, and deletion all key off the same tree.
            // Auth auto-detected by HubClient from HF_TOKEN / keychain.
            // Equivalent to MLXChatExample: factory.loadContainer(from: downloader, ...)
            // VLM: try LLMModelFactory first, fall back to VLMModelFactory on error.
            logger.info("Fetching from HuggingFace (local-cache hit possible): \(repoId)")
            // Notify UI. Thread-safe store, no MainActor hop.
            OcoreaiDownloadProgress.shared.start(modelId: progressKey)

            // Progress poller watches the SAME directory the downloader writes
            // into (M8 flat layout, root/<org>/<name>). Watching the old
            // HubCache-blobs dir would never grow and trip the 90s stall
            // timeout on a real download.
            var hfPollDir = ModelStore.root
            for segment in repoId.split(separator: "/") where !segment.isEmpty {
                hfPollDir = hfPollDir.appendingPathComponent(String(segment))
            }

            // Start directory polling task for progress estimation
            let pollTask = Self.startHFProgressPolling(
                cacheDir: hfPollDir,
                modelId: progressKey,
                logger: logger
            )
            let readyDownloader = ReadyHubDownloader(
                hub: ModelStore.readyHubClient(), flatRoot: ModelStore.root)
            // The download axis on this route is the poller above, so only the weights axis is
            // handed to the factory. Two owners of one axis would book the same wait twice.
            var hubProgress = LoadProgressHandlers()
            hubProgress.weights = Self.storeWeights(for: repoId)

            do {
                let container = try await LLMModelFactory.shared.loadContainer(
                    from: readyDownloader,
                    using: #huggingFaceTokenizerLoader(),
                    configuration: ModelConfiguration(id: repoId),
                    progress: hubProgress
                )
                pollTask.cancel()
                OcoreaiDownloadProgress.shared.finish(modelId: progressKey, success: true)
                return container
            } catch {
                // LLM load failed. Try VLM factory (model may declare a processor config)
                logger.info(
                    "LLM load failed for \(repoId), trying VLM: \(error.localizedDescription)")
                do {
                    let container = try await MLXVLM.VLMModelFactory.shared.loadContainer(
                        from: readyDownloader,
                        using: #huggingFaceTokenizerLoader(),
                        configuration: ModelConfiguration(id: repoId),
                        progress: hubProgress
                    )
                    pollTask.cancel()
                    OcoreaiDownloadProgress.shared.finish(modelId: progressKey, success: true)
                    return container
                } catch {
                    pollTask.cancel()
                    OcoreaiDownloadProgress.shared.finish(modelId: progressKey, success: false)
                    throw error
                }
            }
        }
    }

    // MARK: - Path Type

    struct Path: ExpressibleByStringLiteral {
        let rawValue: String
        init(_ value: String) {
            rawValue = value
        }

        init(stringLiteral value: String) {
            rawValue = value
        }
    }

    // MARK: - MTP Drafter

    /// Load the drafter for one target. `usesVisionLanguageRegistry` is the
    /// engine's own decision, made off the loaded target (upstream docs: use the
    /// visionLanguage factory "when the verifier was loaded by VLMModelFactory"):
    /// standalone Qwen MTP checkpoints ship an empty `vision_config` for both
    /// target families, so no drafter metadata states it, and the text-side class
    /// validates only `Qwen35Model` targets — it rejects a `Qwen35MoE` target at
    /// the generation gate as a wire 500 (measured 12-15).
    func loadMTPDrafter(
        modelId: String,
        usesVisionLanguageRegistry: Bool = false
    ) async throws -> MLXLMCommon.MTPDrafterContainer {
        logger.info("Loading MTP drafter: \(modelId)")
        // The same first rung as `load`: a drafter whose weights are already
        // ready on disk loads directly. The hub branches below serve ids that
        // are not ready locally — a non-HF default hub would otherwise send a
        // ready id to the network and fail on a name the hub does not carry.
        let factory =
            usesVisionLanguageRegistry
            ? MLXLMCommon.MTPDrafterModelFactory.visionLanguage
            : MLXLMCommon.MTPDrafterModelFactory.shared
        if let readyDir = Self.readyWeightsDir(for: modelId) {
            logger.info("MTP drafter ready on disk: \(readyDir.path)")
            let drafter = try await factory.load(
                from: readyDir, using: NoOpTokenizerLoader())
            return MLXLMCommon.MTPDrafterContainer(context: drafter)
        }
        // ModelScope path
        if defaultHub != "huggingface" && !modelId.hasPrefix("hf:") {
            let msDownloader = ModelScopeDownloader(token: modelScopeToken)
            let drafter = try await factory.load(
                from: msDownloader as any Downloader,
                using: NoOpTokenizerLoader(),
                configuration: MLXLMCommon.ModelConfiguration(id: modelId)
            )
            return MLXLMCommon.MTPDrafterContainer(context: drafter)
        } else {
            let drafter = try await factory.load(
                from: ReadyHubDownloader(
                    hub: ModelStore.readyHubClient(), flatRoot: ModelStore.root),
                using: NoOpTokenizerLoader(),
                configuration: MLXLMCommon.ModelConfiguration(id: modelId)
            )
            return MLXLMCommon.MTPDrafterContainer(context: drafter)
        }
    }

    // MARK: - Teardown

    func teardown() {
        logger.info("MLXModelLoader teardown requested")
    }

    // MARK: - Helpers

    private func logElapsed(_ msg: String, _ start: ContinuousClock.Instant) {
        let elapsed = start.duration(to: ContinuousClock.now)
        let ms =
            Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        logger.info("\(msg) in \(String(format: "%.0fms", ms))")
    }
}

/// M8: addressable HuggingFace Downloader. Same contract as the `#hubDownloader()`
/// macro's generated `HubBridge`, but with two upgrades over HubCache:
///
/// 1. **Flat layout**. Weights land in `flatRoot/<org>/<name>/` (single root,
///    provider-agnostic identity, omlx `ms_downloader`/`HF_downloader` `target_dir = model_dir / repo_id`).
///    swift-huggingface `downloadSnapshot(to:)` (HubClient+Files.swift:1152) is the
///    exact API that omlx uses on the Python side (`local_dir=...` in
///    omlx/admin/hf_downloader.py:1772), so this is not a local invention.
/// 2. **Local-first**. Before any network is touched, check whether a ready
///    snapshot already exists at `flatRoot/<org>/<name>/` (non-empty `.safetensors`);
///    when present and `useLatest == false`, return it directly. Mirrors
///    `ModelScopeDownloader.download()` L121-125.
///
/// Conforms to `MLXLMCommon.Downloader`; resume/etag are handled inside the
/// upstream `downloadSnapshot(to:)` fast-path (cachedSnapshotPath → copy
/// snapshot to destination).
struct ReadyHubDownloader: MLXLMCommon.Downloader, @unchecked Sendable {
    let hub: HuggingFace.HubClient
    /// When nil, falls back to legacy HubCache behavior (backward compat for tests
    /// that don't set a root). In production this is `ModelStore.root`.
    let flatRoot: URL?

    init(hub: HuggingFace.HubClient, flatRoot: URL? = nil) {
        self.hub = hub
        self.flatRoot = flatRoot
    }

    /// Flat destination for `org/name`: `flatRoot/org/name`. Returns nil when no
    /// root is configured (legacy HubCache path) or id isn't in `org/name` shape.
    ///
    /// Internal (not private) so `@testable` tests can pin the containment rule on the real
    /// predicate. The same reasoning as `ChatViewModel`'s internal helpers.
    func flatTarget(for repoId: String) -> URL? {
        guard let root = flatRoot else { return nil }
        // Same rule as the ModelScope lane, from the same home (Core/HubRelativePath.swift):
        // the id is a relative path *under* the hub root, or there is no flat target and the
        // caller falls back to the SDK's own cache. The old form trimmed leading/trailing
        // slashes and skipped empty parts, but never looked for `..`, and upstream
        // `Repo.ID(rawValue:)` (swift-huggingface Repo.swift:200-207) accepts any two
        // slash-split components, so `../../x` sailed through it as namespace="..".
        guard let parts = try? HubRelativePath.components(repoId, field: "model"),
            parts.count >= 2
        else { return nil }
        var dir = root
        for part in parts {
            dir = dir.appendingPathComponent(part)
        }
        return dir
    }

    /// What `download(id:revision:matching:useLatest:)` would do, measured and fetched nowhere.
    ///
    /// Same short-circuit, same patterns, same guard as the real lane -- a plan that disagreed
    /// with the download it describes is worse than no plan. No byte is transferred and no
    /// model file is written; only the hub's file metadata and the cache dir are read.
    func plan(
        id: String,
        revision: String?,
        useLatest: Bool,
        matching patterns: [String] = ModelStore.modelDownloadPatterns
    ) async throws -> DownloadPlan {
        guard HuggingFace.Repo.ID(rawValue: id) != nil else {
            throw HuggingFaceDownloaderError.invalidRepositoryID(id)
        }
        let cacheDir = flatTarget(for: id) ?? ModelStore.hubRoot
        if flatTarget(for: id) != nil, !useLatest, allPatternsSatisfied(patterns, in: cacheDir) {
            return DownloadPlan(
                model: id, provider: "hf", requiredBytes: 0, remoteTotalBytes: nil,
                cachedBytes: DiskSpaceGuard.cachedBytes(in: cacheDir, patterns: patterns),
                freeBytes: DiskSpaceGuard.freeBytes(onVolumeHosting: cacheDir),
                wouldFit: true, basis: "locallySatisfied")
        }
        let measured = await DiskSpaceGuard.assess(
            hub: hub, repoId: id, revision: revision, patterns: patterns, cacheDir: cacheDir)
        return DownloadPlan(
            model: id, provider: "hf", requiredBytes: measured.requiredBytes,
            remoteTotalBytes: measured.remoteTotalBytes, cachedBytes: measured.cachedBytes,
            freeBytes: measured.freeBytes, wouldFit: measured.fits, basis: "measured")
    }

    func download(
        id: String,
        revision: String?,
        matching patterns: [String],
        useLatest: Bool,
        progressHandler: @Sendable @escaping (Foundation.Progress) -> Void
    ) async throws -> URL {
        guard let repoID = HuggingFace.Repo.ID(rawValue: id) else {
            throw HuggingFaceDownloaderError.invalidRepositoryID(id)
        }
        // Local-first: if every requested glob already matches a non-empty file
        // in the flat destination, skip the network entirely (ModelScopeDownloader
        // parity. Same semantics as firstMissingPattern, L121-125/664).
        // `useLatest == true` forces refresh semantics. Do not short-circuit.
        if !useLatest, let target = flatTarget(for: id),
            allPatternsSatisfied(patterns, in: target)
        {
            return target
        }
        // 1:1 with upstream HubBridge (#hubDownloader() macro): revision ?? "main".
        let rev = revision ?? "main"
        // Pre-flight disk guard (roadmap line 6): sizes come from the same
        // endpoint the bytes will come from (SDK host honors HF_ENDPOINT).
        // Unknown sizes or metadata failure → allow-through; the per-file
        // download guards remain the backstop.
        try await DiskSpaceGuard.ensureFits(
            hub: hub,
            repoId: id,
            revision: revision,
            patterns: patterns,
            cacheDir: flatTarget(for: id) ?? ModelStore.hubRoot)
        if let target = flatTarget(for: id) {
            return try await hub.downloadSnapshot(
                of: repoID,
                to: target,
                revision: rev,
                matching: patterns,
                progressHandler: { @MainActor progress in
                    progressHandler(progress)
                }
            )
        }
        // Legacy HubCache layout (flatRoot unset. Tests / pre-M8 callers).
        return try await hub.downloadSnapshot(
            of: repoID,
            revision: rev,
            matching: patterns,
            progressHandler: { @MainActor progress in
                progressHandler(progress)
            }
        )
    }

    /// Per-pattern presence check. Same contract as
    /// `ModelScopeDownloader.firstMissingPattern` / `matchesGlob` (L660-676):
    /// every glob in `patterns` must match at least one regular file directly
    /// under `dir`.
    ///
    /// An empty pattern list is NOT satisfied: `matching: []` means "the whole repo" to
    /// swift-huggingface (`DiskSpaceGuard.cachedBytes` reads it that way), so certifying it as
    /// "already here" let one stray file in the flat dir stand for a complete model, and the
    /// download endpoint answered `completed` without fetching the weights. Presence has to be
    /// provable per glob, or it is not claimed. Internal (not private) so `@testable` tests
    /// pin all three shapes -- satisfied, stray-only and empty -- without a network round trip.
    func allPatternsSatisfied(_ patterns: [String], in dir: URL) -> Bool {
        guard !patterns.isEmpty else { return false }
        let fm = FileManager.default
        guard
            let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return false }
        var files: [String] = []
        while let item = enumerator.nextObject() as? URL {
            // Skip, do not stop: a subdirectory in the model dir used to end the walk, so any
            // required file after it went unseen and the lane re-fetched bytes it already had.
            guard
                (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
                    == true
            else { continue }
            files.append(item.lastPathComponent)
        }
        for pattern in patterns {
            let matched = files.contains { name in
                if pattern.hasPrefix("*") {
                    let ext = pattern.drop { $0 == "*" }
                    return name.hasSuffix(ext)
                }
                return name == pattern
            }
            if !matched { return false }
        }
        return true
    }
}

// MARK: - KV Cache Typed Configuration

/// Extract effective quantization parameters from a ``KVCacheConfiguration``
/// for consumers (like ``GuidedGenerationLoop``) that still expect legacy
/// kvBits/kvGroupSize/quantizedKVStart scalars.
nonisolated func extractKVQuantizationParams(
    from config: MLXLMCommon.KVCacheConfiguration?
) -> (bits: Int?, groupSize: Int, compressionStart: Int) {
    guard let config = config else { return (nil, 64, 0) }
    let strategyId = config.strategy.identifier
    switch strategyId.rawValue {
    case "full-precision":
        return (nil, 64, 0)
    case "affine":
        return (4, 64, 0)
    case "turbo-quant":
        return (4, 64, 0)
    default:
        return (nil, 64, 0)
    }
}

/// Rows a rotating cache keeps beyond its attention window so a rewound conversation can
/// land on rows that are still resident.
///
/// Why this exists at all (measured 10-21, probe 27's repro): forking a session onto the
/// shared prefix is not enough on a checkpoint with sliding-window layers. Its rotating
/// caches report `maxTrimCount == 0` once the window has turned, so upstream's own
/// verify-and-downgrade turns the rewind into a rebuild and `cached_tokens` stays 0. The
/// reserve is what extends that limit (`CacheConfiguration.swift:299` hands
/// `kvCache.rewind.maxTokens` straight to `RotatingKVCache.rewindCapacity`; the exact
/// wording is at `KVCache.swift:1018`).
///
/// 1024 tokens is the distance an edit may sit from the current turn and still rewind
/// exactly; past it the engine rebuilds, which is the pre-#700 behaviour, not a failure.
/// The cost is storage only. It widens no attention window (`KVCacheConfiguration.Rewind`
/// is documented as adding rows "beyond each attention window without widening attention").
///
/// The number ships visible (`rewindReserve` on `GET /v1/models/:model/kv-cache`) and
/// overridable once at boot (`OCOREAI_KV_REWIND_RESERVE_TOKENS`); tuning it per model or
/// memory pressure stays the open item. A constant nobody can see is not a tunable.
enum KVCacheRewindReservePolicy {
    static let environmentVariable = "OCOREAI_KV_REWIND_RESERVE_TOKENS"
    static let defaultTokens = 1024

    /// `tokens > 0` requests the reserve; 0 is an explicit off (`makeKVCacheRewind`
    /// already degrades off to "no reserve requested"). `basis` names where the number
    /// came from and `rawEnvironment` quotes the operator's text whenever the env was in
    /// play. Including when it was refused, so a refused override is never silence.
    struct Resolution: Sendable, Equatable {
        let tokens: Int
        let basis: String
        let rawEnvironment: String?
    }

    /// Reads once (a global `let` resolves it lazily at first use); a later
    /// `setenv` cannot move a plan the caches were already built under.
    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Resolution {
        guard let raw = environment[environmentVariable] else {
            return Resolution(tokens: defaultTokens, basis: "default", rawEnvironment: nil)
        }
        if let value = Int(raw) {
            if value == 0 {
                return Resolution(tokens: 0, basis: "off", rawEnvironment: raw)
            }
            if value > 0 {
                return Resolution(tokens: value, basis: "environment", rawEnvironment: raw)
            }
        }
        // Negative or unparseable: leave the engine's behaviour at what it was before
        // the knob existed, and let `basis` say so. A typo must not silently retune.
        return Resolution(
            tokens: defaultTokens, basis: "invalid_environment", rawEnvironment: raw)
    }
}

let kvCacheRewindReserveResolution = KVCacheRewindReservePolicy.resolve()
let kvCacheRewindReserveTokens = kvCacheRewindReserveResolution.tokens

/// The reserve as upstream wants it. `Rewind.init` rejects `maxTokens <= 0`, so a disabled
/// reserve degrades to "no reserve requested" rather than to an error: the caller keeps
/// full-precision caches and pays a rebuild on a diverged turn.
nonisolated func makeKVCacheRewind(maxTokens: Int = kvCacheRewindReserveTokens)
    -> MLXLMCommon.KVCacheConfiguration.Rewind?
{
    guard maxTokens > 0 else { return nil }
    return try? MLXLMCommon.KVCacheConfiguration.Rewind(maxTokens: maxTokens)
}

/// A caller's requested KV capacity, resolved where the typed configuration is built.
///
/// It never travels as upstream's legacy `GenerateParameters.maxKVSize`: this file always
/// sets `kvCache`, and upstream's `resolvedKVCacheConfiguration` throws
/// `conflictingLegacyConfiguration` for the pair (read at pin `bf5a5d438`,
/// `KVCachePlan.swift`). `preservedPrefixTokens` mirrors that function's own legacy mapping,
/// so the field keeps the semantics it had before the typed path became unconditional.
nonisolated func makeKVCacheCapacity(maxTokens: Int?)
    -> MLXLMCommon.KVCacheConfiguration.Capacity?
{
    // Out of domain (`<= 0`) means no capacity: `SamplingDomain` refuses that on the wires that
    // carry the field, and `Capacity.init` would throw on it.
    guard let maxTokens, maxTokens > 0 else { return nil }
    return try? MLXLMCommon.KVCacheConfiguration.Capacity(
        maxTokens: maxTokens, preservedPrefixTokens: min(4, maxTokens - 1))
}

/// Convert legacy KV cache quantization parameters to the typed
/// ``KVCacheConfiguration`` API (mlx-swift-lm Evaluate.swift L74-79).
///
/// Strategy resolution:
/// - `kvScheme` starts with "turbo" → ``.turboQuant(...)`` (with K/V precision)
/// - `kvScheme` starts with "affine" → ``.affine(...)`` (with bit width)
/// - `kvScheme` is nil but `bits` is set → ``.affine`` (conservative default)
/// - Disabled or invalid → nil (full precision, no compression)
nonisolated func makeKVCacheConfiguration(
    kvCacheQuant: KVCacheQuantizationConfig?,
    fallbackBits: Int?,
    fallbackGroupSize: Int,
    fallbackQuantizedKVStart: Int,
    fallbackScheme: String?,
    capacityTokens: Int? = nil
) -> MLXLMCommon.KVCacheConfiguration? {
    let capacity = makeKVCacheCapacity(maxTokens: capacityTokens)
    // Every exit carries the reserve and the caller's capacity, so this is the only place
    // either can be forgotten. `KVCapacityDeliveryTests` pins the pair on every exit.
    func configured(_ strategy: MLXLMCommon.KVCacheConfiguration.Strategy)
        -> MLXLMCommon.KVCacheConfiguration
    {
        // A bounded cache turns every attention layer into a rotating one, and a rotating
        // cache satisfies no compression strategy (`KVCacheLeaf.supports`, read at the pin),
        // so with a capacity there is nothing left to compress. `.allowPartial` is what
        // upstream's own legacy route used for this pair; the strict policy stays for every
        // unbounded request, where "no layer can compress" is a real refusal.
        // The truth of what got applied is on `GET /v1/models/:model/kv-cache`.
        let compatibility: MLXLMCommon.KVCacheConfiguration.CompatibilityPolicy =
            capacity == nil ? .requireAtLeastOneLayer : .allowPartial
        return MLXLMCommon.KVCacheConfiguration(
            capacity: capacity, strategy: strategy,
            compatibility: compatibility, rewind: makeKVCacheRewind())
    }

    // Primary source: global kvCacheQuant config
    if let config = kvCacheQuant {
        guard config.enabled else {
            // Compression off, but a caller may still have asked for a KV capacity, and a
            // nil here would drop it without a word. Without one this exit is unchanged.
            return capacity == nil ? nil : configured(.fullPrecision)
        }
        let bits = config.bits ?? 4
        let groupSize = config.groupSize > 0 ? config.groupSize : 64
        let compressionStart = max(0, config.quantizedKVStart)
        let scheme = config.kvScheme

        let strategy: MLXLMCommon.KVCacheConfiguration.Strategy
        do {
            if let s = scheme, s.hasPrefix("turbo") {
                let kPrecision: TurboQuantKVCacheConfiguration.KeyPrecision
                let vPrecision: TurboQuantKVCacheConfiguration.ValuePrecision

                if s == "turbo4" {
                    kPrecision = .fourBit
                    vPrecision = .fourBit
                } else if let (kBits, vBits) = parseTurboScheme(s) {
                    kPrecision = kPrecisionFromBits(kBits)
                    vPrecision = vPrecisionFromBits(vBits)
                } else {
                    kPrecision = .fourBit
                    vPrecision = .fourBit
                }

                strategy = .turboQuant(
                    try TurboQuantKVCacheConfiguration(
                        keyPrecision: kPrecision,
                        valuePrecision: vPrecision,
                        compressionStart: compressionStart
                    ))
            } else if let s = scheme, s.hasPrefix("affine") {
                let affineBits = parseSchemeBits(s) ?? bits
                strategy = .affine(
                    try AffineKVCacheConfiguration(
                        bits: affineBits, groupSize: groupSize, compressionStart: compressionStart
                    ))
            } else {
                strategy = .affine(
                    try AffineKVCacheConfiguration(
                        bits: bits, groupSize: groupSize, compressionStart: compressionStart
                    ))
            }
        } catch {
            // Unusable compression config: no compression, but the caller's capacity and the
            // reserve still apply — dropping them here would be a second silent loss.
            return configured(.fullPrecision)
        }
        return configured(strategy)
    }

    // Fallback: sampling-level kvBits field
    if let bits = fallbackBits {
        let groupSize = fallbackGroupSize > 0 ? fallbackGroupSize : 64
        let compressionStart = max(0, fallbackQuantizedKVStart)

        let strategy: MLXLMCommon.KVCacheConfiguration.Strategy
        do {
            if let s = fallbackScheme, s.hasPrefix("turbo") {
                let kPrecision: TurboQuantKVCacheConfiguration.KeyPrecision
                let vPrecision: TurboQuantKVCacheConfiguration.ValuePrecision

                if let (kBits, vBits) = parseTurboScheme(s) {
                    kPrecision = kPrecisionFromBits(kBits)
                    vPrecision = vPrecisionFromBits(vBits)
                } else {
                    kPrecision = .fourBit
                    vPrecision = .fourBit
                }

                strategy = .turboQuant(
                    try TurboQuantKVCacheConfiguration(
                        keyPrecision: kPrecision,
                        valuePrecision: vPrecision,
                        compressionStart: compressionStart
                    ))
            } else {
                strategy = .affine(
                    try AffineKVCacheConfiguration(
                        bits: bits, groupSize: groupSize, compressionStart: compressionStart
                    ))
            }
        } catch {
            return configured(.fullPrecision)
        }
        return configured(strategy)
    }

    // No quantization was asked for, but the cache is still worth configuring: without a
    // rewind reserve every edited resend rebuilds from scratch (measured above), and
    // `.fullPrecision` says out loud what `nil` used to mean implicitly.
    return configured(.fullPrecision)
}

private func parseTurboScheme(_ scheme: String) -> (Int, Int)? {
    guard let vIdx = scheme.range(of: "v", options: .backwards)?.lowerBound else {
        let suffix = String(scheme.dropFirst(5))
        if let d = Int(suffix), d > 0 {
            return (d, d)
        }
        return nil
    }
    let kPart = String(scheme[..<vIdx].dropFirst(5))
    let vPart = String(scheme[vIdx...].dropFirst(1))
    guard let k = Int(kPart), k >= 0, let v = Int(vPart), v > 0 else { return nil }
    return (k, v)
}

private func kPrecisionFromBits(_ bits: Int) -> TurboQuantKVCacheConfiguration.KeyPrecision {
    switch bits {
    case 0: return .fp16
    case 2: return .twoBit
    case 3: return .threeBit
    case 4: return .fourBit
    case 8: return .affineEightBit
    default: return .fourBit
    }
}

private func vPrecisionFromBits(_ bits: Int) -> TurboQuantKVCacheConfiguration.ValuePrecision {
    switch bits {
    case 2: return .twoBit
    case 3: return .threeBit
    case 4: return .fourBit
    default: return .fourBit
    }
}

private func parseSchemeBits(_ scheme: String) -> Int? {
    let suffix = String(scheme.dropFirst(6))
    return Int(suffix)
}

/// One penalty knob as upstream expects it: keep the sign, and treat 0 as "not set".
///
/// The processor at the pin applies each penalty when it is merely non-zero
/// (mlx-swift-lm Libraries/MLXLMCommon/Evaluate.swift:345/:355/:365) and *subtracts* it
/// from the selected logits (Evaluate.swift:618), so a NEGATIVE presence/frequency penalty
/// means "encourage what is already there". A legal OpenAI value in [-2, 2] that some
/// clients (and one whole family of anti-repetition tuning guides) use on purpose.
///
/// Until 10-18 this file gated all three on `> 0`, which accepted those requests and
/// dropped them on the floor: the client asked for one behaviour, paid for a full
/// generation, and got a different one with no signal (AGENTS.md invariant 2). The
/// decision lives here rather than inline in three `if let`s so the sign cannot be dropped
/// again by editing one of them. Gate: `PenaltySignDeliveryTests` pins the mapping and the
/// context sizes upstream requires; probe 10 records what a ±2.0 penalty measurably did (or
/// did not) change on a real model, which is a fact, not proof. A uniform penalty on tokens
/// that all appear in the context leaves their relative order, and so greedy output, alone.
nonisolated func upstreamPenalty(_ value: Double?) -> Float? {
    guard let value, value != 0 else { return nil }
    return Float(value)
}

/// Convert ``SamplingConfiguration`` to mlx-swift-lm ``GenerateParameters``.
nonisolated func makeGenerateParameters(
    from sampling: SamplingConfiguration,
    maxTokens: Int?,
    kvCacheQuant: KVCacheQuantizationConfig? = nil,
    progressHandler: (@Sendable (Int, Int) -> Void)? = nil,
) -> MLXLMCommon.GenerateParameters {
    var params = MLXLMCommon.GenerateParameters()
    // Pass maxTokens through directly. Upstream default is nil (no limit).
    // Hard-coding 1024 truncated all requests without explicit maxTokens config.
    params.maxTokens = maxTokens
    // One typed KV cache configuration, and no legacy KV field anywhere below it: upstream
    // refuses the pair ("Set either GenerateParameters.kvCache or the legacy KV-cache fields,
    // not both", Evaluate.swift L74-79), so compression AND a requested capacity ride here.
    let kvCacheConfig = makeKVCacheConfiguration(
        kvCacheQuant: kvCacheQuant,
        fallbackBits: sampling.kvBits,
        fallbackGroupSize: sampling.kvGroupSize,
        fallbackQuantizedKVStart: sampling.quantizedKVStart,
        fallbackScheme: sampling.kvScheme,
        capacityTokens: sampling.maxKVSize
    )
    params.kvCache = kvCacheConfig
    #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
    let mlxMode: MLXSamplingMode?
    switch sampling.mode {
    case .none: mlxMode = nil
    case .some(.greedy): mlxMode = .greedy
    case .some(.nucleus(let p)): mlxMode = .nucleus(p)
    case .some(.topK(let k)): mlxMode = .topK(k)
    }
    let resolved = resolveSamplingParameters(
        mode: mlxMode,
        clampedTemperature: sampling.temperature.map(Float.init)
    )
    resolved.apply(to: &params)
    // minP. Upstream doesn't handle it, same explicit-zero-wins semantics.
    if params.temperature != 0, let minP = sampling.minP, minP > 0 {
        params.minP = Float(minP)
    }
    // Legacy per-field topP/topK restored when mode was nil.
    if mlxMode == nil, params.temperature != 0 {
        if let topP = sampling.topP, topP > 0 {
            params.topP = Float(topP)
        }
        if let topK = sampling.topK {
            params.topK = topK
        }
    }
    #else
    // trait disabled: inline resolveSamplingParameters
    // (same logic as upstream SamplingModeMapper, kept for when trait is off)
    var forcesGreedy = false
    if sampling.temperature == 0 {
        forcesGreedy = true
    } else {
        switch sampling.mode {
        case .greedy:
            forcesGreedy = true  // align with upstream explicit-zero-wins
        case .nucleus(let p) where p <= 0:
            forcesGreedy = true  // align with upstream — smallest pool ≈ deterministic
        case .nucleus(let p):
            params.topP = Float(p)
        case .topK(let k) where k >= 1:
            params.topK = k
        case .topK(_):
            // k <= 0 → upstream: no filter (topK unset)
            ()
        case .none:
            if let topP = sampling.topP, topP > 0 {
                params.topP = Float(topP)
            }
            if let topK = sampling.topK, topK >= 1 {
                params.topK = topK
            }
        }
    }
    if forcesGreedy {
        params.temperature = 0
    }
    if params.temperature != 0, let minP = sampling.minP, minP > 0 {
        params.minP = Float(minP)
    }
    #endif
    // Sign-aware, one decision, three penalties. See ``upstreamPenalty`` for why the
    // test is `!= 0` and not `> 0`.
    params.repetitionPenalty = upstreamPenalty(sampling.repetitionPenalty)
    params.presencePenalty = upstreamPenalty(sampling.presencePenalty)
    params.frequencyPenalty = upstreamPenalty(sampling.frequencyPenalty)
    // Seed → reproducible sampling (upstream PR #377)
    if let s = sampling.seed {
        params.seed = UInt64(s)
    }
    // Prefill parameters. Structured PrefillConfig → upstream PrefillParameters
    // Upstream: GenerateParameters.prefill (Evaluate.swift L58, PrefillParameters.swift)
    // stepSize: ceiling per forward; chunking: division strategy
    params.prefill.progress = { processed, total in
        progressHandler?(processed, total)
    }
    if let stepSize = sampling.prefill.stepSize {
        params.prefill.stepSize = stepSize
    }
    // Map chunking strategy. String match with upstream Chunking enum (balanced/remainder/unchunked)
    switch sampling.prefill.chunking.rawValue {
    case "remainder": params.prefill.chunking = .remainder
    case "unchunked": params.prefill.chunking = .unchunked
    default: break  // .balanced is both our and upstream default
    }
    // Deliberately no `params.maxKVSize`: a requested capacity rides `params.kvCache` above.
    // The legacy field beside a typed configuration makes upstream throw
    // `conflictingLegacyConfiguration` before the first token, which is how every
    // `max_kv_size` request died until this line went (measured 11-28, probe 10 §5).
    // Context window sizes for repetition/presence/frequency penalties
    params.repetitionContextSize = sampling.repetitionContextSize
    params.presenceContextSize = sampling.presenceContextSize
    params.frequencyContextSize = sampling.frequencyContextSize
    return params
}

// MARK: - Errors

enum MLXLoadError: LocalizedError {
    case localLoadFailed(path: String, error: String)
    case hubDownloadFailed(repoId: String, error: String)
    case invalidHubId(String)

    var errorDescription: String? {
        switch self {
        case .localLoadFailed(let path, let err):
            "Local model load failed at \(path): \(err)"
        case .hubDownloadFailed(let repo, let err):
            "Hub download failed for '\(repo)': \(err)"
        case .invalidHubId(let id):
            "Invalid hub identifier: \(id)"
        }
    }
}

// MARK: - EmbeddingService (P0-2: MLXEmbedders real integration)

/// Lightweight bridge between MLXEmbedders and ocoreai's embedding pipeline.
///
/// - Loads `mlx-community/LFM2.5-Embedding-350M-4bit` (350M, 1024-dim, 4-bit quantized).
///   Falls back to bf16 if quantization fails.
/// - Produces dense [Float] vectors compatible with `MemoryConfig.vectorDim`.
/// - Thread-safe: shares one `EmbedderModelContainer` via `actor` isolation.
actor EmbeddingService {
    static let logger = Logger(label: "ocoreai.embedding")

    /// Lazy singleton. Loads model on first `embed(_:)` call.
    private var container: EmbedderModelContainer?

    /// Circuit breaker: first total-load failure time (all candidates failed).
    /// While `Date().timeIntervalSince(this) < reloadCooldown` the service
    /// refuses new load attempts. Without this, an HF outage makes EVERY
    /// chat message re-run the full multi-candidate download timeout on the
    /// message-embed path (observed live 10-06: warning storm every ~3s for
    /// hours while huggingface.co was unreachable, burning ~6s of network
    /// wait per message + unbounded log spam). "Natively local" means a
    /// transient network failure must degrade to fail-fast, never to retry
    /// storms. Cooldown auto-probes again after the window. Self-healing.
    private var loadFailedAt: Date?

    /// Retry window after a total load failure. 5 min: long enough to damp a
    /// multi-hour outage into ~1 probe per window, short enough that a
    /// restored network recovers without an app restart.
    static let reloadCooldown: TimeInterval = 300

    /// Pure cooldown predicate (unit-testable without network or clock drift).
    static func shouldThrottleLoad(
        lastFailure: Date?, now: Date, cooldown: TimeInterval
    ) -> Bool {
        guard let lastFailure else { return false }
        return now.timeIntervalSince(lastFailure) < cooldown
    }

    /// The instance face of `embeddingDimension` (its one consumer is the load-failure log below);
    /// the number itself has one home, because `/v1/embeddings` prices `dimensions` against it and
    /// the SQLite BLOB stores it.
    var embeddingDim: Int { Self.embeddingDimension }

    // MARK: - Public API

    /// Embed a single string → normalized dense vector as raw `Data`.
    /// Compatible with `SessionMessage.embedVector: Data?`.
    func embedText(_ text: String) async throws -> Data {
        try await embedTexts([text]).first ?? Data()
    }

    /// Batch-embed strings. Returns `[Data]` (one 1024-float32 vector per input).
    func embedTexts(_ texts: [String]) async throws -> [Data] {
        try await embedTextsDetailed(texts).vectors
    }

    /// Batch-embed with honest token accounting (for the OpenAI-compatible
    /// `/v1/embeddings` wire `usage` field. Real tokenizer counts from the
    /// embedding tokenizer, never a chat-model echo).
    func embedTextsDetailed(
        _ texts: [String]
    ) async throws -> (vectors: [Data], tokenCounts: [Int]) {
        guard !texts.isEmpty else { return ([], []) }

        let container = try await ensureContainer()

        // Perform embedding inside the container (non-isolated context)
        let (vectors, tokenCounts): ([[Float]], [Int]) = await container.perform { context in
            let tokenizer = context.tokenizer
            let model = context.model
            let pooling = context.pooling
            let eosId = tokenizer.eosTokenId ?? 0

            // Encode inputs
            let encoded = texts.map {
                tokenizer.encode(text: $0, addSpecialTokens: true)
            }

            // Pad to longest sequence
            let maxLength = encoded.reduce(into: 16) { acc, elem in
                acc = max(acc, elem.count)
            }

            let padded = stacked(
                encoded.map { elem in
                    MLXArray(
                        elem + Array(repeating: eosId, count: maxLength - elem.count)
                    )
                }
            )
            let mask = padded .!= eosId
            let tokenTypes = MLXArray.zeros(like: padded)

            // Run model + pool + normalize
            let modelOutput = model(
                padded, positionIds: nil, tokenTypeIds: tokenTypes, attentionMask: mask)
            let result = pooling(modelOutput, normalize: true, applyLayerNorm: true)
            result.eval()

            return (result.map { $0.asArray(Float.self) }, encoded.map { $0.count })
        }

        // Convert [Float] vectors to Data (float32 little-endian)
        let datas = vectors.map { Data(bytes: $0, count: $0.count * MemoryLayout<Float>.size) }
        return (datas, tokenCounts)
    }

    // Cosine similarity is deliberately NOT a member of this service. A `Data`-typed version here
    // walked the `Data` struct's own bytes instead of its elements (`withUnsafeBytes(of:)`, not
    // `a.withUnsafeBytes`), so an isolated repro scored identical and orthogonal vectors alike at
    // 4.000001 and returned NaN for a 1024-dim input. Kilobytes read past a 16-byte struct. No
    // caller existed in `Sources/` or `Tests/`; the ranking that ships has its home in `SemanticSearch`.

    // MARK: - Model loading

    private func ensureContainer() async throws -> EmbedderModelContainer {
        if let container { return container }

        // Circuit breaker: throttle load attempts after a total failure so an
        // HF outage degrades to one probe per cooldown window instead of a
        // per-message retry storm (see `loadFailedAt` doc).
        if Self.shouldThrottleLoad(
            lastFailure: loadFailedAt, now: Date(), cooldown: Self.reloadCooldown
        ) {
            throw EmbeddingError.loadingThrottled(
                remaining: Int(
                    (Self.reloadCooldown - Date().timeIntervalSince(loadFailedAt!)).rounded()))
        }

        // Try 4-bit quantized first (smaller, faster on Apple Silicon)
        let configs: [ModelConfiguration] = [
            EmbedderRegistry.lfm2_embedding_350m_4bit,  // 4-bit quantized
            EmbedderRegistry.lfm2_embedding_350m,  // bf16 fallback
        ]

        for config in configs {
            do {
                // Cache-first (natively local): fully-materialized snapshot
                // loads from disk with ZERO network; hub-id configs re-resolve
                // revisions over the wire and eat ~60s of timeouts on partial
                // outages even when every blob is cached (live-observed 10-06).
                let loadConfig: ModelConfiguration
                if let snapshot = Self.cachedSnapshotDir(for: config) {
                    loadConfig = ModelConfiguration(directory: snapshot)
                    Self.logger.info(
                        "Embedding config served from local cache (no network)",
                        metadata: [
                            "id": .string(config.name),
                            "snapshot": .string(snapshot.lastPathComponent),
                        ])
                } else {
                    loadConfig = config
                }
                let container = try await EmbedderModelFactory.shared.loadContainer(
                    from: #hubDownloader(),
                    using: #huggingFaceTokenizerLoader(),
                    configuration: loadConfig
                )
                Self.logger.info(
                    "Embedding model loaded: \(config.id)",
                    metadata: ["embeddingDim": .string(String(embeddingDim))]
                )
                self.container = container
                self.loadFailedAt = nil  // breaker closes on success
                return container
            } catch {
                Self.logger.warning(
                    "Failed to load \(config.id), trying next: \(error.localizedDescription)"
                )
            }
        }

        // All candidates failed. Open the breaker until the cooldown passes.
        loadFailedAt = Date()
        throw EmbeddingError.modelLoadFailed(
            "All embedding model candidates failed to load"
        )
    }

    // MARK: - Errors

    /// Canonical embedder identity reported on the wire (`/v1/embeddings`
    /// response.model). The FIRST candidate of `configs`, i.e. what
    /// actually runs when HF/cache is healthy.
    static let canonicalModelId = "mlx-community/LFM2.5-Embedding-350M-4bit"

    /// The canonical embedder's vector width. The one home for the number the
    /// SQLite `embed_vector` BLOB stores and the number `/v1/embeddings` prices a
    /// requested `dimensions` against (the embedder cannot truncate: the spec
    /// supports `dimensions` only on text-embedding-3+, and cutting the measured
    /// post-layer-norm vector would trade a real cosine for an unmeasured one).
    static let embeddingDimension = 1024

    /// All ids that resolve to embedding-only models (no generation head).
    /// The chat route rejects these with an actionable 400 instead of
    /// loading a non-generating container and hanging (live-observed 10-06).
    static let embedderModelIds: Set<String> = [
        "mlx-community/LFM2.5-Embedding-350M-4bit",
        "mlx-community/LFM2.5-Embedding-350M",
    ]

    /// The refusal one home. Every generation-bearing face (`/v1/chat/completions`,
    /// `/v1/messages`, `/v1/completions`) reaches the same non-generating container with the
    /// same id, so each asks this function at its pre-scheduler seat and only the caller's
    /// own endpoint name differs in the answer.
    nonisolated static func generationRefusal(modelId: String, usedEndpoint: String) -> AppError? {
        guard embedderModelIds.contains(modelId) else { return nil }
        return .invalidRequest(
            "'\(modelId)' is an embedding model — it has no generation head. "
                + "Call POST /v1/embeddings with {\"input\": \"...\"} instead of \(usedEndpoint)."
        )
    }

    /// The misrouting refusal for the other direction, asked at the `/v1/embeddings` seat.
    /// A request that NAMES a model this server does not serve as an embedder used to be
    /// answered 200 with the canonical embedder's vectors. Embedding-space coordinates for a
    /// request naming a different model, with only the response's `model` field as the
    /// evidence, and any caller that persists vectors by request-name would mix two spaces
    /// blind. An absent `model` means no preference (the canonical run); a named one is
    /// answered with what actually serves or a refusal that names it.
    nonisolated static func embedRefusal(modelId: String, usedEndpoint: String) -> AppError? {
        guard !modelId.isEmpty, !embedderModelIds.contains(modelId) else { return nil }
        return .invalidRequest(
            "'\(modelId)' is not an embedder this server runs. "
                + "\(usedEndpoint) serves '\(canonicalModelId)' — name it, or omit `model` "
                + "to accept what serves. A chat checkpoint has no embedding head."
        )
    }

    /// Root of the HF hub cache for `name` ("org/model"), or nil when the
    /// platform has no hub cache at all. `homeDirectoryForCurrentUser` is
    /// macOS-only (iOS compile error at CI run 37444773107); on iOS the
    /// shared ~/.cache/huggingface layout doesn't exist inside the app
    /// sandbox anyway, so the honest answer is nil → `download_required`
    /// state and the hub-download path stays the default there.
    private static func hubRepoDir(for name: String) -> URL? {
        let parts = name.split(separator: "/")
        guard parts.count == 2 else { return nil }
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".cache/huggingface/hub/models--\(parts[0])--\(parts[1])")
        #else
        return nil
        #endif
    }

    /// Cache-first load path (natively local): a hub-id config re-resolves
    /// the revision over the network even when every blob is on disk
    /// (live-observed: ~60s of HF timeouts before serving from cache on a
    /// GFW-pattern partial outage). Rewriting the id to `.directory()`
    /// skips the resolution round-trip entirely. The snapshot dir IS the
    /// content (content-addressed by revision sha).
    static func cachedSnapshotDir(for config: ModelConfiguration) -> URL? {
        guard let repoDir = hubRepoDir(for: config.name) else { return nil }
        let fm = FileManager.default
        guard
            let revision = try? String(
                contentsOf: repoDir.appending(path: "refs/main"), encoding: .utf8
            ).trimmingCharacters(in: .whitespacesAndNewlines), !revision.isEmpty
        else {
            return nil
        }
        let snapshot = repoDir.appending(path: "snapshots/\(revision)")
        // A fully-materialized snapshot resolves config.json to a real blob;
        // partial downloads leave dangling links or no refs at all.
        let configFile = snapshot.appending(path: "config.json")
        if let dest = try? fm.destinationOfSymbolicLink(atPath: configFile.path) {
            return fm.fileExists(
                atPath: snapshot.appending(path: dest).path
            ) ? snapshot : nil
        }
        return fm.fileExists(atPath: configFile.path) ? snapshot : nil
    }

    /// Canonical embedder's fully-materialized local snapshot dir, or nil
    /// when nothing complete is cached. Single source for `isLocallyCached`
    /// and the exposed `contextLength`. Both read the SAME config blob, so
    /// "ready" and the reported capacity can never disagree (unknown ≠
    /// unreported when the file exists on disk).
    static var canonicalSnapshotDir: URL? {
        guard let repoDir = hubRepoDir(for: canonicalModelId) else { return nil }
        let fm = FileManager.default
        guard
            let revision = try? String(
                contentsOf: repoDir.appending(path: "refs/main"), encoding: .utf8
            ).trimmingCharacters(in: .whitespacesAndNewlines), !revision.isEmpty
        else {
            return nil
        }
        let snapshot = repoDir.appending(path: "snapshots/\(revision)")
        return fm.fileExists(atPath: snapshot.appending(path: "config.json").path)
            ? snapshot : nil
    }

    /// Served context window of the canonical embedder, parsed from the same
    /// snapshot config that gates `isLocallyCached` (LFM2.5: 128000). nil
    /// only when no complete snapshot exists. Never a fabricated default.
    static var canonicalContextLength: Int? {
        guard let dir = canonicalSnapshotDir else { return nil }
        return ModelStore.contextLength(weightsDir: dir)
    }

    /// True when the canonical embedder is resolvable from the local hub
    /// cache WITHOUT any network. The honest `state` source for its
    /// `/v1/models` entry ("ready" vs "download_required"). Symlink
    /// resolution = blob actually downloaded (incomplete files never
    /// produce a resolved pointer).
    static var isLocallyCached: Bool {
        guard let repoDir = hubRepoDir(for: canonicalModelId) else { return false }
        let fm = FileManager.default
        guard
            let revision = try? String(
                contentsOf: repoDir.appending(path: "refs/main"), encoding: .utf8
            ).trimmingCharacters(in: .whitespacesAndNewlines), !revision.isEmpty
        else {
            return false
        }
        let config = repoDir.appending(path: "snapshots/\(revision)/config.json")
        // HF snapshot pointers are symlinks RELATIVE to the snapshot dir
        // (e.g. `../../blobs/<sha>`). Resolve against the symlink's parent;
        // a dangling link (blob deleted/incomplete) resolves to nothing.
        if (try? fm.destinationOfSymbolicLink(atPath: config.path)) != nil {
            let resolved = config.deletingLastPathComponent()
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: config.path) else {
                return false
            }
            return fm.fileExists(atPath: resolved.appending(path: dest).path)
        }
        // Flat-layout cache (no symlinks): plain existence check
        return fm.fileExists(atPath: config.path)
    }

    enum EmbeddingError: Error, LocalizedError {
        case modelLoadFailed(String)
        case loadingThrottled(remaining: Int)

        var errorDescription: String? {
            switch self {
            case .modelLoadFailed(let msg): "Embedding unavailable: \(msg)"
            case .loadingThrottled(let remaining):
                "Embedding unavailable: load attempts throttled, retry in \(remaining)s"
            }
        }
    }
}
