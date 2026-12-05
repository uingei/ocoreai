// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// EngineConfig.swift. EnginePool configuration

import CoreGraphics
import Foundation
import Logging

/// Engine pool configuration. Passed by value, immutable after initialization.
///
/// Controls concurrent session limits, queue depth, model paths, warmup behavior,
/// and optional KV cache management.
public struct EnginePoolConfig: Sendable {
    /// Maximum concurrent inference sessions before queueing
    public var maxConcurrentSessions: Int

    /// Maximum queued requests before rejection
    public var maxQueueSize: Int

    /// Base filesystem path to model configuration files
    public var modelConfigPath: String

    /// Base filesystem path to model weight directories
    public var modelDirectory: String

    /// Default model identifier (Hub id or local path)
    /// Format: "org/model" for hub, "/path/to/model" for local
    public var defaultModelId: String

    /// Number of tokens for the prewarm (warmup) inference run
    public var warmupTokens: Int

    /// Hard timeout for a single inference request (seconds).
    /// Prevents hung inference from permanently holding resources.
    var inferenceTimeoutSeconds: Int

    /// How long a request that arrived while ANOTHER request owns this model's load blocks
    /// before it is released with 503 `model_loading` and the measurement (``ModelLoadProgress``).
    ///
    /// A policy, not an engine constant: the shipping default checkpoint takes 794 s to fetch at
    /// hub speed (11-01(101)), so no value short enough to keep a harness responsive covers a
    /// cold first run, and the number that matters is what the refusal carries instead.
    /// Default 120 s. The value hard-coded here before it was a field, so adopting it changes
    /// no behaviour.
    var loadWaitSeconds: Int

    /// Optional session pool configuration (nil = pooling disabled).
    /// When enabled, ChatSession instances are pooled per-conversation for KV cache reuse.
    var sessionPoolConfig: SessionPoolConfig?

    /// KV cache dynamic quantization. KV auto-downgrades FP16 → INT4/INT8 after N tokens.
    var kvCacheQuantization: KVCacheQuantizationConfig = .default

    /// Wired memory GPU hard-isolation (Layer 0 below OOMGuard).
    var wiredMemory: WiredMemoryConfig = .default

    /// Speculative decoding. Draft model proposes tokens, main model verifies.
    /// Defaults to disabled (zero behavior change).
    var specDecoding: SpecDecodingConfig = .default

    /// VLM image resize dimensions. Applied to all inference paths so per-image
    /// token counts are consistent.
    public var vlmImageResize: CGSize

    /// Default configuration with sensible production values
    public static let `default`: EnginePoolConfig = .init(
        maxConcurrentSessions: 8,
        maxQueueSize: 32,
        modelConfigPath: "./models/config.json",
        modelDirectory: "./models",
        // First-run default = eval baseline, owner ruling 12-03 (board 33/44; consumer sessions
        // 12-04/12-05: one-turn completion, faithful report). Gate: EngineConfigModelsTests pins it.
        defaultModelId: "LiquidAI/LFM3-1.7B-MLX-4bit",
        warmupTokens: 4,
        inferenceTimeoutSeconds: 180,
        loadWaitSeconds: 120,
        sessionPoolConfig: .default,
        kvCacheQuantization: .default,
        wiredMemory: .default,
        specDecoding: .default,
        vlmImageResize: .init(width: 1024, height: 1024),
    )

    /// Build from the config system's ``AppConfig``.
    ///
    /// Maps `backend.*` → engine limits, `models.default` → model id,
    /// `backend.kvCacheQuantization` → KV cache policy.
    /// Missing or invalid values fall back to `.default`.
    ///
    /// When `appConfig` is `nil` the system works with hard-coded defaults.
    public init(from appConfig: AppConfig?, logger: Logger) {
        guard let app = appConfig else {
            self = Self.default
            logger.warning("No AppConfig available — using EnginePoolConfig defaults")
            return
        }

        self.maxConcurrentSessions = max(1, app.backend.maxConcurrentSessions)
        self.maxQueueSize = 32
        self.modelConfigPath = "./models/config.json"
        self.modelDirectory = "./models"

        // Resolve default model from config, fallback to hard-coded.
        // Bare "org/repo" → Loader's defaultHub decides.
        // HF override: use "hf:org/repo" in modelId directly.
        // models.<id>.enabled = false ⇒ treat as unconfigured (skip entry, fall through to default).
        if let defaultEntry = app.models["default"], defaultEntry.enabled {
            self.defaultModelId =
                switch defaultEntry.source {
                case "huggingface": "hf:\(defaultEntry.modelId)"
                default: defaultEntry.modelId
                }
        } else {
            if app.models["default"] != nil {
                logger.info(
                    "models.default.enabled=false — skipping as engine default, using built-in default"
                )
            }
            self.defaultModelId = Self.default.defaultModelId
        }
        self.warmupTokens = 4
        self.inferenceTimeoutSeconds = 180
        self.loadWaitSeconds = 120
        self.sessionPoolConfig = .default
        self.kvCacheQuantization = app.backend.kvCacheQuantization
        self.wiredMemory = app.backend.wiredMemory
        self.specDecoding = app.backend.specDecoding
        self.vlmImageResize = .init(
            width: app.backend.vlmImageResizeWidth, height: app.backend.vlmImageResizeHeight)

        let backendStr = app.backend.preference.joined(separator: ", ")
        logger.info(
            "EnginePoolConfig from AppConfig — backend: \(backendStr), defaultModel: \(self.defaultModelId), sessions: \(self.maxConcurrentSessions)"
        )
    }

    init(
        maxConcurrentSessions: Int,
        maxQueueSize: Int,
        modelConfigPath: String,
        modelDirectory: String,
        defaultModelId: String,
        warmupTokens: Int,
        inferenceTimeoutSeconds: Int,
        loadWaitSeconds: Int = 120,
        sessionPoolConfig: SessionPoolConfig?,
        kvCacheQuantization: KVCacheQuantizationConfig,
        wiredMemory: WiredMemoryConfig,
        specDecoding: SpecDecodingConfig = .default,
        vlmImageResize: CGSize? = nil,
    ) {
        self.maxConcurrentSessions = maxConcurrentSessions
        self.maxQueueSize = maxQueueSize
        self.modelConfigPath = modelConfigPath
        self.modelDirectory = modelDirectory
        self.defaultModelId = defaultModelId
        self.warmupTokens = warmupTokens
        self.inferenceTimeoutSeconds = inferenceTimeoutSeconds
        self.loadWaitSeconds = loadWaitSeconds
        self.sessionPoolConfig = sessionPoolConfig
        self.kvCacheQuantization = kvCacheQuantization
        self.wiredMemory = wiredMemory
        self.specDecoding = specDecoding
        self.vlmImageResize = vlmImageResize ?? .init(width: 1024, height: 1024)
    }
}
