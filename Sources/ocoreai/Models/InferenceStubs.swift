// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// InferenceStubs.swift. Shared inference types & fallback stubs
///
/// Shared types (SamplingConfiguration, InferenceOptions etc.) serve as the
/// intermediate representation between handler layer and backend implementation.
/// Actual inference stubs are compiled only when neither `coreai` nor `mlx`
/// backend is available (e.g. CI without Apple Silicon).

// MARK: - Shared Inference Types (always compiled)

import Foundation
import Logging

// MARK: - Prefill Configuration

/// Prefill parameters for prompt chunking.
///
/// Aligns with upstream `MLXLMCommon.PrefillParameters` (Evaluate.swift L58,
/// PrefillParameters.swift): stepSize controls ceiling per forward, chunking
/// controls division strategy, progress reports prefill progress.
public struct PrefillConfig: Sendable, Codable, Equatable {
    /// Ceiling on tokens evaluated per prefill forward. `nil` lets each model
    /// pick its own default (512 for the generic path).
    public var stepSize: Int?

    /// Chunking strategy for dividing the prompt.
    /// - balanced: fewest equal chunks that respect step-size ceiling (default, aligns
    ///   with upstream PrefillParameters.Chunking.balanced)
    /// - remainder: legacy stride. Chunks of exactly the step size
    /// - unchunked: whole prompt in one forward (validation only)
    public var chunking: Chunking = .balanced

    public enum Chunking: String, Sendable, Codable, Equatable, CaseIterable {
        case balanced
        case remainder
        case unchunked
    }

    public static let `default` = PrefillConfig()

    public init(
        stepSize: Int? = nil,
        chunking: Chunking = .balanced
    ) {
        self.stepSize = stepSize
        self.chunking = chunking
    }

    // MARK: Codable. Lenient (12-factor partial yaml: owner keys win, rest default)
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.stepSize = try? c.decode(Int.self, forKey: .stepSize)
        self.chunking = (try? c.decode(Chunking.self, forKey: .chunking)) ?? d.chunking
    }

    private enum CodingKeys: String, CodingKey {
        case stepSize, chunking
    }

    /// Map to upstream chunking. Use string equivalence. InferenceStubs has no
    /// backend dependency so we cannot import MLXLMCommon here. Map at the bridge.
}

// MARK: - Sampling Configuration

/// Intermediate sampling configuration. Used by both CoreAI and MLX backends.
/// `mode` field mirrors upstream MLXSamplingMode (greedy/nucleus/topK) for mode-driven
/// sampling parameter resolution (explicit-zero-wins semantics).
struct SamplingConfiguration: Codable, Equatable {
    var seed: Int64?
    var temperature: Double?
    var topP: Double?
    var topK: Int?
    /// Sampling mode (mirrors ConfigStruct.SamplingMode). nil → legacy per-field behavior.
    var mode: SamplingMode?
    var minP: Double?
    var repetitionPenalty: Double?
    /// Recent-token window for repetition penalty (nil = full generated history).
    var repetitionPenaltyWindow: Int?
    var presencePenalty: Double?
    var frequencyPenalty: Double?
    var stopSequences: [String]?
    var combined: Bool = true

    // Prefill configuration. Structured to match upstream PrefillParameters
    var prefill: PrefillConfig = .default
    // GenerateParameters fields that control KV cache/windowing
    var maxKVSize: Int? = nil
    var kvBits: Int? = nil
    var kvGroupSize: Int = 64
    var quantizedKVStart: Int = 0
    var kvScheme: String? = nil
    var repetitionContextSize: Int = 20
    var presenceContextSize: Int = 20
    var frequencyContextSize: Int = 20

    init(
        seed: Int64? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        mode: SamplingMode? = nil,
        minP: Double? = nil,
        repetitionPenalty: Double? = nil,
        repetitionPenaltyWindow: Int? = nil,
        presencePenalty: Double? = nil,
        frequencyPenalty: Double? = nil,
        stopSequences: [String]? = nil,
        combined: Bool = true,
        prefill: PrefillConfig = .default,
        maxKVSize: Int? = nil,
        kvBits: Int? = nil,
        kvGroupSize: Int = 64,
        quantizedKVStart: Int = 0,
        kvScheme: String? = nil,
        repetitionContextSize: Int = 20,
        presenceContextSize: Int = 20,
        frequencyContextSize: Int = 20,
    ) {
        self.seed = seed
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.mode = mode
        self.minP = minP
        self.repetitionPenalty = repetitionPenalty
        self.repetitionPenaltyWindow = repetitionPenaltyWindow
        self.presencePenalty = presencePenalty
        self.frequencyPenalty = frequencyPenalty
        self.stopSequences = stopSequences
        self.combined = combined
        self.prefill = prefill
        self.maxKVSize = maxKVSize
        self.kvBits = kvBits
        self.kvGroupSize = kvGroupSize
        self.quantizedKVStart = quantizedKVStart
        self.kvScheme = kvScheme
        self.repetitionContextSize = repetitionContextSize
        self.presenceContextSize = presenceContextSize
        self.frequencyContextSize = frequencyContextSize
    }

    /// Apply normalization. Drops topK/topP when temperature == 0 (greedy).
    func normalized() -> SamplingConfiguration {
        var config = self
        if config.temperature == nil || config.temperature == 0 {
            config.topK = nil
            config.topP = nil
        }
        return config
    }

    /// Fill per-model sampling fields from a runtime `ModelSamplingConfig`,
    /// leaving any already-set field on `self` (request-level) untouched.
    ///
    /// This is the single cascade used by the Fast Path (native UI stream/
    /// complete) whose `InferenceRequest` surface carries only
    /// temperature/topP/topK/maxTokens/stopSequences. The remaining per-model
    /// parameters live solely on `ModelSamplingConfig`. Presence/frequency
    /// penalties follow the wire path's `0` = "not set" sentinel: a zero
    /// runtime value is mapped to `nil` so the engine treats it as unset.
    func fastPathDefaults(_ d: ModelSamplingConfig) -> SamplingConfiguration {
        var c = self
        if c.seed == nil { c.seed = d.seed }
        if c.mode == nil { c.mode = d.mode }
        if c.minP == nil { c.minP = d.minP.map(Double.init) }
        if c.repetitionPenalty == nil { c.repetitionPenalty = d.repetitionPenalty }
        if c.repetitionPenaltyWindow == nil {
            c.repetitionPenaltyWindow = d.repetitionPenaltyWindow
        }
        if (c.presencePenalty ?? 0) == 0, d.presencePenalty != 0 {
            c.presencePenalty = Double(d.presencePenalty)
        }
        if (c.frequencyPenalty ?? 0) == 0, d.frequencyPenalty != 0 {
            c.frequencyPenalty = Double(d.frequencyPenalty)
        }
        if c.maxKVSize == nil { c.maxKVSize = d.maxKVSize }
        if c.prefill == PrefillConfig.default { c.prefill = d.prefill }
        if c.repetitionContextSize == 20 { c.repetitionContextSize = d.repetitionContextSize }
        if c.presenceContextSize == 20 { c.presenceContextSize = d.presenceContextSize }
        if c.frequencyContextSize == 20 { c.frequencyContextSize = d.frequencyContextSize }
        return c
    }

    /// Whether repetition penalty is active (> 1.0). Aligned with upstream
    /// `SamplingConfiguration.needsRepetitionPenalty` (coreai-models 5660fc6, #176).
    var needsRepetitionPenalty: Bool {
        guard let penalty = repetitionPenalty else { return false }
        return penalty > 1.0
    }
}

/// Reasoning-level → `enable_thinking` resolution (shared by the FM and MTP
/// engine paths. A single source of truth so the two cannot diverge).
/// Aligned with upstream mlx-swift-lm `thinkingEnabled: Bool?` (nil = no
/// preference → model template default; true = force on; false = force off).
enum ReasoningResolution {
    /// Resolve a user's explicit reasoning intent to the `enable_thinking`
    /// preference.
    ///
    /// - `reasoningLevel` set (FM path): "light"/"moderate"/"deep" → `true`
    ///   (explicit ON, case-insensitive); any other non-empty level
    ///   (e.g. "no_think", unknown or blank words) is a **disabling**
    ///   signal → `enableReasoning ?? false`. The old
    ///   `enableReasoning ? true. False` semantics: an explicit `reasoning:`
    ///   bool can override it, absent → `false` (OFF), never the model default.
    /// - `reasoningLevel` absent (`nil` or empty): an explicit `reasoning`
    ///   bool wins (`true` → on, `false` → off); no signal at all → `nil`
    ///   (model template default applies, e.g. Qwen3 family ON).
    static func thinkingEnabled(
        reasoningLevel: String? = nil,
        enableReasoning: Bool? = nil
    ) -> Bool? {
        // A whitespace-only level is malformed-but-empty → treated as "no
        // signal", so an explicit `reasoning` bool (or nil) decides.
        guard
            let level = reasoningLevel?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !level.isEmpty
        else {
            return enableReasoning
        }
        switch level.lowercased() {
        case "light", "moderate", "deep":
            return true
        default:
            return enableReasoning ?? false
        }
    }
}

/// Intermediate inference options. Used by both CoreAI and MLX backends.
struct InferenceOptions: Codable {
    /// Tool-routing contract shared by every native (non-HTTP) client.
    ///
    /// Mirrors ChatHandler (the HTTP wire contract):
    /// `tools` non-empty ⇒ `hasNativeTools = true`, which keeps the engine
    /// OFF the macOS-27 FM `LanguageModelSession` one-shot guided path
    /// (EngineInference.swift:2588 guard) and ON the ChatSession tool
    /// **loop** (ChatSession.swift:1318 "loop can restart on tool calls":
    // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift loop can restart on tool calls
    /// emit → dispatch → feed result → continue). `declaredToolNames`
    /// carries the OpenAI `tools[]` whitelist contract (P0-3).
    ///
    /// Before this helper the two Fast Path sites (doStreamInference /
    /// doCompleteInference) set only `useGuidedGeneration` from `tools`,
    /// leaving `hasNativeTools = false`. The exact divergence that left
    /// the desktop UI unable to close a tool loop while the HTTP path
    /// could close it.
    static func toolRouting(
        from tools: [ToolDef]?
    ) -> (hasNativeTools: Bool, declaredToolNames: [String]?, declaredToolSpecsJSON: String?) {
        guard let tools, !tools.isEmpty else {
            return (false, nil, nil)
        }
        return (true, tools.map { $0.function.name }, openAIToolSpecsJSON(from: tools))
    }

    var maxTokens: Int?
    var includeLogits: Bool = false
    /// When true, use GuidedGenerationLoop for grammar-constrained output
    /// (e.g., tool calls, JSON schema responses).
    var useGuidedGeneration: Bool = false
    /// The JSON schema string to constrain output grammar.
    /// Used by tools (tool call schema) or response_format.json_schema.
    var grammarSchema: String? = nil
    /// When true the request carries a native `tools` array (function-calling)
    ///, as opposed to a `response_format.json_schema` structured-output
    /// request. Native tool calls run the SDK's **loop** (emit call →
    /// dispatch → feed result back → continue answering) via the
    /// ChatSession `toolDispatch` agent loop (MLXLMCommon
    /// `ChatSession.swift` L1003 "loop can restart on tool calls"), NOT the
    /// one-shot FM `streamResponse(to:schema:).collect()` guided path,
    /// which only records the tool call but does not feed the result back
    /// for continuation. Distinct from `useGuidedGeneration`, which covers BOTH
    /// tools and json_schema. This field lets the engine route tools to
    /// the loop while keeping json_schema on guided.
    var hasNativeTools: Bool = false
    /// Mid-turn steering (upstream #608/#798): the std lane submits queued SteerQueue
    /// entries to the live `ChatSession.steer` at generation boundaries instead of waiting
    /// for a tool-step boundary. Opt-in; false keeps today's boundary-only semantics.
    var midTurnSteer: Bool = false
    /// When true, enable reasoning/chain-of-thought mode.
    /// Passed as additionalContext["enable_thinking"] to ChatSession.
    /// Three-state (mirrors upstream mlx-swift-lm `thinkingEnabled: Bool?`):
    ///   - `nil`     → no preference, model template default applies (e.g. Qwen3 ON);
    ///   - `true`    → force thinking ON;
    ///   - `false`   → force thinking OFF.
    /// `reasoningLevel` (FM backend; light/moderate/deep) and `reasoningEffort`
    /// (model-template words) take precedence when explicitly set.
    var enableReasoning: Bool?
    /// Reasoning level for FM backend. Aligns with SDK ContextOptions.ReasoningLevel
    /// ("light", "moderate", "deep", or nil for default). ChatSession path uses
    /// enableReasoning only; this field exists for FM path granularity.
    var reasoningLevel: String? = nil
    /// Model chat-template reasoning effort (e.g. Qwen3.8 `reasoning_effort`:
    /// xhigh|medium|low), word table aligned with codex `ReasoningEffort`.
    /// Nil = model template uses its own default. Unknown values are
    /// rejected by the model template itself (Qwen3.8 raise_exception).
    /// Wire-not-brain: raw value pass-through, no local mapping.
    var reasoningEffort: String? = nil
    /// Tool calling mode. Controls whether the model is allowed, required,
    /// or disallowed from calling tools. Aligns with upstream
    /// ToolCallingModeResolution (.allowed / .required / .disallowed).
    /// - `.allowed`: Model may or may not call tools based on context.
    /// - `.required`: Model must call at least one tool before responding.
    ///   Enables think-then-call (reasoning phase followed by guided tool gen).
    /// - `.disallowed`: Tool calling is disabled even if tools are available.
    /// Default is `.auto`. ocoreai uses presence of tools to infer mode
    /// (same as current behavior).
    var toolCallingMode: String? = nil
    /// Tool-calling whitelist. The *names* the client declared in its
    /// `tools[]`, in declaration order.
    /// - nil or empty = ZERO tools injected. OpenAI wire semantics
    ///   (10-06 flip): omitting `tools[]` means "no tools this turn".
    ///   The pre-flip "full registry convenience" was falsified by live
    ///   evidence. An implicit full surface makes small models hallucinate
    ///   tool calls on plain-text requests (rejected → corrective echo →
    ///   assistant content became the corrective text). Agentic clients
    ///   (native UI included) declare their surface explicitly.
    /// - non-empty = OpenAI wire semantics: `tools[]` IS the whitelist →
    ///   engines inject exactly these names. By default a registered name uses
    ///   the registry schema and local execution; a foreign name uses the
    ///   caller's schema and hands back. External wire sets
    ///   `callerOwnsDeclaredTools` so caller schema and ownership also win collisions.
    /// Resolution is ONE choke: `resolveToolSurface` (Tools/ToolRegistry.swift).
    /// Fills the P0-3 gap the wire-contract audit flagged: `request.tools`
    /// previously only drove the `hasNativeTools` routing boolean while the
    /// advertised surface stayed the full registry (declared whitelist
    /// ignored. Double source of truth).
    var declaredToolNames: [String]? = nil
    /// The caller's own `tools[]` entries, flattened into the `ToolSpec`
    /// dictionary shape (`{"type":"function","function":{…}}`) that chat
    /// templates consume, in declaration order.
    ///
    /// This is what makes a *foreign* declaration declarable at all: names the
    /// local registry does not have previously vanished at the injection site,
    /// so the model was prompted with no tool block and could not call anything
    /// (measured 10-18: `tools:[get_weather]` → prose answer, `finish_reason:
    /// stop`, zero signal). By default the registry owns names it registers;
    /// `callerOwnsDeclaredTools` makes the external caller authoritative for collisions.
    /// The caller's `tools[]` entries as JSON text, in declaration order, in the
    /// `{"type":"function","function":{name,description,parameters}}` shape chat
    /// templates consume.
    ///
    /// This is what makes a *foreign* declaration declarable at all: names the
    /// local registry does not have previously vanished at the injection site, so
    /// the model was prompted with no tool block and could not call anything
    /// (measured 10-18: `tools:[get_weather]` → prose answer, `finish_reason:
    /// stop`, zero signal). By default the registry owns names it registers;
    /// `callerOwnsDeclaredTools` makes the external caller authoritative for collisions.
    ///
    /// A JSON string rather than `[[String: any Sendable]]` for two structural
    /// reasons: `InferenceOptions` is `Codable` (an `any Sendable` dictionary
    /// cannot synthesize it), and an `Any`→`any Sendable` bridge is a runtime check
    /// that can trap, which this wire path does not do. Same carrier convention as
    /// `grammarSchema` two fields above. Decoded once at the injection site by
    /// `declaredToolSpecs(fromJSON:)`.
    var declaredToolSpecsJSON: String? = nil
    /// External wire callers own the tools they declare. When true, the caller's
    /// spec wins a name collision and the call is handed back instead of reaching
    /// the local registry. Native clients leave this false so their tool loop can
    /// continue executing registry-owned tools.
    var callerOwnsDeclaredTools: Bool = false
    /// When set, engines use these token IDs instead of sampling.
    /// Used by MMLU-style evaluation to compute P(continuation|context).
    /// Aligned with upstream InferenceOptions.forcedContinuation.
    var forcedContinuation: [Int32]? = nil
    /// Headless / wire-surface flag (external HTTP caller, not GUI / in-process
    /// client). codex alignment (codex-rs/exec/src/lib.rs:566): headless
    /// consumers cannot be asked for approval. The `.ask` (`interactive`)
    /// verdict is coerced to a fail-closed denial instead of parking on the
    /// broker (who would approve for a foreign process?). GUI and
    /// DirectInferenceClient keep the park-and-wait broker path unchanged.
    /// Engine toolDispatch closure reads this and forwards it to
    /// `ToolRegistry.call(..., headless:)`.
    var headless: Bool = false
    /// Explicit per-turn workspace used by tools and workspace-aware handlers.
    var workspaceDirectory: String? = nil

    init(
        maxTokens: Int? = nil, includeLogits: Bool = false, useGuidedGeneration: Bool = false,
        grammarSchema: String? = nil, hasNativeTools: Bool = false,
        enableReasoning: Bool? = nil, reasoningLevel: String? = nil,
        reasoningEffort: String? = nil, toolCallingMode: String? = nil,
        declaredToolNames: [String]? = nil,
        declaredToolSpecsJSON: String? = nil,
        callerOwnsDeclaredTools: Bool = false,
        forcedContinuation: [Int32]? = nil,
        headless: Bool = false, midTurnSteer: Bool = false,
        workspaceDirectory: String? = nil
    ) {
        self.maxTokens = maxTokens
        self.includeLogits = includeLogits
        self.useGuidedGeneration = useGuidedGeneration
        self.grammarSchema = grammarSchema
        self.hasNativeTools = hasNativeTools
        self.enableReasoning = enableReasoning
        self.reasoningLevel = reasoningLevel
        self.reasoningEffort = reasoningEffort
        self.toolCallingMode = toolCallingMode
        self.declaredToolNames = declaredToolNames
        self.declaredToolSpecsJSON = declaredToolSpecsJSON
        self.callerOwnsDeclaredTools = callerOwnsDeclaredTools
        self.forcedContinuation = forcedContinuation
        self.headless = headless
        self.midTurnSteer = midTurnSteer
        self.workspaceDirectory = workspaceDirectory
    }

    init() {}
}

// MARK: - Shared types (both CoreAI and MLX backends)

/// Inference stop reason. Used by `InferenceEvent.done` across all backends
/// (MLX and CoreAI). Defined unconditionally since the CoreAI beta SDK
/// does not export this type.
enum StopReason: Int, Codable, Error {
    case maxTokens = 0
    case eos = 1
    case stopSequence = 2
    case cancelled = 3
    case error = 4

    static let maxTokensCase: StopReason = .maxTokens
    static let eosCase: StopReason = .eos
    static let stopSequenceCase: StopReason = .stopSequence
    static let cancelledCase: StopReason = .cancelled
    static let errorCase: StopReason = .error
}

// MARK: - Tokenizer stubs (only when swift-transformers is unavailable)

// GATE NOTE (2026-10-12): this block used to share the `!canImport(CoreAI)` gate
// that hides the real `Tokenizer/TokenizerManager.swift`. That conflated two
// different axes. The real registry depends on swift-transformers, not on Apple
// CoreAI. On the macOS 26 delivery build CoreAI is absent while `Tokenizers` is
// present, so this stub silently replaced the real registry: `registerTokenizer`
// became a no-op and `getTokenizer` returned nil for every model, which made
// `/v1/count-tokens` 404 on a model `/v1/models` reports ready and pushed every
// token count onto the bytes heuristic. Each stub is now gated on the dependency
// it actually substitutes.
#if !canImport(Tokenizers)

/// Empty StreamingDetokenizer for MLX-only builds. MLXLLM containers have
/// built-in tokenizers.
/// ``@unchecked Sendable``: this is a stub class with no properties. Trivially
/// Sendable, but the compiler cannot infer it because classes default to non-Sendable.
final class StreamingDetokenizer: @unchecked Sendable {}

protocol TokenizerProvider: Sendable {
    var name: String { get }
    func tokenize(messages: [[String: any Sendable]]) async throws -> [Int32]
    func detokenize(tokenIds: [Int32]) async throws -> String
    func streamingDetokenizer() -> StreamingDetokenizer
    func countTokens(messages: [[String: any Sendable]]) async throws -> Int
    /// Content-only token count for one raw string. See `DirectTokenizer.countContentTokens`.
    /// Kept on the stub protocol so the pool's call site compiles on both sides of the gate.
    func countContentTokens(text: String) async throws -> Int
    func prewarm() async throws
}

actor TokenizerManager {
    init() {}
    func registerTokenizer(for _: String, tokenizerPath _: String) async throws {}
    func registerTokenizerFromHub(for _: String, hubId _: String) async throws {}
    func getTokenizer(for _: String) -> (any TokenizerProvider)? { nil }
    func reasoningEffortMeasurement(
        for _: String, tokenizerPath _: String?
    ) async -> ReasoningEffortMeasurement {
        .unknown
    }
    @discardableResult
    func removeTokenizer(for _: String) -> Bool { false }
    func shutdown() {}

    /// Honest capability flag: this build has NO real tokenizer backend, so every
    /// token count is an estimate. Read by `/v1/capabilities` and by the log line
    /// that used to claim "context wall on real token counts" unconditionally.
    static var isRealTokenizerBackend: Bool { false }
}

#endif  // !Tokenizers

#if !canImport(CoreAI)

// MARK: - CoreAI type stubs

struct EngineOptions {
    enum KVCacheStrategy: String, Codable {
        case auto, none, manual, perLayer
    }

    var kvCacheStrategy: KVCacheStrategy = .auto
    init(kvCacheStrategy: KVCacheStrategy = .auto) {
        self.kvCacheStrategy = kvCacheStrategy
    }
}

struct CoreAIPreparedModel {
    var isSpecialized: Bool
    static func fallback() -> CoreAIPreparedModel {
        CoreAIPreparedModel(isSpecialized: false)
    }
}

struct CoreAILoadingConfig: Codable {
    static let production: CoreAILoadingConfig = .init()
    init() {}
}

actor CoreAIModelLoader {
    init(config _: CoreAILoadingConfig, logger _: Logging.Logger?) {}
    func load(modelURL _: URL, modelId _: String) async throws -> CoreAIPreparedModel {
        CoreAIPreparedModel.fallback()
    }

    func teardown() {}
}

enum EngineFactory {
    static func createEngine(config _: Data, modelURL _: URL, options _: EngineOptions) async throws
        -> StubEngine
    {
        StubEngine()
    }
}

struct StubEngine {
    func generate(
        with _: [Int32], samplingConfiguration _: SamplingConfiguration,
        inferenceOptions _: InferenceOptions
    ) -> AsyncThrowingStream<Int32, Error> {
        AsyncThrowingStream<Int32, Error> { continuation in
            continuation.finish(
                throwing: StubError("Inference unavailable — enable coreai or mlx trait"))
        }
    }

    func reset() async throws {}
    struct Sequence: AsyncSequence, AsyncIteratorProtocol {
        typealias Element = Int32
        typealias Failure = StubError
        func next() async throws -> Int32? {
            throw StubError("Stale stub call")
        }

        func makeAsyncIterator() -> Sequence {
            self
        }

        var stopReason: StopReason {
            .error
        }
    }
}

enum StubError: Error, LocalizedError {
    case disabled(String)
    init(_ message: String) {
        self = .disabled(message)
    }

    var errorDescription: String? {
        switch self {
        case .disabled(let msg): msg
        }
    }
}

#endif  // !coreai
