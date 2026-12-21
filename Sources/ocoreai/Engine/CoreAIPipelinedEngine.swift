// Copyright 2026 Apple Inc.
//
// Use of this source code is governed by a BSD-3-clause license that can
// be found in the LICENSE file or at https://opensource.org/licenses/BSD-3-Clause
// Provenance: derived from coreai-models InferenceEngines/CoreAIPipelinedEngine.swift
//   (upstream file created in #146 0bc7bc3).
//   Absorbed: #169 413947a (GPU sampler error propagation).
//   Absorbed: #170 031cb54 pipelined constrained sampling (runConstrainedCompletion,
//     tokenizeJumpForward, _encodeStepForConstrainedGeneration, maxJumpForwardTokens)
//     — encode routed via _CoreAIEncodeHelpers.encodeWithStates;
//     PipelineGate omitted (sequential loop, ≤1 encode in flight).
//   Absorbed: #176 5660fc6 (repetition penalty, tokenHistory overload).
//   Absorbed: #204 156cdb6 (prefillFunction / independent prefill graph).
//   Absorbed: #217 54e6163 (defer yield until after accept/termination check).
//   Adjudicated: 1c7c71f (window 7fd2063..1c7c71f read across 10-29 and 11-06; per-commit rows in
//   docs/agent/coreai-fork-window-log.md). #412 (8a2d32a) ported 11-12: error-guarded yield +
//   GPUErrorHolder/ErrorRecordingCommandQueue (CoreAIPipelinedEngine+Metal.swift), so a failed command
//   buffer ends the stream instead of yielding unwritten logits. Pending CI xcode-27 verification (CLT
//   compiles this out; not claimed until run). Upstream HEAD anchor for absorbed content: 54e6163.
//   Absorbed: #490 12f3700 (ported 11-12 — penalty state per generation: `forGeneration`
//   reuse-if-idle + `penaltyStateIdle` sentinel tracking + the cached-sampler penalty-stage rebuild;
//   `getOrCreateSampler` no longer creates penalty state, `runCompletion` does. Constrained path
//   matches upstream: no penalty setup. Compile-verified SDK 27.2; runtime pending CI xcode-27.
//   Row: coreai-fork-window-log.md § Window read 11-09)
//   Absorbed: #533 f5d220b (encode throw releases the gate slot and closes its spans; strides
//   hoisted out of the prepare span; the chunk interval ends on every path) and #537 25af63c
//   (the sampler cache keys on `MPSGraphSamplerGraphKey`, the fields the factory compiles from,
//   since a temperature-keyed cache ignored a changed top_p and threw on a greedy flip).
//   Absorbed: #522 783fa1a (the grammar-session cache compares `ConstrainedSessionKey`: schema,
//   stop ids as a set, vocabulary size).
//   Adjudicated: 819ec7e (window to c8e00c0 read; verdicts:
//   docs/agent/coreai-fork-window-log.md § Window read 11-23)
//   Adjudicated: af5e1d7 (#613 constrained prefill reuses prefill(), gaining the prefill-graph
//   and chunk branches; logits floored at the worst-case jump window)
//   Adjudicated: a77f659 (#620 await prefill chunk writes before the first sampling step;
//   the ring-eviction prefill site is n/a — this fork carries no slidingRingCapacity)
//   Adjudicated: 1d55466 (divergence with a reusable prefix rewinds instead of KV reset;
//   b6b1ef1 dropped the 2–4 state cap — hybrid models reach six states)
//   Adjudicated: 5ace3ca (#635 lane-capability denials raise requestRefused; the wire
//   answers 400 — see the HTTPResponseError conformance in OpenAIModels.swift)
//   Adjudicated: 9dc8193 (#628 refused at the ==2 input guard: an n-gram graph adds
//   ngram_ids and this lane's GPU compute-function runtime is unported — refusal named
//   in docs/agent/open-items.md; § Window read 12-21)

#if canImport(CoreAI)
import CoreAI
import Foundation
import Metal
import MetalPerformanceShaders
import Synchronization
import os
import Tokenizers

// MARK: - Constants

/// Maximum number of in-flight pipeline stages. Shared by the backpressure gate
/// and all buffer rotation logic to guarantee no two concurrent stages alias
/// the same memory.
private let pipelineDepth = 3
private let averageExpectedPromptSize = 256

/// MPSNDArray enforces 64-byte row-stride alignment on backing buffers.
private let minimumMPSNDArrayBufferSize = 64

// MARK: - Core AI Pipelined Engine (Public Wrapper)

/// GPU-pipelined inference engine using Core AI's encode API.
///
/// Key features:
/// - Non-blocking GPU encoding via `InferenceFunction.encode`
/// - GPU-direct token sampling (argmax/topK) via MPSGraph compute shaders
/// - Pipeline-depth-matched buffer rotation for CPU/GPU overlap
/// - Growing KV cache with pipelined expansion
/// - All tensors are owned MTLBuffers — Core AI never allocates/frees them
@available(macOS 27.0, iOS 27.0, *)
final class CoreAIPipelinedEngine: InferenceEngine, ConstrainedGenerationCapable, Sendable {
    typealias ConfigType = InternalModelConfig

    nonisolated(unsafe) private var engine: EngineImpl

    /// Token history for implicit prefix caching. Marked nonisolated(unsafe) because
    /// mutations are serialized by the generation lifecycle: generate() awaits any prior
    /// Task before starting, and the forwarding `async let` only appends tokens while
    /// runCompletion holds the engine lock. No concurrent writes are possible when the
    /// cancel-and-await contract is upheld.
    nonisolated(unsafe) private var history = TokenHistory()
    nonisolated(unsafe) private(set) var lastPrefixHitCount: Int = 0
    private let engineInUse = Atomic<Bool>(false)

    /// Cached constrained-generation session (xgrammar compiler + matcher), keyed by
    /// JSON schema. Empty slot on checkout — concurrent callers get independent sessions.
    private let _constrainedSessionCache = Mutex<ConstrainedSessionHandle?>(nil)
    let config: InternalModelConfig

    // Generation lifecycle
    private let _activeToken = Mutex<GenerationToken?>(nil)
    private let _generationTask = Mutex<Task<Void, Never>?>(nil)

    var isBusy: Bool { _activeToken.withLock { $0 != nil } }

    var processedTokenCount: Int { engine.processedTokenCount }

    init(
        config: InternalModelConfig,
        preparedModel: PreparedModel,
        options: EngineOptions = EngineOptions()
    ) async throws {
        let engine = try await EngineImpl(
            config: config, preparedModel: preparedModel, options: options)
        self.engine = engine
        self.config = config
    }

    /// Atomically claim exclusive use of `engine`.
    ///
    /// Throws `InferenceRuntimeError.invalidState` when another caller holds the lock,
    /// eliminating fatalError from the hot path.
    private func acquireEngine() throws {
        let (exchanged, _) = engineInUse.compareExchange(
            expected: false,
            desired: true,
            ordering: .acquiring
        )
        guard exchanged else {
            throw InferenceRuntimeError.invalidState("CoreAI pipelined engine already in use")
        }
    }

    /// Try to claim exclusive use of `engine` without trapping.
    ///
    /// Returns `true` if the caller now holds it (and must call `releaseEngine`), `false` if
    /// another caller holds it.
    private func tryAcquireEngine() -> Bool {
        let (exchanged, _) = engineInUse.compareExchange(
            expected: false,
            desired: true,
            ordering: .acquiring
        )
        return exchanged
    }

    private func releaseEngine() {
        engineInUse.store(false, ordering: .releasing)
    }

    func generate(
        with input: [TokenId],
        samplingConfiguration: SamplingConfiguration,
        inferenceOptions: InferenceOptions
    ) async throws -> GenerationSequence {
        if inferenceOptions.includeLogits {
            throw InferenceRuntimeError.requestRefused(
                "CoreAI pipelined engine does not support logits (GPU-side sampling). "
                    + "Use a sequential engine for constrained generation or evaluation."
            )
        }
        if inferenceOptions.forcedContinuation != nil {
            throw InferenceRuntimeError.requestRefused(
                "CoreAI pipelined engine does not support forcedContinuation (GPU-side sampling). "
                    + "Use a sequential engine for evaluation."
            )
        }
        try Self.rejectSeedIfUnsupported(samplingConfiguration)

        // Serialize: if a prior generation is still winding down (GPU drain),
        // cancel it and wait for the engine slot to be released.
        if let priorTask = _generationTask.withLock({ $0 }) {
            _activeToken.withLock { $0?.cancel() }
            await priorTask.value
        }

        let maxTokens = inferenceOptions.maxTokens
        let stopReasonStore = StopReasonStore()
        let (base, outputContinuation) =
            AsyncThrowingStream<InferenceOutput, any Error>.makeStream()

        let token = GenerationToken()
        _activeToken.withLock { $0 = token }

        let task = Task {
            do {
                try self.acquireEngine()
            } catch {
                stopReasonStore.set(.error)
                outputContinuation.finish(throwing: error)
                return
            }
            defer {
                self.releaseEngine()
                // Only clear if this generation still owns both slots
                if self._activeToken.withLock({ $0 === token }) {
                    self._activeToken.withLock { $0 = nil }
                    self._generationTask.withLock { $0 = nil }
                }
            }
            do {
                let (tokenStream, tokenContinuation) =
                    AsyncThrowingStream<InferenceEngine.TokenId, any Error>.makeStream()

                outputContinuation.onTermination = { @Sendable _ in
                    tokenContinuation.finish()
                }

                // Implicit prefix caching: resolve input against history
                var (commonPrefix, resolvedNewTokens) = self.history.resolve(input: input)

                // Detect TRUE divergence before backup (tokens actually differ)
                let isDivergence = commonPrefix < input.count && commonPrefix < self.history.count

                // Pipelined decode yields the last token without processing it; cap to KV-valid range.
                if commonPrefix > self.engine.processedTokenCount {
                    commonPrefix = self.engine.processedTokenCount
                    resolvedNewTokens = input[commonPrefix...]
                    self.history.truncate(to: commonPrefix)
                }

                self.lastPrefixHitCount = commonPrefix

                // Ensure at least 1 token for prefill (seeds the decode loop).
                // Back up by 1 if the entire input is cached.
                if resolvedNewTokens.isEmpty && commonPrefix > 0 {
                    commonPrefix -= 1
                    resolvedNewTokens = input[commonPrefix...]
                }

                if isDivergence && commonPrefix > 0 && !self.engine.hasNonTruncatableStates {
                    // Diverging after a reusable prefix: rewind to the shared prefix and
                    // replay only the suffix — the KV before the divergence is still valid (#1d55466 rewind).
                    self.history.truncate(to: commonPrefix)
                    resolvedNewTokens = input[commonPrefix...]
                }
                if isDivergence && (commonPrefix == 0 || self.engine.hasNonTruncatableStates) {
                    // Nothing reusable (empty prefix) or recurrent state can't rewind — full reset.
                    await self.engine.computeStream.currentWorkCompleted()
                    self.engine.reset()
                    self.history.clear()
                    resolvedNewTokens = input[...]
                    commonPrefix = 0
                } else if self.engine.hasNonTruncatableStates {
                    // Hybrid model: recurrent state can't be partially rewound.
                    // Full reset and replay the entire prompt.
                    if commonPrefix < self.engine.processedTokenCount {
                        await self.engine.computeStream.currentWorkCompleted()
                        self.engine.reset()
                        self.history.clear()
                        resolvedNewTokens = input[...]
                        commonPrefix = 0
                    }
                } else if commonPrefix < self.engine.processedTokenCount {
                    // Pure extension — partial rewind (buffer phase preserved)
                    await self.engine.computeStream.currentWorkCompleted()
                    self.engine.processedTokenCount = commonPrefix
                    self.engine.step = commonPrefix
                    self.history.truncate(to: commonPrefix)
                }

                let newTokens = Array(resolvedNewTokens)

                async let forwarding: Void = {
                    do {
                        for try await token in tokenStream {
                            self.history.append(token)
                            let result = outputContinuation.yield(InferenceOutput(tokenId: token))
                            if case .terminated = result {
                                tokenContinuation.finish()
                                break
                            }
                        }
                    } catch {
                        outputContinuation.finish(throwing: error)
                    }
                }()

                // Track prefill tokens BEFORE runCompletion — the forwarding loop
                // concurrently appends generated tokens, so prefill must come first.
                if !newTokens.isEmpty {
                    self.history.append(contentsOf: newTokens[...])
                }

                try await self.engine.runCompletion(
                    prompt: newTokens,
                    sampler: samplingConfiguration,
                    maxTokens: maxTokens,
                    yieldingTo: tokenContinuation
                )

                tokenContinuation.finish()
                await forwarding
                stopReasonStore.setIfUnset(.maxTokens)
                outputContinuation.finish()
            } catch is CancellationError {
                stopReasonStore.set(.cancelled)
                outputContinuation.finish()
            } catch {
                stopReasonStore.set(.error)
                outputContinuation.finish(throwing: error)
            }
        }
        _generationTask.withLock { $0 = task }
        return GenerationSequence(base: base, stopReasonStore: stopReasonStore)
    }

    /// Wait for any in-flight generate() Task to return the engine.
    ///
    /// Throws `InferenceRuntimeError.invalidState` after 5 s of spinning
    /// so callers (reset/cancel) get a proper error instead of a trap.
    private func drain() throws {
        var attempts = 0
        let deadline = ContinuousClock.now + .seconds(5)
        while engineInUse.load(ordering: .acquiring) {
            attempts += 1
            guard ContinuousClock.now < deadline else {
                throw InferenceRuntimeError.invalidState(
                    "CoreAI pipelined engine did not release after 5 s — tokenSequence Task may be stuck (spun \(attempts) times)"
                )
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    func cancel() async throws {
        let task: Task<Void, Never>? = _generationTask.withLock { task in
            task?.cancel()
            defer { task = nil }
            return task
        }
        _activeToken.withLock {
            $0?.cancel()
            $0 = nil
        }
        await task?.value
    }

    func reset(to tokenIndex: Int) async throws {
        precondition(
            tokenIndex >= 0 && tokenIndex <= processedTokenCount,
            "reset(to: \(tokenIndex)) out of range [0, \(processedTokenCount)]")
        if tokenIndex == 0 {
            // Full reset: cancel + drain + clear everything
            _activeToken.withLock {
                $0?.cancel()
                $0 = nil
            }
            _generationTask.withLock {
                $0?.cancel()
                $0 = nil
            }
            try drain()
            await engine.computeStream.currentWorkCompleted()
            guard tryAcquireEngine() else { return }
            defer { releaseEngine() }
            engine.reset()
            history.clear()
        } else {
            // Partial reset: wait for generation to finish naturally, then rewind counter.
            // Do NOT cancel — cancelling corrupts the pipeline's double-buffer state.
            // The KV cache is valid up to processedTokenCount after natural completion.
            if engine.hasNonTruncatableStates {
                throw InferenceRuntimeError.invalidState(
                    "Partial reset is not supported for hybrid models with recurrent state. "
                        + "Use reset(to: 0) and replay the prefix.")
            }
            try drain()
            await engine.computeStream.currentWorkCompleted()
            guard tryAcquireEngine() else { return }
            defer { releaseEngine() }
            engine.processedTokenCount = tokenIndex
            engine.step = tokenIndex
            history.truncate(to: tokenIndex)
        }
    }

    func cleanup() async throws {
        let cleanupSpan = InstrumentsProfiler.beginCleanup(engine: "CoreAI-Pipelined")
        if tryAcquireEngine() {
            let stream = engine.computeStream
            releaseEngine()
            await stream.currentWorkCompleted()
        }
        cleanupSpan.end()
    }

    func validateSamplingStrategy(_ config: SamplingConfiguration) throws {
        // All sampling configurations are now supported by the GPU sampler:
        // greedy, temperature, topK, topP, and minP.
    }

    func warmup(queryLength: Int, sampling: SamplingConfiguration?) async throws {
        try acquireEngine()
        defer { releaseEngine() }
        try await engine.performWarmup(queryLength: queryLength, samplingConfig: sampling)
    }

    /// Semi-pipelined GPU-accelerated constrained generation loop.
    ///
    /// Unlike `generate()` which fires steps asynchronously, each token is
    /// awaited before the next bitmask is computed (grammar state is sequential),
    /// but inference overlaps with bitmask computation within each step.
    ///
    /// The handle is returned to `ConstrainedGenerationCapable`'s internal cache
    /// automatically when the Task completes, even on error or cancellation.
    func generateConstrained(
        with input: [TokenId],
        samplingConfiguration: SamplingConfiguration,
        maxTokens: Int,
        session: ConstrainedSessionHandle
    ) throws -> InferenceTokenSequence {
        try Self.rejectSeedIfUnsupported(samplingConfiguration)
        if _generationTask.withLock({ $0 }) != nil || engineInUse.load(ordering: .acquiring) {
            throw InferenceRuntimeError.invalidState(
                "generateConstrained called while a prior generation is still in flight — caller must drain first"
            )
        }

        let (stream, continuation) = AsyncThrowingStream<Int32, Error>.makeStream()
        let stopReasonStore = StopReasonStore()

        let isCancelled = Atomic<Bool>(false)
        continuation.onTermination = { _ in
            isCancelled.store(true, ordering: .relaxed)
        }

        let token = GenerationToken()
        _activeToken.withLock { $0 = token }

        let task = Task {
            do {
                try self.acquireEngine()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            defer {
                self.releaseEngine()
                self.storeConstrainedSessionForReuse(session)
                if self._activeToken.withLock({ $0 === token }) {
                    self._activeToken.withLock { $0 = nil }
                    self._generationTask.withLock { $0 = nil }
                }
            }
            self.engine.reset()
            self.history.clear()
            do {
                try await self.engine.runConstrainedCompletion(
                    prompt: input,
                    sampler: samplingConfiguration,
                    session: session,
                    maxTokens: maxTokens,
                    isCancelled: isCancelled,
                    yieldingTo: continuation
                )
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        _generationTask.withLock { $0 = task }

        return InferenceTokenSequence(stream: stream, stopReasonStore: stopReasonStore)
    }

    // MARK: - Constrained Session Cache

    /// Reject a seeded request that reaches the GPU pipelined engine.
    ///
    /// Sampling runs on-GPU with `Float.random`, so this engine cannot honor
    /// `SamplingConfiguration.seed`. Fail loudly rather than silently ignoring the seed
    /// and returning non-reproducible tokens.
    /// (coreai-models #265, 6441c8c)
    static func rejectSeedIfUnsupported(_ config: SamplingConfiguration) throws {
        if config.seed != nil {
            throw InferenceRuntimeError.requestRefused(
                "Seeded/reproducible generation is not supported on the GPU pipelined engine "
                    + "(sampling runs on-GPU and cannot honor the seed). "
                    + "Use a sequential or static-shape engine for reproducible generation."
            )
        }
    }

    /// Check out a constrained session from the cache, or create a new one.
    /// The cache slot is emptied — concurrent calls get independent sessions.
    func getOrCreateConstrainedSession(
        jsonSchema: String,
        tokenizer: any Tokenizer,
        vocabSize: Int,
        stopTokenIds: [Int32]?
    ) throws -> ConstrainedSessionHandle {
        let key = ConstrainedSessionKey(
            schema: jsonSchema, stopTokenIds: stopTokenIds, vocabularySize: vocabSize)
        if let cached: ConstrainedSessionHandle = _constrainedSessionCache.withLock({ cache in
            guard let box = cache, box.key == key else {
                cache = nil
                return nil
            }
            cache = nil
            return box
        }) {
            cached.reset()
            return cached
        }
        let session = try ConstrainedGenerationSession(
            jsonSchema: jsonSchema,
            tokenizer: tokenizer,
            vocabSize: vocabSize,
            stopTokenIds: stopTokenIds
        )
        return ConstrainedSessionHandle(session: session, tokenizer: tokenizer)
    }

    /// Return a session box to the cache for reuse by the next call.
    func storeConstrainedSessionForReuse(_ box: ConstrainedSessionHandle) {
        _constrainedSessionCache.withLock { $0 = box }
    }
}

// MARK: - Engine Implementation

@available(macOS 27.0, iOS 27.0, *)
private struct EngineImpl: ~Copyable {
    var vocabSize: Int { config.vocabSize }

    let config: InternalModelConfig
    let options: EngineOptions
    let function: InferenceFunction

    // Prefill chunks run here when the asset has this graph. It produces no logits, so
    // the last prompt token still goes through `function` to seed sampling.
    let prefillFunction: InferenceFunction?
    /// Chunk width used when a prefill graph is present: `config.prefillChunkSize` capped
    /// at the context width. Applies only to the prefill-graph path.
    let prefillMaxQueryLength: Int
    let pipelineQueue: MTLCommandQueue
    let gpuErrors: GPUErrorHolder
    let computeStream: ComputeStream
    let device: MTLDevice

    // Descriptor metadata
    let inputIdsName: String
    let positionIdsName: String
    let keyCacheName: String
    let valueCacheName: String
    let logitsOutputName: String
    let keyCacheScalarType: NDArray.ScalarType
    let valueCacheScalarType: NDArray.ScalarType
    /// Descriptor layout (name resolution + shape policies). Absorbed from
    /// coreai-models 27a66f9 #227 — replaces per-engine positional name extraction
    /// and static-logits detection.
    let inputLayout: InputLayout

    // Base descriptors for shape resolution (preferredStrides, not contiguous)
    let inputIdsBaseDesc: NDArrayDescriptor
    let positionIdsBaseDesc: NDArrayDescriptor
    let logitsBaseDesc: NDArrayDescriptor

    // Owned MTLBuffers
    var inputTokensBuffer: MTLBuffer
    var cachePositionBuffers: [MTLBuffer]
    var decodeOutputBuffers: [MTLBuffer]
    var decodeLogitsBuffers: [MTLBuffer]

    // KV cache — reuses CoreAIKVCache protocol from KVCache+CoreAI.swift
    var kvCache: any CoreAIKVCache

    // Linear attention state bindings for hybrid models (nil for pure transformer models).
    // States 0/1 are KV cache; additional states handled by handler.
    var additionalStates: FixedMTLBufferState?
    var hasNonTruncatableStates: Bool

    // Logits — reuses GrowingLogitsBuffer from TensorStorage+CoreAI.swift
    var logits: GrowingLogitsBuffer

    // GPU sampler — reuses MPSGraphSampler from MPSGraphSamplers.swift
    var cachedSampler: (any MPSGraphSampler)?
    var cachedSamplerKey: MPSGraphSamplerGraphKey?

    // GPU repetition penalty state (coreai-models #176). Non-nil only when the
    // active sampling configuration has repetitionPenalty > 1.0 on the pipelined
    // engine. Owns a per-depth ring of Float16 penalty buffers read by the
    // composite sampler's penalty stage.
    var penaltyState: RepetitionPenaltyGPUState?
    // No step using `penaltyState` is in flight; set by the end-of-generation sentinel and reset() (#490).
    var penaltyStateIdle = true

    // State
    var processedTokenCount: Int = 0
    var step: Int = 0

    // Backpressure gate — see PipelineGate doc-comment for the failure mode it prevents.
    // Capacity matches pipeline depth: {encode logits + sampler commit + optional KV-cache grow} in flight.
    let inFlightGate = PipelineGate(capacity: pipelineDepth)

    // MARK: - Init

    init(
        config: InternalModelConfig,
        preparedModel: PreparedModel,
        options: EngineOptions = EngineOptions()
    ) async throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw InferenceRuntimeError.genericError("Failed to create Metal device")
        }

        let model = preparedModel.model

        // Get function descriptor
        guard let descriptor = model.functionDescriptor(for: config.function) else {
            throw InferenceRuntimeError.genericError(
                "Cannot find function '\(config.function)' in model")
        }

        // Validate: 2 inputs, 1+ output, 2 states
        guard descriptor.inputNames.count == 2 else {
            throw InferenceRuntimeError.invalidInputType(
                "Expected 2 inputs, got \(descriptor.inputNames.count): \(descriptor.inputNames)")
        }
        guard descriptor.outputNames.count >= 1 else {
            throw InferenceRuntimeError.invalidOutputType(
                "Expected at least 1 output, got \(descriptor.outputNames.count)")
        }
        // KV pair + any number of persistent states (hybrid models reach six with
        // conv/recurrent/PLE states) (#602).
        guard descriptor.stateNames.count >= 2 else {
            throw InferenceRuntimeError.invalidOutputType(
                "Expected at least 2 states, got \(descriptor.stateNames.count): \(descriptor.stateNames)"
            )
        }

        // Classify states using the shared factory logic
        let classified = StateHandlerFactory.classifyStates(
            descriptor: descriptor, stateKinds: nil, verbose: descriptor.stateNames.count > 2)

        // Find the growing KV pair (first two states with .kvCache kind)
        let growingNames = classified.filter { $0.kind == .kvCache }.map(\.name)
        guard growingNames.count >= 2 else {
            throw InferenceRuntimeError.invalidOutputType(
                "Expected at least 2 growing KV cache states, found \(growingNames.count) "
                    + "in: \(classified.map { "\($0.name)=\($0.kind.rawValue)" })")
        }
        let keyCacheName = growingNames[0]
        let valueCacheName = growingNames[1]

        // Fixed states: everything that isn't the primary growing KV pair
        let fixedNames =
            classified
            .filter { $0.kind == .slidingCache || $0.kind == .fixed }
            .map(\.name)
        // Additional growing states beyond the primary pair
        let extraGrowingNames = Array(growingNames.dropFirst(2))

        // Analyze descriptor for name resolution and shape policies
        // (absorbed from coreai-models 27a66f9 #227 / fix #212 — InputLayout).
        // Replaces the old `inputNames[0]/[1]/outputNames[0]` positional extraction:
        // handles alternate names (in_new_token_ids, pos_ids) and detects the
        // static [1,1,vocab] S=1 logits descriptor used by Qwen3.5 / GDN bundles.
        let layout = try InputLayout.analyze(
            model: model, functionName: config.function, config: config,
            useCompactPositionIds: false)
        let inputIdsName = layout.inputIdsName
        let positionIdsName = layout.positionIdsName
        let logitsOutputName = layout.logitsName

        // Extract state descriptors for KV cache shape/type
        guard case .ndArray(let keyCacheDesc) = descriptor.stateDescriptor(of: keyCacheName),
            case .ndArray(let valueCacheDesc) = descriptor.stateDescriptor(of: valueCacheName)
        else {
            throw InferenceRuntimeError.invalidOutputType("Cannot get KV cache state descriptors")
        }

        // Extract input descriptors
        guard case .ndArray(let inputIdsDesc) = descriptor.inputDescriptor(of: inputIdsName) else {
            throw InferenceRuntimeError.invalidInputType(
                "Cannot get descriptor for '\(inputIdsName)'")
        }
        guard case .ndArray(let posIdsDesc) = descriptor.inputDescriptor(of: positionIdsName) else {
            throw InferenceRuntimeError.invalidInputType(
                "Cannot get descriptor for '\(positionIdsName)'")
        }

        // Extract logits descriptor
        guard case .ndArray(let logitsDesc) = descriptor.outputDescriptor(of: logitsOutputName)
        else {
            throw InferenceRuntimeError.invalidOutputType(
                "Cannot get descriptor for '\(logitsOutputName)'")
        }
        guard logitsDesc.scalarType == .float16 else {
            throw InferenceRuntimeError.unsupportedLogitsType(
                "Only float16 logits supported, got \(logitsDesc.scalarType)")
        }

        // Allocate inputTokens MTLBuffer
        let inputTokensByteCount = config.maxContextLength * inputIdsDesc.scalarType.byteSize
        guard
            let inputTokensBuf = device.makeBuffer(
                length: inputTokensByteCount, options: .storageModeShared)
        else {
            throw InferenceRuntimeError.bufferAllocationFailed(
                "inputTokens (\(inputTokensByteCount) bytes)")
        }

        // Allocate pipeline-depth-matched cache position buffers
        let cachePosSize = config.maxContextLength * posIdsDesc.scalarType.byteSize
        var cachePosBuffers: [MTLBuffer] = []
        for _ in 0 ..< pipelineDepth {
            guard let buf = device.makeBuffer(length: cachePosSize, options: .storageModeShared)
            else {
                throw InferenceRuntimeError.bufferAllocationFailed(
                    "cachePositions (\(cachePosSize) bytes)")
            }
            cachePosBuffers.append(buf)
        }

        // Pre-populate cache positions with [0, 1, ..., maxCtx-1]
        for buf in cachePosBuffers {
            let ptr = buf.contents().bindMemory(to: Int32.self, capacity: config.maxContextLength)
            for i in 0 ..< config.maxContextLength {
                ptr[i] = Int32(i)
            }
        }

        // Allocate pipeline-depth-matched decode output buffers (sampler writes next token)
        var decodeOutBuffers: [MTLBuffer] = []
        for _ in 0 ..< pipelineDepth {
            let decodeOutSize = max(minimumMPSNDArrayBufferSize, MemoryLayout<Int32>.size)
            guard let buf = device.makeBuffer(length: decodeOutSize, options: .storageModeShared)
            else {
                throw InferenceRuntimeError.bufferAllocationFailed(
                    "decodeOutputBuffer (\(decodeOutSize) bytes)")
            }
            decodeOutBuffers.append(buf)
        }

        // Allocate pipeline-depth-matched decode logits buffers (inference writes logits for decode)
        let decodeLogitsSize = config.vocabSize * MemoryLayout<UInt16>.size
        var decodeLogBufs: [MTLBuffer] = []
        for _ in 0 ..< pipelineDepth {
            guard let buf = device.makeBuffer(length: decodeLogitsSize, options: .storageModeShared)
            else {
                throw InferenceRuntimeError.bufferAllocationFailed(
                    "decodeLogitsBuffer (\(decodeLogitsSize) bytes)")
            }
            decodeLogBufs.append(buf)
        }

        // Create KV cache using factory — pass original descriptors (with -1 dynamic dims intact)
        // so the factory can correctly detect growing vs static support via isDynamicKVCache().
        let kvCacheLocal = try KVCacheFactory.make(
            options: options,
            device: device,
            keyReqs: keyCacheDesc,
            valueReqs: valueCacheDesc,
            maxContextLength: config.maxContextLength
        )

        // Allocate fixed-size buffers for additional persistent states (sliding caches, hybrid states).
        var additionalStatesLocal: FixedMTLBufferState? = nil
        let allFixedNames = fixedNames + extraGrowingNames  // extra growing get resolved to max size
        if !allFixedNames.isEmpty {
            var extraStates: [(name: String, descriptor: NDArrayDescriptor)] = []
            for name in allFixedNames {
                guard case .ndArray(let desc) = descriptor.stateDescriptor(of: name) else {
                    throw InferenceRuntimeError.invalidOutputType(
                        "Cannot get descriptor for persistent state '\(name)'")
                }
                // Resolve dynamic dims to max for any extra growing states
                let resolved =
                    desc.shape.contains(where: { $0 < 0 })
                    ? desc.resolvingDynamicDimensions(
                        desc.shape.map { $0 < 0 ? config.maxContextLength : $0 })
                    : desc
                extraStates.append((name, resolved))
            }
            additionalStatesLocal = try FixedMTLBufferState(states: extraStates, device: device)
        }

        // Without a prefill graph, prefill runs through `function` exactly as before.
        let prefillMaxQueryLen = prefillQueryLength(
            prefillChunkSize: config.prefillChunkSize,
            maxContextLength: config.maxContextLength)
        let prefillFn = try loadPrefillGraph(
            from: model, matching: descriptor, mainName: config.function)
        if prefillFn != nil {
            CLILogger.log("Found '\(prefillGraphFunctionName)' graph — prefill skips the LM head")
        }

        // Create growing logits buffer (reuses TensorStorage+CoreAI.swift).
        // Static-logits bundles (S=1 GDN, e.g. Qwen3.5) must match the fixed dim;
        // dynamic models start at the prompt-size guess and grow. (#212 fix)
        let logitsMaxCapacity: Int
        let logitsInitialCapacity: Int
        if case .fixed(let seqLen) = layout.logitsPolicy {
            logitsMaxCapacity = seqLen
            logitsInitialCapacity = seqLen
        } else {
            logitsMaxCapacity = config.maxContextLength
            logitsInitialCapacity = prefillLogitsInitialCapacity(
                hasPrefillGraph: prefillFn != nil,
                averagePromptSize: averageExpectedPromptSize
            )
        }
        let logitsRef = try GrowingLogitsBuffer(
            device: device,
            descriptor: descriptor,
            name: logitsOutputName,
            vocabSize: config.vocabSize,
            maxCapacity: logitsMaxCapacity,
            initialCapacity: logitsInitialCapacity
        )

        // Load inference function
        guard let fn = try model.loadFunction(named: config.function) else {
            throw InferenceRuntimeError.genericError(
                "Cannot load function '\(config.function)'")
        }

        guard let baseQueue = device.makeCommandQueue() else {
            throw InferenceRuntimeError.invalidState(
                "Failed to allocate MTLCommandQueue for CoreAIPipelinedEngine")
        }
        baseQueue.label = "CoreAIPipelinedEngine.queue"
        // Every command buffer on the queue, including Core AI's and the samplers', records into gpuErrors.
        let gpuErrors = GPUErrorHolder()
        let pipelineQueue = ErrorRecordingCommandQueue(baseQueue, errors: gpuErrors)
        let computeStream = ComputeStream(commandQueue: pipelineQueue)

        // Assign
        self.config = config
        self.options = options
        self.function = fn
        self.prefillFunction = prefillFn
        self.prefillMaxQueryLength = prefillMaxQueryLen
        self.pipelineQueue = pipelineQueue
        self.gpuErrors = gpuErrors
        self.computeStream = computeStream
        self.device = device
        self.inputIdsName = inputIdsName
        self.positionIdsName = positionIdsName
        self.keyCacheName = keyCacheName
        self.valueCacheName = valueCacheName
        self.logitsOutputName = logitsOutputName
        self.keyCacheScalarType = keyCacheDesc.scalarType
        self.valueCacheScalarType = valueCacheDesc.scalarType
        self.inputIdsBaseDesc = inputIdsDesc
        self.positionIdsBaseDesc = posIdsDesc
        self.logitsBaseDesc = logitsDesc
        self.inputTokensBuffer = inputTokensBuf
        self.cachePositionBuffers = cachePosBuffers
        self.decodeOutputBuffers = decodeOutBuffers
        self.decodeLogitsBuffers = decodeLogBufs
        self.kvCache = kvCacheLocal
        self.additionalStates = additionalStatesLocal
        self.hasNonTruncatableStates = classified.contains(where: { $0.kind == .fixed })
        self.logits = logitsRef
        self.inputLayout = layout
        self.cachedSampler = nil
        self.cachedSamplerKey = nil
        self.penaltyState = nil

    }

    // MARK: - Sampler

    /// Returns the cached sampler when `config` compiles to the same graph it was built for, else
    /// builds a new one. Steps already in flight keep the sampler they were given (upstream #537:
    /// a temperature-keyed cache silently ignored a changed top_p and threw on a greedy flip).
    private mutating func getOrCreateSampler(for config: SamplingConfiguration) throws
        -> any MPSGraphSampler
    {
        let config = config.normalized()
        let key = MPSGraphSamplerGraphKey(config)
        if let cachedSampler, cachedSamplerKey == key {
            return cachedSampler
        }

        // Penalty state is created per generation in runCompletion (#490), not cached here.
        if config.needsRepetitionPenalty, config.temperature == 0 {
            throw InferenceRuntimeError.invalidArgument(
                "Repetition penalty with greedy sampling is not supported on pipelined engine. "
                    + "Use temperature > 0, or use a sequential engine.")
        }

        let newSampler = try MPSGraphSamplerFactory.makeSampler(
            device: device,
            vocabSize: self.config.vocabSize,
            config: config
        )
        cachedSampler = newSampler
        cachedSamplerKey = key
        return newSampler
    }

    // MARK: - Core Encode Step

    /// Encodes inference + GPU sampling for one step.
    ///
    /// 1. Construct RawView/MutableRawView from MTLBuffers with current shapes
    /// 2. Encode to ComputeStream (non-blocking)
    /// 3. withMetal3Queue: encode GPU argmax/topK (writes to rotating decodeOutputBuffers)
    /// 4. Callback yields token
    private mutating func _encodeNextStepGPU(
        tokens: some Collection<Int32>,
        gpuSampler: any MPSGraphSampler,
        yieldingTo continuation: AsyncThrowingStream<InferenceEngine.TokenId, Error>.Continuation
    ) async throws {
        let currentStep = processedTokenCount

        let actualTokenCount = tokens.isEmpty ? 1 : tokens.count
        let queryLength = actualTokenCount

        defer {
            processedTokenCount += actualTokenCount
            step += 1
        }

        let encodeStepID = InstrumentsProfiler.beginCustomInterval(
            name: "CoreAIPipelinedEncodeNextStep",
            details: "step=\(currentStep) qLen=\(queryLength)"
        )

        // Strides come first because they can throw, and nothing inside the prepare span may. A
        // throw escaping a begun span leaves it reported as never ended (upstream #533).
        let posLength = processedTokenCount + queryLength
        let tokenShape = [1, queryLength]
        let tokenStrides = try resolvedStrides(descriptor: inputIdsBaseDesc, shape: tokenShape)
        let posShape = [1, posLength]
        let posStrides = try resolvedStrides(descriptor: positionIdsBaseDesc, shape: posShape)
        let logitsShape = [1, queryLength, vocabSize]
        let logitsStrides = try resolvedStrides(descriptor: logitsBaseDesc, shape: logitsShape)

        // PrepareStep: write tokens + build views
        let prepareSpan = InstrumentsProfiler.beginPrepareStep(
            step: currentStep, operation: "write+build", engine: "CoreAI-Pipelined")

        // Prefill: write tokens at their natural position so this step's region is disjoint
        // from any prior chunk's region still in-flight on the GPU (encode holds a live
        // MTLBuffer reference; no encodeWriteOperands serialization available in Core AI).
        // Decode: token is in the previous step's decodeOutputBuffer — no CPU write needed.
        let tokenByteOffset = processedTokenCount * MemoryLayout<Int32>.size
        if !tokens.isEmpty {
            let ptr = inputTokensBuffer.contents().bindMemory(
                to: Int32.self, capacity: processedTokenCount + queryLength)
            for (i, token) in tokens.enumerated() {
                ptr[processedTokenCount + i] = token
            }
        }

        // Select cache position buffer for this step (pipeline-depth-matched rotation)
        let cachePosBuffer = cachePositionBuffers[step % pipelineDepth]

        // Build Inputs as AsyncValue (from MTLBuffers)
        let tokenValue: InferenceFunction.AsyncValue
        if tokens.isEmpty {
            // Decode: read input token from previous step's decode output buffer
            tokenValue = unsafe InferenceFunction.AsyncValue(
                unsafeBuffer: decodeOutputBuffers[(step + pipelineDepth - 1) % pipelineDepth],
                byteOffset: 0,
                scalarType: .int32,
                shape: tokenShape,
                strides: tokenStrides
            )
        } else {
            // Prefill: read from inputTokensBuffer at natural position
            tokenValue = unsafe InferenceFunction.AsyncValue(
                unsafeBuffer: inputTokensBuffer,
                byteOffset: tokenByteOffset,
                scalarType: .int32,
                shape: tokenShape,
                strides: tokenStrides
            )
        }
        let posValue = unsafe InferenceFunction.AsyncValue(
            unsafeBuffer: cachePosBuffer,
            byteOffset: 0,
            scalarType: .int32,
            shape: posShape,
            strides: posStrides
        )

        let asyncInputs: [String: InferenceFunction.AsyncValue] = [
            inputIdsName: tokenValue,
            positionIdsName: posValue,
        ]

        // Build States as AsyncMutableValue (KV cache, in-place update)
        let keyBuffer = kvCache.keyBinding.metalBuffer
        let keyShape = kvCache.keyBinding.layout.shape
        let keyStrides = kvCache.keyBinding.layout.strides
        var keyState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: keyBuffer,
            byteOffset: 0,
            scalarType: keyCacheScalarType,
            shape: keyShape,
            strides: keyStrides
        )
        let valBuffer = kvCache.valueBinding.metalBuffer
        let valShape = kvCache.valueBinding.layout.shape
        let valStrides = kvCache.valueBinding.layout.strides
        var valState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: valBuffer,
            byteOffset: 0,
            scalarType: valueCacheScalarType,
            shape: valShape,
            strides: valStrides
        )

        // Build Output as AsyncMutableValue (logits)
        // Decode uses per-step rotating buffer; prefill uses the shared growing buffer.
        let logitsOutputBuffer =
            tokens.isEmpty ? decodeLogitsBuffers[step % pipelineDepth] : logits.metalBuffer

        prepareSpan.end()

        // Backpressure: cap outstanding encode calls
        await inFlightGate.acquire()

        // Encode inference using the public encode() API.
        // This commits + uses runAfterSyncPoint (no stream wait) — enables true pipelining.
        let logitsSpan = InstrumentsProfiler.beginLogitsInference(
            step: currentStep, tokens: queryLength, engine: "CoreAI-Pipelined")

        // Swift 6 lifetime safety: AsyncMutableViews uses @lifetime(self: &mutableValue)
        // on insert(), so all inserts + consume must be in the same scope without branching.
        do {
            try _CoreAIEncodeHelpers.encodeWithStates(
                function: function, inputs: asyncInputs,
                keyState: &keyState, keyCacheName: keyCacheName,
                valState: &valState, valueCacheName: valueCacheName,
                additionalStates: additionalStates,
                logitsBuffer: logitsOutputBuffer, logitsName: logitsOutputName,
                logitsShape: logitsShape, logitsStrides: logitsStrides,
                computeStream: computeStream)
        } catch {
            // No sampler will run for this step to give the gate slot back, and no callback will
            // close the spans this step opened (upstream #533: without this the gate starves after
            // pipelineDepth such failures and every later step waits forever).
            inFlightGate.release()
            logitsSpan.end()
            InstrumentsProfiler.endCustomInterval(
                name: "CoreAIPipelinedEncodeNextStep",
                signpostID: encodeStepID, details: "encode error")
            throw error
        }
        logitsSpan.end()

        // GPU sampling via Metal queue
        let localGPUSampler = gpuSampler
        let outputBuffer = decodeOutputBuffers[step % pipelineDepth]
        let samplerLogitsBuffer =
            tokens.isEmpty ? decodeLogitsBuffers[step % pipelineDepth] : logits.metalBuffer
        let logitsOffset = (actualTokenCount - 1) * vocabSize * MemoryLayout<UInt16>.size
        let samplerStrategy = gpuSampler is MPSGraphArgmaxSampler ? "GPU-argmax" : "GPU-composite"
        let samplerTemperature = cachedSamplerKey?.temperature ?? 0.0

        let sampleSpan = InstrumentsProfiler.beginSampleEncoding(
            step: currentStep, strategy: samplerStrategy, temperature: samplerTemperature)

        do {
            let queue = pipelineQueue
            let localInFlightGate = inFlightGate
            let localPenaltyState = penaltyState
            let localGPUErrors = gpuErrors
            let completionCallback: (Int32, Error?) -> Void = { nextToken, error in
                // Update penalty state BEFORE releasing the gate, so the next
                // buffer(forStep:) call in this slot sees the token.
                localPenaltyState?.recordToken(nextToken)
                // Release the pipeline slot acquired before encode. Happens on
                // Metal's callback thread — PipelineGate.release() is thread-safe.
                localInFlightGate.release()
                if let error {
                    // GPU sampler failure: surface it in the generation stream
                    // instead of silently emitting token id 0 (coreai-models #169).
                    continuation.finish(throwing: error)
                    return
                }
                InstrumentsProfiler.endCustomInterval(
                    name: "CoreAIPipelinedEncodeNextStep",
                    signpostID: encodeStepID,
                    details: "token=\(nextToken)"
                )
                // A failed command buffer (this step's or an earlier one's) left the logits unwritten.
                localGPUErrors.yield(nextToken, to: continuation)
            }

            if queryLength == 1 {
                // Penalty-aware path for decode steps when the sampler was compiled
                // with the repetition-penalty stage (aligned with upstream #176).
                if let state = localPenaltyState,
                    let compositeSampler = localGPUSampler as? MPSGraphCompositeSampler,
                    compositeSampler.penaltyEnabled
                {
                    let penaltyBuf = state.buffer(forStep: currentStep)
                    compositeSampler.encode(
                        to: queue,
                        logitsBuffer: samplerLogitsBuffer,
                        logitsOffset: logitsOffset,
                        penaltyBuffer: penaltyBuf,
                        outputBuffer: outputBuffer,
                        outputOffset: 0,
                        completion: completionCallback
                    )
                    sampleSpan.end()
                    return
                }
                do {
                    try localGPUSampler.encode(
                        to: queue,
                        logitsBuffer: samplerLogitsBuffer,
                        logitsOffset: logitsOffset,
                        outputBuffer: outputBuffer,
                        outputOffset: 0,
                        completion: completionCallback
                    )
                } catch {
                    // Synchronous throw (e.g. graph/compilation failure): release
                    // the pipeline gate acquired above and propagate to the stream.
                    localInFlightGate.release()
                    continuation.finish(throwing: error)
                    sampleSpan.end()
                    InstrumentsProfiler.endCustomInterval(
                        name: "CoreAIPipelinedEncodeNextStep",
                        signpostID: encodeStepID, details: "sampler error")
                    return
                }
            } else {
                localGPUSampler.encodeWithSlice(
                    to: queue,
                    logitsBuffer: samplerLogitsBuffer,
                    queryLength: actualTokenCount,
                    outputBuffer: outputBuffer,
                    outputOffset: 0,
                    completion: completionCallback
                )
            }
        }

        sampleSpan.end()
    }

    // MARK: - Token Generation

    private mutating func generateTokenBatch(
        count: Int,
        gpuSampler: any MPSGraphSampler,
        yieldingTo continuation: AsyncThrowingStream<InferenceEngine.TokenId, Error>.Continuation,
        isCancelled: borrowing Atomic<Bool>
    ) async throws {
        for _ in 0 ..< count {
            guard !isCancelled.load(ordering: .relaxed) else { return }
            try await _encodeNextStepGPU(
                tokens: [],
                gpuSampler: gpuSampler,
                yieldingTo: continuation
            )
        }
    }

    // MARK: - KV Cache Growth

    private mutating func growKVCacheAndRebind(neededCapacity: Int) async throws {
        let cacheSpan = InstrumentsProfiler.beginCacheManagement(
            step: processedTokenCount, operation: "grow", engine: "CoreAI-Pipelined")

        do {
            do {
                let queue = pipelineQueue
                guard let cmdBuf = queue.makeCommandBuffer() else {
                    throw KVCacheError.allocationFailed(0)
                }

                if (try kvCache.encodePipelinedExpansion(
                    forContextLength: neededCapacity,
                    commandBuffer: cmdBuf)) != nil
                {
                } else {
                    throw KVCacheError.capacityExceeded(
                        needed: neededCapacity, available: kvCache.currentCapacity)
                }
            }
        } catch {
            cacheSpan.end()
            throw error
        }
        cacheSpan.end()
    }

    // MARK: - Run Completion

    mutating func runCompletion(
        prompt: [InferenceEngine.TokenId],
        sampler: SamplingConfiguration,
        maxTokens: Int?,
        yieldingTo continuation: AsyncThrowingStream<InferenceEngine.TokenId, Error>.Continuation
    ) async throws {
        let sampler = sampler.normalized()
        let gpuSampler = try getOrCreateSampler(for: sampler)
        gpuErrors.reset()

        let isCancelled = Atomic<Bool>(false)
        continuation.onTermination = { _ in
            isCancelled.store(true, ordering: .relaxed)
        }

        // Each generation starts with empty penalty history; the old state is reused only when idle (#490).
        penaltyState = try RepetitionPenaltyGPUState.forGeneration(
            reusing: penaltyState,
            existingIsIdle: penaltyStateIdle,
            device: device,
            vocabSize: config.vocabSize,
            pipelineDepth: pipelineDepth,
            penalty: sampler.needsRepetitionPenalty ? sampler.repetitionPenalty : nil,
            windowSize: sampler.repetitionPenaltyWindow
        )
        penaltyStateIdle = false

        let contextLeftAfterPrompt = config.maxContextLength - processedTokenCount - prompt.count
        guard contextLeftAfterPrompt >= 1 else {
            throw InferenceRuntimeError.contextLengthExceeded(
                processedTokenCount, config.maxContextLength)
        }
        let totalMaxTokens = min(maxTokens ?? Int.max, contextLeftAfterPrompt)

        // Pre-grow KV cache for prompt
        let promptCapacityNeeded = min(
            processedTokenCount + prompt.count + totalMaxTokens, config.maxContextLength)
        if promptCapacityNeeded > kvCache.currentCapacity {
            do {
                let queue = pipelineQueue
                let grew = try kvCache.ensureCapacity(
                    forContextLength: promptCapacityNeeded, queue: queue)
                if grew {
                }
            }
        }

        // Prefill the prompt, then sample from the tokens prefill left behind.
        // Skip it entirely if the prompt is empty (prefix-cached continuation).
        if !prompt.isEmpty {
            let prefillStart = processedTokenCount
            let prefillTokens = try await prefill(prompt: prompt)
            // The step below reads the KV and recurrent state the chunks wrote (#620).
            await awaitPrefillWrites(since: prefillStart)

            // Process the remaining prompt tokens with sampling
            try await _encodeNextStepGPU(
                tokens: prefillTokens,
                gpuSampler: gpuSampler,
                yieldingTo: continuation
            )
        }

        // Generate-Grow-Continue loop
        var remainingTokens = totalMaxTokens - 1

        while remainingTokens > 0 {
            guard !isCancelled.load(ordering: .relaxed) else { break }

            let availableSlots = kvCache.currentCapacity - processedTokenCount
            let tokensThisRound = min(remainingTokens, availableSlots)

            if tokensThisRound > 0 {
                try await generateTokenBatch(
                    count: tokensThisRound,
                    gpuSampler: gpuSampler,
                    yieldingTo: continuation,
                    isCancelled: isCancelled
                )
                remainingTokens -= tokensThisRound
            }

            if remainingTokens > 0 {
                let neededCapacity = processedTokenCount + remainingTokens
                try await growKVCacheAndRebind(neededCapacity: neededCapacity)
            }
        }

        // Sentinel: submit an empty command buffer on the same serial queue.
        // Its addCompletedHandler fires after all real sampler callbacks (serial
        // queue FIFO ordering via MTLDispatchListApply), guaranteeing every
        // continuation.yield has returned before the caller calls finish().
        // We use a bare command buffer instead of the sampler to avoid the shared
        // MPSGraphExecutableExecutionDescriptor issue in MPSGraphCompositeSampler.
        penaltyStateIdle = await withCheckedContinuation {
            (sentinelCont: CheckedContinuation<Bool, Never>) in
            do {
                let queue = pipelineQueue
                guard let cmdBuf = queue.makeCommandBuffer() else {
                    sentinelCont.resume(returning: false)
                    return
                }
                cmdBuf.addCompletedHandler { _ in sentinelCont.resume(returning: true) }
                cmdBuf.commit()
            }
        }
        // A failure on the last step has no later yield to catch it.
        if let error = gpuErrors.error { throw error }
    }

    // MARK: - Chunked Prefill

    /// Prefill the part of the prompt that needs no logits, returning the tokens that do.
    ///
    /// With a `prefill` graph, everything but the final token goes through it in chunks:
    /// it has no LM head, so it can't seed sampling, and one token is held back.
    /// Without one, `function` serves prefill too, chunked only above `chunkThreshold`.
    /// Waits for the prefill chunks encoded since `start`, if any, before a step that reads
    /// their state. A prefill that encoded nothing (one token, or the sampled tail alone)
    /// leaves the count unchanged.
    private func awaitPrefillWrites(since start: Int) async {
        guard processedTokenCount != start else { return }
        await computeStream.currentWorkCompleted()
    }

    private mutating func prefill(prompt: [Int32]) async throws -> ArraySlice<Int32> {
        if prefillFunction != nil {
            var head = prompt.dropLast()
            for chunk in prefillChunkSizes(
                tokenCount: prompt.count, chunkSize: prefillMaxQueryLength,
                heldBack: prefillHeldBackTokens(hasPrefillGraph: true))
            {
                try await _encodeChunk(tokens: Array(head.prefix(chunk)))
                head = head.dropFirst(chunk)
            }
            return prompt.suffix(1)
        }

        if case .chunk(let threshold, _) = inputLayout.prefillPolicy,
            prompt.count > threshold
        {
            return try await processChunkedInput(tokens: prompt)
        }

        if try logits.ensureCapacity(forContextLength: max(1, prompt.count)) {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .memory
            CLILogger.log(
                "Logits buffer grew to capacity \(logits.currentCapacity) (\(fmt.string(fromByteCount: Int64(logits.currentByteCount))))"
            )
        }
        return prompt[...]
    }

    mutating func processChunkedInput(tokens: [Int32]) async throws -> ArraySlice<Int32> {
        let chunkSize: Int
        if case .chunk(_, let cs) = inputLayout.prefillPolicy {
            chunkSize = cs
        } else {
            chunkSize = config.prefillChunkSize
        }
        var remainingTokens = tokens[...]

        try logits.ensureCapacity(forContextLength: chunkSize)

        while remainingTokens.count > chunkSize {
            let chunk = Array(remainingTokens.prefix(chunkSize))
            try await _encodeChunk(tokens: chunk)
            remainingTokens = remainingTokens.dropFirst(chunkSize)
        }

        return remainingTokens
    }

    private mutating func _encodeChunk(tokens: [Int32]) async throws {
        let queryLength = tokens.count
        let currentStep = processedTokenCount
        let graphName = prefillFunction != nil ? prefillGraphFunctionName : config.function

        let chunkID = InstrumentsProfiler.beginCustomInterval(
            name: "CoreAIPipelinedChunk",
            details: "step=\(currentStep) qLen=\(queryLength) graph=\(graphName)"
        )
        // Ended on every path, a throw included (upstream #533).
        defer {
            InstrumentsProfiler.endCustomInterval(name: "CoreAIPipelinedChunk", signpostID: chunkID)
        }

        // Write at the chunk's natural position so each chunk occupies a disjoint
        // region of inputTokensBuffer. Encode holds a live MTLBuffer reference — writing
        // all chunks at offset 0 would race with the GPU reading the previous chunk.
        let ptr = inputTokensBuffer.contents().bindMemory(
            to: Int32.self, capacity: processedTokenCount + queryLength)
        for (i, token) in tokens.enumerated() {
            ptr[processedTokenCount + i] = token
        }

        let cachePosBuffer = cachePositionBuffers[step % pipelineDepth]
        let posLength = processedTokenCount + queryLength

        // Build async values and encode
        let tokenShape = [1, queryLength]
        let tokenStrides = try resolvedStrides(descriptor: inputIdsBaseDesc, shape: tokenShape)
        let posShape = [1, posLength]
        let posStrides = try resolvedStrides(descriptor: positionIdsBaseDesc, shape: posShape)

        let tokenValue = unsafe InferenceFunction.AsyncValue(
            unsafeBuffer: inputTokensBuffer,
            byteOffset: processedTokenCount * MemoryLayout<Int32>.size,
            scalarType: .int32, shape: tokenShape, strides: tokenStrides)
        let posValue = unsafe InferenceFunction.AsyncValue(
            unsafeBuffer: cachePosBuffer, byteOffset: 0,
            scalarType: .int32, shape: posShape, strides: posStrides)

        let asyncInputs: [String: InferenceFunction.AsyncValue] = [
            inputIdsName: tokenValue, positionIdsName: posValue,
        ]

        let keyBuffer = kvCache.keyBinding.metalBuffer
        let keyShape = kvCache.keyBinding.layout.shape
        let keyStrides = kvCache.keyBinding.layout.strides
        let valBuffer = kvCache.valueBinding.metalBuffer
        let valShape = kvCache.valueBinding.layout.shape
        let valStrides = kvCache.valueBinding.layout.strides
        var keyState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: keyBuffer, byteOffset: 0,
            scalarType: keyCacheScalarType, shape: keyShape, strides: keyStrides)
        var valState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: valBuffer, byteOffset: 0,
            scalarType: valueCacheScalarType, shape: valShape, strides: valStrides)
        if let prefillFn = prefillFunction {
            try _CoreAIEncodeHelpers.encodeWithStatesNoOutputs(
                function: prefillFn, inputs: asyncInputs,
                keyState: &keyState, keyCacheName: keyCacheName,
                valState: &valState, valueCacheName: valueCacheName,
                additionalStates: additionalStates,
                computeStream: computeStream)
        } else {
            let logitsShape = [1, queryLength, vocabSize]
            try _CoreAIEncodeHelpers.encodeWithStates(
                function: function, inputs: asyncInputs,
                keyState: &keyState, keyCacheName: keyCacheName,
                valState: &valState, valueCacheName: valueCacheName,
                additionalStates: additionalStates,
                logitsBuffer: logits.metalBuffer, logitsName: logitsOutputName,
                logitsShape: logitsShape,
                logitsStrides: try resolvedStrides(descriptor: logitsBaseDesc, shape: logitsShape),
                computeStream: computeStream)
        }

        processedTokenCount += queryLength
        step += 1
    }

    mutating func reset() {
        let span = InstrumentsProfiler.beginReset(engine: "CoreAI-Pipelined")
        processedTokenCount = 0
        step = 0
        cachedSampler = nil
        cachedSamplerKey = nil
        // Steps still in flight hold their own reference; a new generation allocates fresh (#490).
        penaltyState = nil
        penaltyStateIdle = true
        // Zero SSM states so the next conversation starts from a clean slate.
        additionalStates?.reset()
        span.end()
    }

    // MARK: - Warmup

    mutating func performWarmup(queryLength: Int, samplingConfig: SamplingConfiguration?)
        async throws
    {
        let warmupSpan = InstrumentsProfiler.beginWarmup()

        // A single warmup at any shape primes the framework's internal caches
        // (reshape, kernel compilation, state pool). Benchmarks show no benefit
        // from warming every bucket shape — the jump from none→any is what matters.
        let defaultWarmupLength = 256

        var shapesToWarm: [Int]
        if queryLength > 0 {
            shapesToWarm = [queryLength]
        } else {
            shapesToWarm = [1, defaultWarmupLength]
        }
        if prefillFunction != nil {
            // Multi-token shapes warm the prefill graph, so `function` needs its own
            // single-token pass.
            shapesToWarm = shapesToWarm.map { $0 > 1 ? min($0, prefillMaxQueryLength) : $0 }
            if !shapesToWarm.contains(1) { shapesToWarm.append(1) }
        }

        let maxShape = shapesToWarm.last ?? 1
        // `function` only produces prompt-wide logits when there's no prefill graph.
        try logits.ensureCapacity(forContextLength: prefillFunction != nil ? 1 : maxShape)

        do {
            let queue = pipelineQueue
            if try kvCache.ensureCapacity(forContextLength: maxShape, queue: queue) {
            }
        }

        let warmupSampler = try MPSGraphSamplerFactory.makeSampler(
            device: device,
            vocabSize: config.vocabSize,
            temperature: samplingConfig?.temperature ?? 0
        )

        for shape in shapesToWarm {
            // Write dummy tokens
            let ptr = inputTokensBuffer.contents().bindMemory(to: Int32.self, capacity: shape)
            for i in 0 ..< shape { ptr[i] = 1 }

            let cachePosBuffer = cachePositionBuffers[step % pipelineDepth]
            let posLength = processedTokenCount + shape

            let tShape = [1, shape]
            let tStrides = try resolvedStrides(descriptor: inputIdsBaseDesc, shape: tShape)
            let pShape = [1, posLength]
            let pStrides = try resolvedStrides(descriptor: positionIdsBaseDesc, shape: pShape)

            let tokenValue = unsafe InferenceFunction.AsyncValue(
                unsafeBuffer: inputTokensBuffer, byteOffset: 0,
                scalarType: .int32, shape: tShape, strides: tStrides)
            let posValue = unsafe InferenceFunction.AsyncValue(
                unsafeBuffer: cachePosBuffer, byteOffset: 0,
                scalarType: .int32, shape: pShape, strides: pStrides)
            let asyncInputs: [String: InferenceFunction.AsyncValue] = [
                inputIdsName: tokenValue, positionIdsName: posValue,
            ]

            let keyBuffer = kvCache.keyBinding.metalBuffer
            let kShape = kvCache.keyBinding.layout.shape
            let kStrides = kvCache.keyBinding.layout.strides
            let valBuffer = kvCache.valueBinding.metalBuffer
            let vShape = kvCache.valueBinding.layout.shape
            let vStrides = kvCache.valueBinding.layout.strides
            var keyState = unsafe InferenceFunction.AsyncMutableValue(
                unsafeBuffer: keyBuffer, byteOffset: 0,
                scalarType: keyCacheScalarType, shape: kShape, strides: kStrides)
            var valState = unsafe InferenceFunction.AsyncMutableValue(
                unsafeBuffer: valBuffer, byteOffset: 0,
                scalarType: valueCacheScalarType, shape: vShape, strides: vStrides)
            // Multi-token shapes must run on the prefill graph when there is one. Not just
            // to avoid compiling unused kernels: the logits buffer holds a single row in
            // that case, so a wide warmup on `function` would overrun it.
            if shape > 1, let prefillFn = prefillFunction {
                try _CoreAIEncodeHelpers.encodeWithStatesNoOutputs(
                    function: prefillFn, inputs: asyncInputs,
                    keyState: &keyState, keyCacheName: keyCacheName,
                    valState: &valState, valueCacheName: valueCacheName,
                    additionalStates: additionalStates,
                    computeStream: computeStream)
                step += 1
                continue
            }

            let lShape = [1, shape, vocabSize]
            let lStrides = try resolvedStrides(descriptor: logitsBaseDesc, shape: lShape)

            try _CoreAIEncodeHelpers.encodeWithStates(
                function: function, inputs: asyncInputs,
                keyState: &keyState, keyCacheName: keyCacheName,
                valState: &valState, valueCacheName: valueCacheName,
                additionalStates: additionalStates,
                logitsBuffer: logits.metalBuffer, logitsName: logitsOutputName,
                logitsShape: lShape, logitsStrides: lStrides,
                computeStream: computeStream)

            // Warm up argmax kernel using pipeline-matched decode buffers
            let warmupLogitsBuffer = decodeLogitsBuffers[step % pipelineDepth]
            let warmupOutputBuffer = decodeOutputBuffers[step % pipelineDepth]
            let logitsOffset = (shape - 1) * vocabSize * MemoryLayout<UInt16>.size

            do {
                let queue = pipelineQueue
                try warmupSampler.encode(
                    to: queue,
                    logitsBuffer: warmupLogitsBuffer,
                    logitsOffset: logitsOffset,
                    outputBuffer: warmupOutputBuffer,
                    outputOffset: 0,
                    completion: { _, _ in }
                )
            } catch {
                // Sync throw (graph/compilation) during warmup — propagate to the
                // caller (performWarmup is async throws). No pipeline gate acquired.
                throw error
            }

            step += 1
        }

        await computeStream.currentWorkCompleted()
        reset()

        warmupSpan.end()
    }

    // MARK: - Constrained Run Completion

    static let maxJumpForwardTokens = 64

    /// Semi-pipelined constrained generation loop.
    ///
    /// Unlike `runCompletion` which fires steps asynchronously, this awaits each
    /// token before computing the next bitmask (grammar state is sequential).
    mutating func runConstrainedCompletion(
        prompt: [Int32],
        sampler: SamplingConfiguration,
        session: ConstrainedSessionHandle,
        maxTokens: Int,
        isCancelled: borrowing Atomic<Bool>,
        yieldingTo continuation: AsyncThrowingStream<Int32, Error>.Continuation
    ) async throws {
        let gpuSampler = try getOrCreateSampler(for: sampler)

        guard let bitmaskBuffer = try gpuSampler.bitmaskBuffer else {
            throw InferenceRuntimeError.invalidArgument(
                "Constrained generation requires a sampler that supports bitmask application")
        }

        // Pre-grow KV cache
        let totalNeeded = prompt.count + maxTokens
        // Capacity growth failure is non-fatal: the prefill path degrades to the
        // current capacity (chunked prefill still proceeds); we only surface sync throws here.
        _ = try kvCache.ensureCapacity(forContextLength: totalNeeded, queue: pipelineQueue)

        // The grammar starts after the prompt, so the prompt prefills as it does in
        // runCompletion — including the prefill graph, which turns a long prompt into
        // chunks instead of one full-prompt query through the sampling graph (#613).
        let prefillStart = processedTokenCount
        let prefillTokens = Array(try await prefill(prompt: prompt))
        // The sampling step below reads the state those chunks wrote (see runCompletion).
        await awaitPrefillWrites(since: prefillStart)
        // A jump-forward step writes a logits row per token ([lastToken] + up to
        // maxJumpForwardTokens); the tail query is 1 row.
        try logits.ensureCapacity(
            forContextLength: max(prefillTokens.count, 1 + Self.maxJumpForwardTokens))

        // Fill initial bitmask
        let bitmaskPtr = bitmaskBuffer.contents().assumingMemoryBound(to: Int32.self)
        let initialMask = session.fillBitmask(into: bitmaskPtr)
        if case .terminated = initialMask { return }
        let applyInitialMask = initialMask == .constrained

        // Encode prefill and sample first token
        var lastToken: Int32 = try await withCheckedThrowingContinuation { cont in
            do {
                try _encodeStepForConstrainedGeneration(
                    tokens: prefillTokens,
                    gpuSampler: gpuSampler,
                    applyBitmask: applyInitialMask
                ) { token, error in
                    if let error = error {
                        cont.resume(throwing: error)
                    } else {
                        cont.resume(returning: token)
                    }
                }
            } catch {
                cont.resume(throwing: error)
            }
        }

        // NOTE: `lastToken` is deliberately NOT yielded here. A sampled token is
        // only emitted after the grammar has accepted it (at the top of the loop)
        // and we've confirmed the acceptance did not terminate the grammar.
        // (absorbed from coreai-models #217)

        // Constrained decode loop
        var generated = 0
        while generated < maxTokens {
            guard !isCancelled.load(ordering: .relaxed) else { break }
            try Task.checkCancellation()

            // Accept the most recently sampled token in the grammar.
            if !session.acceptToken(lastToken) { break }
            // If accepting it terminated the grammar, `lastToken` is the terminal
            // (stop) token — break WITHOUT emitting it.
            if session.isTerminated { break }

            // `lastToken` is confirmed to be valid structured content — emit it now.
            continuation.yield(lastToken)
            generated += 1
            if generated >= maxTokens { break }

            // Jump-forward: deterministic grammar segments batch-encoded
            if let jumpString = session.findJumpForwardString(),
                let jumpTokens = tokenizeJumpForward(jumpString, session: session)
            {
                let bitmaskPtr = bitmaskBuffer.contents().assumingMemoryBound(to: Int32.self)
                let postJumpMask = session.fillBitmask(into: bitmaskPtr)
                if case .terminated = postJumpMask { break }
                let applyMaskAfterJump = postJumpMask == .constrained

                lastToken = try await withCheckedThrowingContinuation { cont in
                    do {
                        try _encodeStepForConstrainedGeneration(
                            tokens: [lastToken] + jumpTokens,
                            gpuSampler: gpuSampler,
                            applyBitmask: applyMaskAfterJump
                        ) { token, error in
                            if let error = error {
                                cont.resume(throwing: error)
                            } else {
                                cont.resume(returning: token)
                            }
                        }
                    } catch {
                        cont.resume(throwing: error)
                    }
                }

                // Emit the deterministic jump-forward tokens now. The freshly sampled
                // `lastToken` is deferred to the next iteration's accept/termination
                // check so a terminal token never leaks into the output.
                for jt in jumpTokens {
                    continuation.yield(jt)
                }
                generated += jumpTokens.count
                continue
            }

            // Fill bitmask
            let bitmaskPtr = bitmaskBuffer.contents().assumingMemoryBound(to: Int32.self)
            let bitmaskResult = session.fillBitmask(into: bitmaskPtr)
            if case .terminated = bitmaskResult { break }
            let applyMask = bitmaskResult == .constrained

            lastToken = try await withCheckedThrowingContinuation { cont in
                do {
                    try _encodeStepForConstrainedGeneration(
                        tokens: [],
                        gpuSampler: gpuSampler,
                        applyBitmask: applyMask
                    ) { token, error in
                        if let error = error {
                            cont.resume(throwing: error)
                        } else {
                            cont.resume(returning: token)
                        }
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }

            // `lastToken` is delayed until the accept/termination check in the next iteration.
        }

        // Drain: sentinel command buffer to ensure all GPU work completes
        await withCheckedContinuation { (sentinelCont: CheckedContinuation<Void, Never>) in
            do {
                let queue = pipelineQueue
                guard let cmdBuf = queue.makeCommandBuffer() else {
                    sentinelCont.resume()
                    return
                }
                cmdBuf.addCompletedHandler { _ in sentinelCont.resume() }
                cmdBuf.commit()
            }
        }
    }

    /// Tokenize a jump-forward string and accept each token in the grammar.
    private func tokenizeJumpForward(
        _ string: String,
        session: ConstrainedSessionHandle
    ) -> [Int32]? {
        let tokenIds = session.tokenizeForJumpForward(string)
        guard !tokenIds.isEmpty else { return nil }

        let byteLength = string.utf8.count
        var safeCount = 0
        for i in 1 ... tokenIds.count {
            let prefixDecoded = session.decodeTokens(Array(tokenIds.prefix(i)))
            if prefixDecoded.utf8.count < byteLength {
                safeCount = i
            } else {
                break
            }
        }
        guard safeCount > 0, safeCount <= Self.maxJumpForwardTokens else { return nil }

        let safeTokens = Array(tokenIds.prefix(safeCount))

        var accepted = 0
        for tokenId in safeTokens {
            if !session.acceptToken(tokenId) {
                if accepted > 0 { session.rollback(accepted) }
                return nil
            }
            accepted += 1
        }

        return safeTokens
    }

    /// Single encode step for constrained generation (prefill or decode).
    private mutating func _encodeStepForConstrainedGeneration(
        tokens: [Int32],
        gpuSampler: any MPSGraphSampler,
        applyBitmask: Bool,
        completion: @escaping (Int32, Error?) -> Void
    ) throws {
        let actualTokenCount = tokens.isEmpty ? 1 : tokens.count
        let queryLength = actualTokenCount

        defer {
            processedTokenCount += actualTokenCount
            step += 1
        }

        let tokenByteOffset = processedTokenCount * MemoryLayout<Int32>.size
        if !tokens.isEmpty {
            let ptr = inputTokensBuffer.contents().bindMemory(
                to: Int32.self, capacity: processedTokenCount + queryLength)
            for (i, token) in tokens.enumerated() {
                ptr[processedTokenCount + i] = token
            }
        }

        let cachePosBuffer = cachePositionBuffers[step % pipelineDepth]
        let posLength = processedTokenCount + queryLength

        let tokenShape = [1, queryLength]
        let tokenStrides = try resolvedStrides(descriptor: inputIdsBaseDesc, shape: tokenShape)
        let tokenValue = unsafe InferenceFunction.AsyncValue(
            unsafeBuffer: inputTokensBuffer,
            byteOffset: tokens.isEmpty ? 0 : tokenByteOffset,
            scalarType: .int32,
            shape: tokenShape,
            strides: tokenStrides
        )
        let posShape = [1, posLength]
        let posStrides = try resolvedStrides(descriptor: positionIdsBaseDesc, shape: posShape)
        let posValue = unsafe InferenceFunction.AsyncValue(
            unsafeBuffer: cachePosBuffer,
            byteOffset: 0,
            scalarType: .int32,
            shape: posShape,
            strides: posStrides
        )

        let asyncInputs: [String: InferenceFunction.AsyncValue] = [
            inputIdsName: tokenValue,
            positionIdsName: posValue,
        ]

        let keyBuffer = kvCache.keyBinding.metalBuffer
        let keyShape = kvCache.keyBinding.layout.shape
        let keyStrides = kvCache.keyBinding.layout.strides
        var keyState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: keyBuffer, byteOffset: 0,
            scalarType: keyCacheScalarType, shape: keyShape, strides: keyStrides
        )
        let valBuffer = kvCache.valueBinding.metalBuffer
        let valShape = kvCache.valueBinding.layout.shape
        let valStrides = kvCache.valueBinding.layout.strides
        var valState = unsafe InferenceFunction.AsyncMutableValue(
            unsafeBuffer: valBuffer, byteOffset: 0,
            scalarType: valueCacheScalarType, shape: valShape, strides: valStrides
        )

        let logitsBuffer = logits.metalBuffer
        let logitsShape = [1, queryLength, vocabSize]
        let logitsStrides = try resolvedStrides(descriptor: logitsBaseDesc, shape: logitsShape)

        // NOTE: no PipelineGate here (unlike runCompletion's async encode). The
        // constrained loop is strictly sequential — each step awaits the previous
        // step's sampled token before encoding the next — so at most one encode
        // is in flight and the backpressure gate cannot stack.

        try _CoreAIEncodeHelpers.encodeWithStates(
            function: function, inputs: asyncInputs,
            keyState: &keyState, keyCacheName: keyCacheName,
            valState: &valState, valueCacheName: valueCacheName,
            additionalStates: additionalStates,
            logitsBuffer: logitsBuffer, logitsName: logitsOutputName,
            logitsShape: logitsShape, logitsStrides: logitsStrides,
            computeStream: computeStream
        )

        // GPU sampling via Metal queue
        let queue = pipelineQueue
        let outputBuffer = inputTokensBuffer

        do {
            if queryLength == 1 {
                try gpuSampler.encode(
                    to: queue, logitsBuffer: logitsBuffer, logitsOffset: 0,
                    outputBuffer: outputBuffer, outputOffset: 0,
                    applyBitmask: applyBitmask,
                    completion: { token, error in
                        completion(token, error)
                    }
                )
            } else if let compositeSampler = gpuSampler as? MPSGraphCompositeSampler {
                compositeSampler.encodeWithSlice(
                    to: queue, logitsBuffer: logitsBuffer, queryLength: actualTokenCount,
                    outputBuffer: outputBuffer, outputOffset: 0,
                    applyBitmask: applyBitmask,
                    completion: { token, error in
                        completion(token, error)
                    }
                )
            } else if let argmaxSampler = gpuSampler as? MPSGraphArgmaxSampler {
                argmaxSampler.encodeWithSlice(
                    to: queue, logitsBuffer: logitsBuffer, queryLength: actualTokenCount,
                    outputBuffer: outputBuffer, outputOffset: 0,
                    applyBitmask: applyBitmask,
                    completion: { token, error in
                        completion(token, error)
                    }
                )
            } else {
                gpuSampler.encodeWithSlice(
                    to: queue, logitsBuffer: logitsBuffer, queryLength: actualTokenCount,
                    outputBuffer: outputBuffer, outputOffset: 0,
                    completion: { token, error in
                        completion(token, error)
                    }
                )
            }
        } catch {
            completion(0, error)
        }
    }
}

@available(macOS 27.0, iOS 27.0, *)
extension CoreAIPipelinedEngine {
    /// Async sequence of `InferenceOutput` produced by `generate()`.
    ///
    /// Unlike the CPU engines, the pipelined engine samples on-device and drives
    /// output from a producer `Task`, so this sequence forwards an underlying
    /// `AsyncThrowingStream`. The producer records the `stopReason` directly.
    struct GenerationSequence: InferenceOutputSequence {
        typealias Element = InferenceOutput
        typealias Failure = Error

        let base: AsyncThrowingStream<InferenceOutput, any Error>
        let stopReasonStore: StopReasonStore

        var stopReason: InferenceStopReason? { stopReasonStore.stopReason }

        func setStopReason(_ reason: InferenceStopReason) {
            stopReasonStore.set(reason)
        }

        func makeAsyncIterator() -> Iterator {
            Iterator(base: base.makeAsyncIterator(), stopReasonStore: stopReasonStore)
        }
    }
}

@available(macOS 27.0, iOS 27.0, *)
extension CoreAIPipelinedEngine.GenerationSequence {
    struct Iterator: AsyncIteratorProtocol {
        typealias Element = InferenceOutput
        typealias Failure = Error

        var base: AsyncThrowingStream<InferenceOutput, any Error>.AsyncIterator
        let stopReasonStore: StopReasonStore

        mutating func next() async throws -> InferenceOutput? {
            do {
                return try await base.next()
            } catch is CancellationError {
                // The producer Task is independent and won't observe the
                // consumer's cancellation, so record it from the consumer side.
                stopReasonStore.set(.cancelled)
                throw CancellationError()
            } catch {
                stopReasonStore.set(.error)
                throw error
            }
        }
    }
}

#endif
