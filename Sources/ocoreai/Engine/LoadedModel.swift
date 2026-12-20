// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// LoadedModel.swift. Per-model lifecycle (warmup, CAS lock, session count)
///
/// Extracted from EngineManager.swift. Owns the atomic state for a single
/// loaded model: prewarm guard, inference contention, and session tracking.

import Atomics
import Foundation
import Logging
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon

#if canImport(CoreAI)
import CoreAI
#endif

#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import MLXFoundationModels
import FoundationModels
#endif

// MARK: - LoadedModel

/// Per-model engine state. Immutable metadata with atomic counters.
///
/// Manages warmup lifecycle (CAS-guarded), inference contention (CAS lock),
/// and session counting (atomic). Marked `@unchecked Sendable` because mutable
/// atomics carry cross-execution-context state that the compiler cannot verify.
final class LoadedModel: @unchecked Sendable {
    // MARK: - Metadata

    /// Raw model config binary data
    let configData: Data

    /// Resolved filesystem path to model weights
    let modelURL: URL

    /// Parsed model configuration (context length, vocab, tokenizer)
    let modelConfig: ModelConfig

    #if canImport(CoreAI)
    /// v15: Specialized Core AI model. Compiled once at load time, reused across requests.
    /// Stored as Any? to break @available(27.0) transitive leakage into LoadedModel.
    var _preparedModel: Any?
    #endif

    /// True when this model holds a specialized CoreAI asset AND has no MLX handle.
    /// Used by dispatch to force `.ane` channel. Such models can only run the ANE lane.
    /// (Dual-lane models with both preparedModel AND mlxModelHandle are NOT CoreAI-only.)
    /// Declared OUTSIDE the framework gate: `EnginePool.loadedBackendKind()` answers this on every
    /// route, and the delivery SDK cannot import CoreAI. A gated declaration deletes the delivery
    /// build at its use site (measured: the DMG/appStore route failed an SDK-26 compile here). With
    /// no framework there is no CoreAI asset, so `false` is the measured answer, not a stub standing
    /// in for a component this route cannot have.
    var isCoreAIAsset: Bool {
        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *) {
            if let m = _preparedModel as? CoreAIPreparedModel {
                return m.isSpecialized && mlxModelHandle == nil
            }
        }
        #endif
        return false
    }

    #if canImport(CoreAI)
    /// Cached inference engine. Created once per LoadedModel, reused across requests.
    /// CoreAI 34f0db3: engine preserves KV cache across turns; no per-turn reset needed.
    /// Stored as `Any?` to break the `@available(macOS 27.0)` transitive leakage into
    /// `LoadedModel` (same pattern as `_preparedModel` above; `InferenceEngine` is 27-gated).
    private var cachedEngine: Any?
    #endif

    /// Engine options (KV cache strategy, etc.)
    let engineOptions: EngineOptions

    /// MLXLLM model handle. Loaded once at load time, reused across inference
    var mlxModelHandle: (any MLXModelHandle)?

    // MARK: - MLX FoundationModels integration (macOS 27+)

    /// MLXLanguageModel instance that routes through ModelCache (concurrency-safe,
    /// download-tracked, error-recorded). Held so capabilities, configurationResolver,
    /// and Executor.Configuration survive loadContainer().
    #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
    // Opaque bridge for MLXLanguageModel. The type is @available(macOS 27.0, iOS 27.0, *)
    // so we cannot declare it as a stored property directly in this class.
    // Cast to Any? here, cast back via loadMLXLanguageModel() at call time.
    var _mlxLanguageModelRef: Any?

    @available(macOS 27.0, iOS 27.0, *)
    var mlxLanguageModel: MLXLanguageModel? {
        _mlxLanguageModelRef as? MLXLanguageModel
    }
    #endif

    /// Whether this model is a VLM (multi-modal: vision + language)
    /// Set during loadModel() via MLXModelLoader.isVLMModel detection.
    var isVlm: Bool = false
    var kvCacheQuantization: KVCacheQuantizationConfig = .default
    /// Speculative decoding config from backend settings. Set via setSpecDecodingConfig.
    var specDecodingConfig: SpecDecodingConfig = .default
    /// Draft model for speculative decoding. Loaded by EnginePool, reused across sessions.
    private var draftModelHandle: (any MLXModelHandle)?
    /// The MTP drafter built from THIS model's own checkpoint, set once by EnginePool at
    /// load. `private(set)` is the point: the routing gate reads it off the model it is
    /// serving, so another model's drafter is unreachable, and `cleanup()` releases it
    /// together with the weights it was drafted from.
    private(set) var mtpDrafterContainer: MLXLMCommon.MTPDrafterContainer?

    /// MTP KV cache keyed by conversation. Each conversation gets its own cache
    /// so switching dialogs does not leak stale GPU activations.
    private var _mtpKVCacheMap: [String: [MLXLMCommon.KVCache]] = [:]
    /// Last-access timestamp per conversation (seconds since process boot via uptime).
    private var _mtpKVCacheLastAccess: [String: TimeInterval] = [:]
    private static let mtpKVCacheTTLSeconds: TimeInterval = 600
    /// Hard limit on simultaneous conversation cache entries to prevent GPU OOM.
    /// 20 sessions × ~1–4 GB each ≈ 80 GB ceiling on 128 GB unified. Still safe.
    /// On 16/24 GB machines, per-model cache pressure is lower due to fewer layers cached.
    private static let mtpKVCacheMaxEntries = 20

    /// Logger for observability
    let logger: Logger

    // MARK: - Guided Generation Cache

    /// Cached tokenizer biases for guided generation. Mirrors upstream
    /// ModelCache.tokenizerBiases. These are pure tokenizer functions:
    /// ClosingTokenBias (~1ms to compute) and WhitespaceTokenBias.
    /// Cached once per model, reused across guided gen requests.
    private var _cachedTokenBias: TokenBiasCache?

    /// Cached GrammarTokenizer for guided generation. Built once per model, reused
    /// across inference requests. Mirrors upstream MLXLanguageModel.swift L163-180
    /// ModelCache.xgTokenizers caching pattern.
    private var _cachedGrammarTokenizer: GrammarTokenizer?

    /// Constraint template cache. Mirrors upstream ModelCache.constraintTemplates.
    /// Grammar compilation is expensive (~5-20ms); caching + cloning (~0.1ms) lets
    /// Cached compiled constraint templates, keyed "json:"/"tag:" + source
    /// (`GrammarSchemaSource` — the two kinds must never alias).
    /// Internal (not private) so the cache property itself is assertable.
    var _constraintTemplates: [String: GrammarConstraint] = [:]

    /// Get a matcher for the schema over the cached compiled template.
    ///
    /// Mirrors upstream `ModelCache.makeConstraint` in shape, with one deliberate
    /// difference: upstream clones the template on hit, and `clone()` needs
    /// `GrammarMatcher::Fork()`, which lm's vendored xgrammar v0.1.30 lacks (Fork
    /// landed in v0.1.33. The note #732 corrected). A clone here throws on
    /// every call, so the template was never stored and every request recompiled
    /// the grammar. `freshMatcher()` (upstream #732) builds a new matcher over the
    /// already-compiled grammar, no Fork, initial state, no inherited state.
    func getOrCreateConstraint(
        grammarTokenizer: GrammarTokenizer,
        hostTokenizer: any MLXLMCommon.Tokenizer,
        constraintJSON: String,
        fastForward: Bool
    ) throws -> GrammarConstraint {
        let source = GrammarSchemaSource(serialized: constraintJSON)
        let cacheKey: String
        let template: GrammarConstraint
        switch source {
        case .json(let schema):
            cacheKey = "json:\(schema)"
            template = try GrammarConstraint(
                tokenizer: grammarTokenizer,
                jsonSchema: schema,
                fastForward: fastForward,
                hostTokenizer: hostTokenizer
            )
        case .structuralTag(let tag):
            cacheKey = "tag:\(tag)"
            template = try GrammarConstraint(
                tokenizer: grammarTokenizer,
                structuralTag: tag,
                fastForward: fastForward,
                hostTokenizer: hostTokenizer
            )
        }
        if let cached = _constraintTemplates[cacheKey] {
            return try cached.freshMatcher()
        }
        _constraintTemplates[cacheKey] = template
        return try template.freshMatcher()
    }

    /// Get or build the cached GrammarTokenizer for guided generation.
    /// First call extracts vocab from the model's tokenizer and caches;
    /// subsequent calls return the cached instance. Mirrors upstream
    /// MLXLanguageModel.swift L163 `ModelCache.makeXGTokenizer`.
    func getOrCreateGrammarTokenizer(from tokenizer: any MLXLMCommon.Tokenizer) throws
        -> GrammarTokenizer
    {
        if let cached = _cachedGrammarTokenizer {
            return cached
        }
        let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
        let xgTok = try GrammarTokenizer(
            vocab: vocab.vocab,
            vocabType: vocab.vocabType,
            eosTokenId: Int32(tokenizer.eosTokenId ?? 0)
        )
        _cachedGrammarTokenizer = xgTok
        self.logger.info(
            "GrammarTokenizer cached for model: \(modelConfig.name ?? "\(modelURL.lastPathComponent)")"
        )
        return xgTok
    }

    /// Get or build the cached tokenizer biases for guided generation.
    /// Mirrors upstream ModelCache.makeTokenizerBias.
    func getOrCreateTokenBias(tokenizer: any MLXLMCommon.Tokenizer) -> TokenBiasCache {
        if let cached = _cachedTokenBias {
            return cached
        }
        let closing = ClosingTokenBias.compute(
            tokenizer: tokenizer,
            eosTokenId: tokenizer.eosTokenId
        )
        let (whitespace, whitespaceTokenIDs) = WhitespaceTokenBias.compute(
            tokenizer: tokenizer
        )
        let bias = TokenBiasCache(
            closing: closing,
            whitespace: whitespace,
            whitespaceTokenIDs: whitespaceTokenIDs
        )
        _cachedTokenBias = bias
        self.logger.info(
            "Tokenizer biases cached for model: \(modelConfig.name ?? modelURL.lastPathComponent)")
        return bias
    }

    // MARK: - Speculative Decoding (MLX only)

    /// Configure speculative decoding for this loaded model.
    /// Called once after model loading, before any inference session is created.
    func setSpecDecodingConfig(_ config: SpecDecodingConfig) {
        specDecodingConfig = config
    }

    /// Set the loaded draft model for speculative decoding.
    /// EnginePool loads the draft model via MLXModelLoader and stores it here.
    func setDraftModel(_ handle: any MLXModelHandle) {
        draftModelHandle = handle
        logger.info("Speculative decoding enabled — draft model loaded")
    }

    /// Store the drafter loaded from this model's checkpoint. See `mtpDrafterContainer`.
    func setMTPDrafter(_ container: MLXLMCommon.MTPDrafterContainer) {
        mtpDrafterContainer = container
    }

    // MARK: - MTP KV Cache Management

    /// Return the MTP KV cache array if within TTL; expire and clear otherwise.
    /// Mirrors SessionPool TTL eviction: cache is invalidated after
    /// ``mtpKVCacheTTLSeconds`` of idle time to prevent unbounded GPU memory growth.
    /// KVCache objects are reference types. The returned array shares GPU memory
    /// with the stored instances, so no deep copy is made.
    /// Monotonic clock helper. Uses ProcessInfo systemUptime which is always available.
    fileprivate static func mtpKVCacheNow() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    func mtpKVCache(conversationId: String) -> [MLXLMCommon.KVCache]? {
        guard let cache = _mtpKVCacheMap[conversationId] else { return nil }
        guard let lastAccess = _mtpKVCacheLastAccess[conversationId] else { return nil }
        guard (Self.mtpKVCacheNow() - lastAccess) < Self.mtpKVCacheTTLSeconds
        else {
            logger.info("MTP KV cache expired after \(Self.mtpKVCacheTTLSeconds)s idle — clearing")
            _mtpKVCacheMap.removeValue(forKey: conversationId)
            _mtpKVCacheLastAccess.removeValue(forKey: conversationId)
            return nil
        }
        _mtpKVCacheLastAccess[conversationId] = Self.mtpKVCacheNow()
        return cache
    }

    func clearMTPKVCache() {
        _mtpKVCacheMap.removeAll()
        _mtpKVCacheLastAccess.removeAll()
    }

    /// Lazy create an initial (empty) KV cache if none exists for this conversation.
    /// Must be called inside ``ModelContainer.perform`` closure so the model
    /// reference is available. Safe for `@unchecked Sendable` because the call
    /// site is serialized by ``ModelContainer``.
    /// Evicts stale + LRU entries when cache exceeds ``mtpKVCacheMaxEntries`` to
    /// prevent GPU OOM under bursty concurrent session load.
    func initializeMTPKVCacheIfNeeded(
        conversationId: String,
        model: any MLXLMCommon.LanguageModel,
        parameters: MLXLMCommon.GenerateParameters
    ) throws {
        if _mtpKVCacheMap[conversationId] == nil {
            // Evict if over capacity: first TTL-expired, then LRU tail
            if _mtpKVCacheMap.count >= Self.mtpKVCacheMaxEntries {
                evictEvictedMKPCache()
            }
        }
        if _mtpKVCacheMap[conversationId] == nil {
            _mtpKVCacheMap[conversationId] = try model.newCache(parameters: parameters)
            _mtpKVCacheLastAccess[conversationId] = Self.mtpKVCacheNow()
        }
    }

    /// Evict expired entries first, then LRU tail to stay under ``mtpKVCacheMaxEntries``.
    /// Called before inserting a new conversation cache slot.
    private func evictEvictedMKPCache() {
        let now = Self.mtpKVCacheNow()
        // Phase 1: remove TTL-expired entries
        var expired: [String] = []
        for (key, ts) in _mtpKVCacheLastAccess where (now - ts) >= Self.mtpKVCacheTTLSeconds {
            expired.append(key)
        }
        for key in expired {
            _mtpKVCacheMap.removeValue(forKey: key)
            _mtpKVCacheLastAccess.removeValue(forKey: key)
        }
        if _mtpKVCacheMap.count < Self.mtpKVCacheMaxEntries {
            return
        }
        // Phase 2: evict LRU tail (oldest access time)
        let sortedKeys = _mtpKVCacheLastAccess.sorted { $0.value < $1.value }.map(\.key)
        let excess = _mtpKVCacheMap.count - Self.mtpKVCacheMaxEntries + 1
        let dropCount = min(excess, sortedKeys.count)
        for key in sortedKeys.prefix(dropCount) {
            _mtpKVCacheMap.removeValue(forKey: key)
            _mtpKVCacheLastAccess.removeValue(forKey: key)
        }
    }

    /// Build ``SpeculativeDecodingConfig`` for ChatSession initialization.
    ///
    /// Returns `nil` when:
    /// - Speculative decoding is disabled in config (`enabled: false`)
    /// - Mode is "mtp". MTP uses its own inference path via `generate(...,
    ///   mtpDrafer:, blockSize:)`, not ChatSession-based speculative decoding.
    /// - No draft model has been loaded for "traditional" mode
    func createSpeculativeConfig() -> MLXLMCommon.SpeculativeDecodingConfig? {
        guard specDecodingConfig.enabled else { return nil }

        // MTP mode does NOT use ChatSession's speculativeDecoding parameter,
        // it has its own inference path via MLXLMCommon.generate(mtpDrafter:,blockSize:)
        // wired in EnginePool._runInferenceWithMessages. Returning nil here
        // is correct: MTP does not go through ChatSession's SDC.
        if specDecodingConfig.mode == "mtp" {
            return nil
        }

        // Traditional mode: draft model proposes tokens, main model verifies
        guard let handle = mlxModelHandle else { return nil }

        // The actual draft model that proposes tokens
        let draftHandle = draftModelHandle ?? handle
        if draftModelHandle == nil {
            logger.warning(
                "Speculative decoding enabled but no draft model — may cause issues if main model is used"
            )
        }

        let memPolicy: MLXLMCommon.SpeculativeDecodingMemoryPolicy? =
            specDecodingConfig.memoryPolicy == "recommendedWorkingSet"
            ? .recommendedWorkingSet
            : nil

        return MLXLMCommon.SpeculativeDecodingConfig(
            draftModel: draftHandle.modelContainer,
            numDraftTokens: specDecodingConfig.numDraftTokens,
            memoryPolicy: memPolicy
        )
    }

    // MARK: - Warmup (CAS-guarded, runs once)

    /// Atomic flag, `true` after prewarm completes
    private let wasPrewarmed = ManagedAtomic<Bool>(false)

    /// Non-fatal warmup failure observed during prewarm. When `true`, the
    /// "first request will be fast" claim in ``EnginePool.prewarmDefaultModel``
    /// is NOT allowed. The model is still usable cold, but the prewarm trip did
    /// not complete (e.g. CoreAI specialization skipped due to malformed asset
    /// such as "missing hash file"). Callers should log an honest state and
    /// avoid promising the user a fast first request.
    ///
    /// Why a plain `var` rather than `ManagedAtomic<Bool>`: only the prewarm
    /// closure (single CAS-guarded entry) writes this; all other callers
    /// (``EnginePool``) read from the actor mailbox, so there is no
    /// user-visible cross-actor race. The CAS entry above is the serialization
    /// point that makes this safe (see L350 "CAS-guarded, runs once").
    private var wasPrewarmDegraded = false

    /// Whether the last prewarm trip fully succeeded.
    ///
    /// - Returns: `false` if any non-fatal warmup error was observed in the
    ///   last (or current) prewarm pass for this model instance.
    nonisolated var prewarmFullySucceeded: Bool { !wasPrewarmDegraded }

    /// Run the warmup (preflight) inference once, guarded by CAS.
    ///
    /// - Parameter warmupTokens: Number of tokens to generate during warmup
    func prewarmIfNeeded(_ warmupTokens: Int) async throws {
        // CAS exchange: only the first caller enters; others return immediately
        guard
            wasPrewarmed.compareExchange(expected: false, desired: true, ordering: .relaxed)
                .exchanged
        else { return }

        logger.info("Prewarming \(modelConfig.name ?? "model")...")
        let startTime = ContinuousClock.now

        #if canImport(CoreAI)
        if #available(macOS 27.0, iOS 27.0, *) {
            do {
                // Track which warmup lane actually ran. A trip with no real
                // warm (stub env / no CoreAI asset) must stay honest:
                // ``prewarmFullySucceeded`` = false.
                var completedRealWarmup = false
                #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
                // Call upstream Executor.prewarm(model:transcript:). Compiles Metal
                // shaders + pre-builds GrammarTokenizer.
                // upstream: MLXLanguageModel.swift L920: Executor.prewarm(model:transcript:)
                //         → model.warmUp() L610 (internal, fire-and-forget via detached Task)
                if let lm = mlxLanguageModel {
                    let executor = try MLXLanguageModel.Executor(
                        configuration: lm.executorConfiguration
                    )
                    // Build a minimal warmup transcript via the same pattern as FMToolBridge
                    let entries: [FoundationModels.Transcript.Entry] = [
                        .prompt(
                            FoundationModels.Transcript.Prompt(segments: [
                                .text(FoundationModels.Transcript.TextSegment(content: "warmup"))
                            ])
                        )
                    ]
                    let transcript = FoundationModels.Transcript(entries: entries)
                    executor.prewarm(model: lm, transcript: transcript)
                    completedRealWarmup = true
                }
                #endif
                // Also warm CoreAI engine. Single engine per model preserves KV cache.
                // Gate on CoreAI asset presence: a Hub/MLX model (HF safetensors, no
                // `.aimodel`/`.aimodelc`) has nothing to specialize, and calling
                // AIModel(contentsOf:) on its dir fails "Missing hash file" (09-15
                // live log ×3). The MLX prewarm above (L395) is the real warm for
                // those models and is untouched. Mirrors upstream coreai-models
                // ModelStructure.assetExtensions.
                if PreparedModel.hasCoreAIAsset(at: modelURL) {
                    let engine = try await getCachedEngine()
                    let seq = try await engine.generate(
                        with: Array(repeating: 0, count: 8),
                        samplingConfiguration: SamplingConfiguration(),
                        inferenceOptions: InferenceOptions(maxTokens: warmupTokens),
                    )
                    // Drain stream to complete warmup
                    for try await _ in seq {}
                    completedRealWarmup = true
                }
                if !completedRealWarmup {
                    // No warmup lane available for this model in this environment.
                    // Mark degraded so callers cannot claim "first request fast"
                    // (same honesty contract as the `#else` no-handle branch).
                    if !wasPrewarmDegraded {
                        wasPrewarmDegraded = true
                        logger.warning("Warmup skipped: no MLX handle and no CoreAI asset")
                    }
                }
            } catch {
                if !wasPrewarmDegraded {
                    wasPrewarmDegraded = true
                    logger.warning("Warmup skipped (non-fatal): \(error)")
                }
            }
        } else {
            // SDK-27 编译 + OS-26 运行(shipped DMG on macOS 26, CI macos-26
            // runner, 本机): 整条 CoreAI 热车道存在但不可达, 且 MLX 热车道
            // 在 #else 分支里根本没被编译。没有任何 warm 真跑过。诚实标志
            // 必须落 false, 否则 "first request fast" 是谎(2165-run 实锤)。
            if !wasPrewarmDegraded {
                wasPrewarmDegraded = true
                logger.warning("Warmup skipped: CoreAI runtime requires macOS 27")
            }
        }
        #else
        do {
            guard let handle = mlxModelHandle else {
                if !wasPrewarmDegraded { wasPrewarmDegraded = true }
                logger.warning("MLX warmup skipped: no model handle")
                return
            }
            // Pre-create GrammarTokenizer so first guided request skips
            // the expensive vocab-extraction step. Mirrors upstream
            // MLXLanguageModel.swift L638-640 warmUp() behavior.
            let tokenizer = await handle.modelContainer.tokenizer
            _ = try self.getOrCreateGrammarTokenizer(from: tokenizer)

            let mlxMessages: [Chat.Message] = [.init(role: .user, content: "warmup")]
            let mlxParams = makeGenerateParameters(
                from: SamplingConfiguration(),
                maxTokens: warmupTokens,
                kvCacheQuant: kvCacheQuantization,
            )
            let session = ChatSession(
                handle.modelContainer,
                speculativeDecoding: createSpeculativeConfig(),
                generateParameters: mlxParams,
            )
            let genStream: AsyncThrowingStream<MLXLMCommon.Generation, Error> =
                session.streamDetails(to: mlxMessages)
            // Drain the full warmup stream. Ensures Metal kernels are compiled
            // and the pipeline is fully warm before the first real inference.
            // The warmupTokens config limits how many tokens are generated.
            for try await _ in genStream {}
        } catch {
            if !wasPrewarmDegraded {
                wasPrewarmDegraded = true
            }
            logger.warning("MLX warmup skipped (non-fatal): \(error)")
        }
        #endif

        let dur = startTime.duration(to: ContinuousClock.now)
        let elapsed =
            Double(dur.components.seconds) * 1000 + Double(dur.components.attoseconds) / 1e15
        logger.info("Prewarmed in \(String(format: "%.1f", elapsed))ms")
    }

    // MARK: - Inference Contention Guard (CAS lock)

    /// Atomic lock, `true` while inference is running on this model
    private let inferenceGuard = ManagedAtomic<Bool>(false)

    /// Dedicated CAS for engine-cache initialization. Decoupled from ``inferenceGuard``
    /// so that concurrent inference requests are NOT blocked/rejected while the
    /// engine is still being created.
    private let engineCacheGuard = ManagedAtomic<Bool>(false)

    /// Attempt to acquire the inference lock (non-blocking CAS).
    ///
    /// - Returns: `true` if lock acquired, `false` if another inference is active
    func tryAcquireInference() -> Bool {
        inferenceGuard.compareExchange(expected: false, desired: true, ordering: .acquiring)
            .exchanged
    }

    /// Bounded wait for the inference lock.
    ///
    /// Polls one interval, never the deadline (AGENTS.md: sleeping to the deadline inside a
    /// `while <pending>` parks the waiter for the whole window regardless of when the lock
    /// frees. The same bug `EnginePool.waitForLoading` carried, where the first chat request
    /// cost 120 s for a model ready in 8 s). Returns as soon as the lock is free.
    ///
    /// - Returns: `true` when the caller now holds the lock; `false` on timeout or cancel.
    func acquireInference(waiting maxWait: Duration) async -> Bool {
        if tryAcquireInference() { return true }
        if maxWait == .zero { return false }
        let deadline = ContinuousClock.now + maxWait
        while ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false  // cancelled while queued
            }
            if Task.isCancelled { return false }
            if tryAcquireInference() { return true }
        }
        return false
    }

    /// Release the inference lock (called via ``defer``)
    func releaseInference() {
        inferenceGuard.store(false, ordering: .releasing)
    }

    // MARK: - Session Counting (atomic)

    /// Session counter. ManagedAtomic for cross-concurrency safety.
    private let sessionCount = ManagedAtomic<Int>(0)

    /// Current active session count
    var activeSessions: Int {
        sessionCount.load(ordering: .relaxed)
    }

    /// Increment session counter
    func acquireSession() {
        sessionCount.wrappingIncrement(ordering: .relaxed)
    }

    /// Decrement session counter. Clamped at zero to prevent wrap-around
    /// when release is called more than acquire (early exit, error paths, etc.).
    /// wrappingDecrement could wrap to Int.max on underflow, causing
    /// LRU eviction to see "always active" and never evict.
    func releaseSession() {
        // CAS loop: load → clamp → store atomically without wrapping
        repeat {
            let current = sessionCount.load(ordering: .relaxed)
            guard current > 0 else { break }
            if sessionCount.compareExchange(
                expected: current,
                desired: current - 1,
                ordering: .relaxed
            ).exchanged {
                break
            }
        } while true
    }

    // MARK: - Engine Resolution (CoreAI)

    /// Model availability status. Mirrors upstream MLXLanguageModel.availability.
    /// On macOS 27+ with FoundationModels, queries MLXLanguageModel.availability
    /// directly. On older SDKs, `mlxLanguageModel` is nil and callers should
    /// fall back to disk checks (e.g. modelExistsOnDisk()).
    #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
    @available(macOS 27.0, iOS 27.0, *)
    var availability: MLXLanguageModel.Availability {
        get async {
            if let lm = mlxLanguageModel {
                return await lm.availability
            }
            // Fallback: check disk presence
            let configPath = modelURL.appendingPathComponent("config.json")
            if FileManager.default.fileExists(atPath: configPath.path) {
                return .available
            }
            return .unavailable(.modelNotDownloaded)
        }
    }
    #endif

    #if canImport(CoreAI)
    /// Get cached inference engine. Create on first call, reuse thereafter.
    /// CoreAI 34f0db3: engines should be singletons per LoadedModel to preserve KV cache.
    ///
    /// Uses dedicated ``engineCacheGuard`` CAS to protect cache initialization.
    /// Decoupled from ``inferenceGuard`` so that concurrent inference requests
    /// are NOT rejected while the engine is still being created.
    @available(macOS 27.0, iOS 27.0, *)
    func getCachedEngine() async throws -> any InferenceEngine {
        // Fast path: check cache without lock
        if let cached = cachedEngine as? any InferenceEngine {
            return cached
        }
        // Slow path: serialise creation via dedicated engine-cache CAS lock
        guard
            engineCacheGuard.compareExchange(expected: false, desired: true, ordering: .acquiring)
                .exchanged
        else {
            // Another caller is creating the engine. Wait briefly and retry
            try await Task.sleep(for: .milliseconds(10))
            return try await getCachedEngine()
        }
        defer { engineCacheGuard.store(false, ordering: .releasing) }
        // Double-check after acquiring lock
        if let cached = cachedEngine as? any InferenceEngine {
            return cached
        }
        let engine: any InferenceEngine = try await EngineFactory.createEngine(
            config: configData,
            modelURL: modelURL,
            options: engineOptions,
        )
        cachedEngine = engine
        return engine
    }

    #endif

    // MARK: - Cleanup

    /// Release all session state on shutdown.
    /// clear CoreAI cached artifacts and MLX model handles to free
    /// Unified Memory held by compiled models, KV cache, and GPU weights.
    func cleanup() {
        sessionCount.store(0, ordering: .relaxed)

        #if canImport(CoreAI)
        // Clear CoreAI engine cache + prepared model to release GPU memory.
        // Without this, the cached InferenceFunction + NDArrays + AIModel asset
        // stay resident even after unloadModel() completes, causing Unified Memory
        // accumulation under model-switch workloads.
        // Only log when CoreAI runtime was actually active. On macOS/iOS < 27
        // with canImport(CoreAI) compiled, this block still enters but cachedEngine
        // is always nil, so logging would be misleading.
        let wasActive = cachedEngine != nil || _preparedModel != nil
        cachedEngine = nil
        _preparedModel = nil
        if wasActive {
            logger.info("CoreAI engine + prepared model released")
        }
        #endif

        // Clear MLX model handles + drafter to release GPU weights
        mlxModelHandle = nil
        draftModelHandle = nil
        mtpDrafterContainer = nil
        // Clear MTP KV cache to release cached GPU tensors
        clearMTPKVCache()
        #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
        // upstream: MLXLanguageModel.evict() L509. Remove from shared ModelCache
        // evict() is async. Fire-and-forget in cleanup (same as warmUp via prewarm)
        if #available(macOS 27.0, iOS 27.0, *) {
            if let lm = _mlxLanguageModelRef as? MLXLanguageModel {
                // Detach evict to background. ModelCache removes weights, then
                // the strong reference drops. Best-effort, non-blocking.
                Task.detached {
                    await lm.evict()
                }
            }
            _mlxLanguageModelRef = nil
        }
        #endif
    }

    // MARK: - Initialization

    /// Set MLX model handle after model loading completes.
    /// Defined at class level, `mlxModelHandle` is always available regardless of #if config.
    func setMLXHandle(_ handle: any MLXModelHandle) {
        mlxModelHandle = handle
    }

    #if canImport(CoreAI)
    /// CoreAI-specific initializer.
    init(
        configData: Data, modelURL: URL, modelConfig: ModelConfig, preparedModel: Any? = nil,
        logger: Logger
    ) {
        self.configData = configData
        self.modelURL = modelURL
        self.modelConfig = modelConfig
        self._preparedModel = preparedModel
        engineOptions = EngineOptions(kvCacheStrategy: .auto)
        mlxModelHandle = nil
        self.logger = logger
    }
    #else
    /// MLX/fallback initializer (CoreAI disabled or absent).
    init(configData: Data, modelURL: URL, modelConfig: ModelConfig, logger: Logger) {
        self.configData = configData
        self.modelURL = modelURL
        self.modelConfig = modelConfig
        engineOptions = EngineOptions(kvCacheStrategy: .auto)
        mlxModelHandle = nil
        self.logger = logger
    }
    #endif
}
