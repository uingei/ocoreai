// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// EngineHandle.swift. Non-blocking facade returned by EnginePool/acquire
///
/// Extracted from EngineManager.swift. Every handler creates one per
/// request and ``defer``-releases it. All operations delegate to the
/// pool actor via mailbox isolation. The handle never blocks.

import Foundation

// MARK: - Engine Handle (Type-Erased Facade)

/// Lightweight non-blocking facade returned by ``EnginePool/acquire(model:)``.
///
/// Delegates all operations to ``EnginePool`` via actor mailbox isolation.
/// The handler creates one handle per request and releases it on completion.
struct EngineHandle {
    /// Model identifier for this handle
    let modelId: String

    /// Session tracking ID (used by KV cache manager for GPU accounting)
    let sessionId: String

    /// Reference to the engine pool actor
    let pool: EnginePool

    /// Create a new handle pointing to the given pool.
    init(modelId: String, sessionId: String, pool: EnginePool) {
        self.modelId = modelId
        self.sessionId = sessionId
        self.pool = pool
    }

    // MARK: - Lifecycle

    /// Release the session back to the pool (actor mailbox send).
    /// Call via ``defer`` to ensure cleanup on all code paths.
    func release() async {
        await pool.releaseSession(modelId: modelId, sessionId: sessionId)
    }

    /// Mark this session as active. Resets the idle eviction timer.
    /// Called at the start of inference.
    func markActive() async {
        await pool.markSessionActive(sessionId: sessionId)
    }

    // MARK: - Termination decision

    /// Whether a stream termination raises the caller's cancellation token.
    ///
    /// The token carries the caller's stop intent, and readers observe it after
    /// the turn (the GUI composer guard and the stream-cancel append path both
    /// do). A `.finished` termination means the consumer took every event —
    /// there is no engine work left to stop — and raising then makes a normal
    /// completion indistinguishable from a client cancel: the same class the
    /// ACP lane closed with `turnClientStops`, and on the GUI direct lane a
    /// `reason=eos` turn labelled 「已中断」 by its own raised token. Only
    /// `.cancelled` — the consumer stopped reading — owes an engine stop.
    static func cancelsCallerToken(
        on termination: AsyncThrowingStream<InferenceEvent, any Error>.Continuation.Termination
    ) -> Bool {
        if case .cancelled = termination { return true }
        return false
    }

    // MARK: - Tokenization (via pool delegation)

    /// Tokenize messages using the model's tokenizer.
    ///
    /// - Parameters:
    ///   - messages: Message array
    ///   - tools: The resolved tool surface this turn will render (`resolveToolSurface`'s
    ///     output). Pass it whenever the turn declares tools, or the count silently
    ///     omits the schema block the model will see.
    /// - Returns: Token ID array
    func tokenize(
        messages: [Message],
        tools: [[String: any Sendable]]? = nil
    ) async throws -> [Int32] {
        try await pool.tokenize(modelId: modelId, messages: messages, tools: tools)
    }

    /// Detokenize token IDs back to text.
    ///
    /// - Parameter tokens: Token ID array
    /// - Returns: Decoded text
    func detokenize(tokens: [Int32]) async throws -> String {
        try await pool.detokenize(modelId: modelId, tokens: tokens)
    }

    /// Count tokens for a raw text string (wraps in single user message).
    ///
    /// - Parameter text: Raw text to count
    /// - Returns: Token count
    func countTokens(text: String) async throws -> Int {
        let messages: [Message] = [.init(role: "user", content: text)]
        return try await tokenize(messages: messages).count
    }

    // MARK: - Inference (delegates to pool)

    /// Start generation. Returns async stream of ``InferenceEvent`` values.
    ///
    /// - Parameters:
    ///   - input: Tokenized input array
    ///   - sampling: Sampling configuration
    ///   - options: Inference options
    ///   - cancellation: Cancellation token (default ``none``. Never autocancels)
    /// - Returns: Async throwing stream of events
    func generateTokens(
        input: [Int32],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        cancellation: InferenceCancellation = .none,
    ) -> AsyncThrowingStream<InferenceEvent, Error> {
        if ScriptedInference.isEnabled {
            return ScriptedInference.stream()
        }
        let metrics = PerRequestMetrics()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { @Sendable term in
                if EngineHandle.cancelsCallerToken(on: term) { cancellation.cancel() }
            }
            Task {
                do {
                    for try await event in await pool.doInference(
                        modelId: modelId,
                        input: input,
                        sampling: sampling,
                        options: options,
                        metrics: metrics,
                        cancellation: cancellation,
                    ) {
                        guard !Task.isCancelled else { break }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// Start generation from messages directly. Eliminates tokenize→detokenize→re-tokenize loop on MLX path.
    ///
    /// On MLX backend: passes messages directly to ``ChatSession`` (MLX tokenizes internally).
    /// On CoreAI backend: falls through to ``generateTokens(input:sampling:options:)`` after tokenizing.
    ///
    /// - Parameters:
    ///   - messages: Message array (tokenized on CoreAI, passed directly on MLX)
    ///   - sampling: Sampling configuration
    ///   - options: Inference options
    ///   - conversationId: Optional conversation ID for session pooling / KV cache reuse
    ///   - cancellation: Cancellation token (default ``none``. Never autocancels)
    /// - Returns: Async throwing stream of events
    /// - Parameter turnToken: The caller's turn key, threaded to the dispatch chokepoint so
    ///   the claim/audit record this turn produces is attributable to it
    ///   (`Models/ClaimVsAudit.swift`). nil keeps today's behavior: the engine mints its own
    ///   token and the dispatches belong to no caller-queried turn.
    func generateFromMessages(
        messages: [Message],
        sampling: SamplingConfiguration,
        options: InferenceOptions,
        conversationId: String? = nil,
        cancellation: InferenceCancellation = .none,
        turnToken: String? = nil,
    ) -> AsyncThrowingStream<InferenceEvent, Error> {
        if ScriptedInference.isEnabled {
            return ScriptedInference.stream()
        }
        let metrics = PerRequestMetrics()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { @Sendable term in
                if EngineHandle.cancelsCallerToken(on: term) { cancellation.cancel() }
            }
            Task {
                do {
                    for try await event in await pool.doInferenceMLX(
                        modelId: modelId,
                        messages: messages,
                        sampling: sampling,
                        options: options,
                        metrics: metrics,
                        conversationId: conversationId,
                        cancellation: cancellation,
                        turnToken: turnToken,
                    ) {
                        guard !Task.isCancelled else { break }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
