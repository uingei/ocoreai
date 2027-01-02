// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Chat ViewModel. Manages streaming, loading/error states, and message history.
///
/// @Observable: property-level change tracking.
/// Fast Path: SwiftUI → DirectInferenceClient → EnginePool (zero HTTP).
/// Single source of truth for engine readiness: OcoreaiEngine.shared.engineReady.
///
/// Persistence: every user/assistant message lands in SQLite via SessionCompressor; one
/// session per modelId, its history loaded on `start()`, cleared and recreated on
/// `resetConversation()`.

import Foundation
import Logging
import Observation
import SwiftUI

// MARK: - Chat Message

/// ChatMessage. UI-layer message type with optional structured content.
///
/// Design:
/// - `content: String`. Flat text (legacy, SQLite-compatible, streaming accumulation)
/// - `parts: [TranscriptPart]?`. Structured semantic blocks (text/reasoning/toolCall/image)
///   When present, `parts` is the source of truth for rendering; `content` is a fallback.
///
/// Backward compat: messages from DB restore or legacy code still set `content` only.
/// New code should populate `parts` when available (e.g., AgentLoop tool call logs,
/// reasoning traces). The `textContent` computed property joins parts into a flat
/// string for persistence and fallback rendering.
struct ChatMessage: Identifiable, Hashable {
    let id = UUID()
    let role: String
    let content: String
    /// Flat text. Legacy + SQLite-compatible + streaming fallback
    let parts: [TranscriptPart]?
    /// Structured content. Source of truth when present
    let timestamp: Date
    let imageURLs: [String]
    /// Base64 data URLs for inline preview
    let interrupted: Bool
    /// true when truncated by user cancel. Used for context filtering, not string suffix check

    /// Plain-text representation joining all parts for persistence and fallback.
    /// Uses the same logic as TranscriptPartMessage.flatText so textContent == content
    /// when only text-only parts are present. The behavioral invariant (see git history).
    var textContent: String {
        if let partsParts = parts {
            return TranscriptPartMessage(texts: partsParts).flatText
        }
        return content
    }

    /// Whether this message has structured semantic parts for rich rendering.
    var hasParts: Bool {
        parts != nil && !(parts?.isEmpty ?? true)
    }

    /// Legacy initializer. Sets flat content only (for SQLite restore, streaming)
    init(
        role: String, content: String, timestamp: Date = .now, imageURLs: [String] = [],
        interrupted: Bool = false
    ) {
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.imageURLs = imageURLs
        parts = nil
        self.interrupted = interrupted
    }

    /// Structured initializer. Builds parts from semantic blocks
    init(role: String, parts: [TranscriptPart], timestamp: Date = .now, interrupted: Bool = false) {
        self.role = role
        self.content = TranscriptPartMessage(texts: parts).flatText  // fallback for persistence
        self.parts = parts
        self.timestamp = timestamp
        self.imageURLs = []
        self.interrupted = interrupted
    }

    /// Interrupted initializer, for truncated assistant messages
    init(role: String, content: String, interrupted: Bool) {
        self.role = role
        self.content = content
        self.timestamp = .now
        self.imageURLs = []
        parts = nil
        self.interrupted = interrupted
    }
}

/// Helper to flatten TranscriptPart array into a plain string for compatibility.
private struct TranscriptPartMessage {
    let texts: [TranscriptPart]

    var flatText: String {
        texts.compactMap {
            switch $0 {
            case .text(let t): return t
            case .reasoning(let r): return r
            case .toolCall(let tc): return "[Tool: \(tc.name): \(tc.resultSummary ?? "")]"
            case .compactionNote(let n): return "[Compacted: \(n) earlier message(s) removed]"
            case .truncatedByBudget: return "[Truncated by token budget]"
            case .emptyTurn: return nil
            case .image: return nil
            case .video: return nil
            }
        }.joined(separator: " ")
    }
}

// MARK: - Inference Phase (UI mirror of inference pipeline phases)

/// Inference phase for progress display. Mirrors DirectChatChunk.InferencePhase
/// but lives in the UI module to avoid cross-layer coupling.
enum InferencePhase: Sendable {
    case preparing
    case prefilling(processed: Int, total: Int?)
    case generating
    case toolExecuting(name: String)
}

// MARK: - Chat State

@Observable
@MainActor
final class ChatState {
    /// Logger for persistence operations
    private static let logger = Logger(label: "ocoreai.chat")

    /// Shared singleton. Survives view recreation (tab switch, NavigationSplitView).
    /// Accessed as `@State initial: ChatState.shared` in ChatView to hold the
    /// @Observable reference. Mutation tracking works through the singleton's identity.
    static let shared = ChatState()
    // internal (was private) so the test target can construct an isolated
    // instance via `@testable import ocoreai`. Same pattern as ContextStatusStore.
    internal init(sessionId: Int64? = nil, inferenceSessionId: String? = nil) {
        self.sessionId = sessionId
        self.inferenceSessionId = inferenceSessionId
    }

    /// Durable-write seam for steer admission tests. Production uses SessionCompressor.
    internal var persistSteerHook: (@MainActor (Int64, String, String) async throws -> Void)?

    /// Composer draft (typed text + staged attachments). Lifted out of
    /// `ChatView`'s `@State` so it survives the `TabDetailView` switch that
    /// recreates ChatView on every tab change (Application `TabDetailView`
    /// rebuilds its content branch; a view-local @State is discarded with it).
    /// Codex `#46750` ("Preserve startup drafts and submit them when the
    /// session is ready") invariant, applied to the GUI axis: edits are never
    /// lost when the app is cold, tab-switched, or the engine goes not-ready.
    /// Failure-path safety is complementary: `retryLastMessage()` below still
    /// re-submits the last input explicitly. The draft here keeps the CURRENT
    /// typed text editable in that window instead of leaving the field blank.
    var inputText: String = ""
    var pendingAttachments: [AttachedImage] = []

    // MARK: - Edit-and-resend (in-place instruction correction)
    //
    // Which user message is currently open in an inline editor, and the text
    // being edited. Living on the shared state (not @State inside the row view)
    // so a row recreation. Tab switch, streaming re-render, new message,
    // cannot silently discard a half-typed correction, which is exactly the
    // failure this feature exists to remove.
    var editingMessageID: UUID?
    var editingText: String = ""

    // MARK: - Mid-turn steering (Hermes-style)
    //
    // While a stream is active, the composer stays LIVE: sending routes here
    // instead of being disabled. Each steer is persisted as a user message
    // before it is enqueued to SteerQueue keyed by inferenceSessionId, the same
    // convKey the engine drains at tool-loop boundaries. If the engine drains it
    // this turn, the model course-corrects mid-flight; if not, it reaches the
    // model via persisted history on the next request. A failed durable write is
    // not admitted: the composer keeps the text and shows the failure.

    /// Composer text staged as steering while streaming (echoes the send,
    /// cleared by ChatView after enqueue). Rendered as a user bubble at enqueue
    /// time, so the transcript already shows it.
    @ObservationIgnored var steerComposerText: String = ""

    /// Live badge count for the "Queued · N" chip. Engine drain decrements it
    /// via notifySteerDrained(); turn-end flush zeroes it.
    private(set) var pendingSteerCount: Int = 0

    /// Visible bubble marker so steering reads distinct from the original ask.
    /// Text-presentation glyph, never a colored pictograph (HIG: icons are SF
    /// Symbols). The model-side prefix is SteerQueue.wireMarker, not this.
    static let steerBubbleMarker = "»"

    /// Current steering session key (nil before the first session exists,
    /// guard in steerNow keeps the enqueue honest rather than keyless).
    var steerSessionKey: String? {
        inferenceSessionId
    }

    private var steerSubmissionInFlight = false

    /// Submit a mid-turn steer only after its durable transcript row exists.
    /// The session identity is captured before the first suspension so a later
    /// session switch cannot redirect this write or admit a stale queue item.
    func submitSteer(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !steerSubmissionInFlight else { return false }
        steerSubmissionInFlight = true
        defer { steerSubmissionInFlight = false }
        guard let key = steerSessionKey, let boundSessionID = sessionId else {
            presentSteerPersistenceFailure()
            return false
        }
        if steerPersistenceFailed {
            errorMessage = nil
        }
        let content = "\(Self.steerBubbleMarker) \(trimmed)"
        do {
            if let persistSteerHook {
                try await persistSteerHook(boundSessionID, "user", content)
            } else {
                guard let compressor else {
                    Self.logger.warning("Steer persistence unavailable: no session compressor")
                    presentSteerPersistenceFailure()
                    return false
                }
                try await writeMessage(
                    compressor: compressor,
                    sessionId: boundSessionID,
                    role: "user",
                    content: content
                )
            }
        } catch {
            Self.logger.warning("Failed to persist steer: \(error.localizedDescription)")
            presentSteerPersistenceFailure()
            return false
        }
        guard sessionId == boundSessionID, steerSessionKey == key else {
            Self.logger.info("Steer binding changed during durable write; not admitted")
            return false
        }
        messages.append(ChatMessage(role: "user", content: content))
        let enqueued = SteerQueue.shared.enqueue(sessionKey: key, text: trimmed)
        pendingSteerCount = SteerQueue.shared.pendingCount(sessionKey: key)
        if enqueued {
            Self.logger.info("Steer queued (session \(key)): \(trimmed.prefix(60))")
        } else {
            // The durable row remains the next-request delivery path.
            Self.logger.warning("Steer queue rejected; durable transcript will deliver it")
        }
        return true
    }

    private func presentSteerPersistenceFailure() {
        errorMessage = StringKey.steerPersistenceFailed.l
        steerPersistenceFailed = true
        modelNotReady = false
        refusedDownloadModelId = nil
    }

    /// Engine drained steers mid-loop (called from DirectInferenceClient's
    /// chunk consumer via a notification side-channel). Keep badge truthful.
    func refreshSteerBadge() {
        guard let key = steerSessionKey else {
            pendingSteerCount = 0
            return
        }
        pendingSteerCount = SteerQueue.shared.pendingCount(sessionKey: key)
    }

    /// Turn-end flush: un-drained steers return to the composer (editable,
    /// visible), never vanish. The transcript bubble remains regardless.
    func flushPendingSteersToComposer() {
        guard let key = steerSessionKey else { return }
        let leftovers = SteerQueue.shared.drain(sessionKey: key)
        pendingSteerCount = 0
        guard !leftovers.isEmpty else { return }
        let joined = leftovers.map(\.text).joined(separator: "\n")
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputText = joined
        } else {
            inputText += "\n" + joined
        }
        Self.logger.info("Steering flush: \(leftovers.count) message(s) back to composer")
    }

    /// Turn-end speech-stop seam: production binds `AudioIO.shared.stopSpeaking`
    /// (idempotent); tests override with a spy to assert "turn ends ⇒ TTS stops", no AVFoundation.
    internal var turnEndVoiceStopHook: @MainActor () -> Void = { AudioIO.shared.stopSpeaking() }

    /// Turn-end approval-closure seam (codex `Abort → TurnAborted` semantics: a stop denies
    /// every pending decision and clears). Production default is a no-op; the real clear runs
    /// through `clearApprovalSession()` below; tests spy "stop/resend/switch/reload ⇒ approval
    /// loop closed", no broker.
    internal var turnEndApprovalClosureHook: @MainActor () -> Void = {}

    var messages: [ChatMessage] = []
    var responseText: String = ""
    /// Display version. Strips <thinking> tags so the live streaming preview
    /// doesn't render raw reasoning markup. Raw responseText kept for completion-time structured parsing.
    /// Live-preview text: thinking markup + fake tool-plan array removed.
    /// Wire parity with the OpenAI path (which runs `removeToolCallArrays` via
    /// OutputSanitizer). Single implementation, unit-testable.
    internal nonisolated static func displayText(from raw: String) -> String {
        OutputSanitizer.removeToolCallArrays(stripThinkingTags(from: raw))
    }

    /// Map a raw engine error string to a consumer-facing, localized phrase.
    ///
    /// "Breathe" principle: the error banner should read like a person explaining
    /// what happened, not a stack trace. Known engine failure modes are mapped
    /// to their localized counterparts; unknown strings are returned as-is so we
    /// don't swallow potentially diagnostic detail.
    internal nonisolated static func consumerFacingError(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("Model not loaded") || trimmed.hasPrefix("MLX model handle not loaded")
        {
            return StringKey.modelLoadError.l
        }
        if trimmed == "Engine busy" || trimmed.hasPrefix("Engine busy") {
            return StringKey.errorEngineBusy.l
        }
        if trimmed.contains("Detokenization failed") {
            return StringKey.generationFailed.l
        }
        // Fallback. Leave the raw string so diagnostics aren't swallowed.
        return raw
    }

    /// Which banner an engine refusal earns, and whether it gains the "Go to Models" step.
    ///
    /// One home for the mapping, with the locale a parameter so both faces are decidable with no
    /// engine and no Metal (`ChatFailureFaceTests`). The two load faces must not share a sentence:
    /// `.modelNotFound` is a dead end whose only exit is a download, while `.modelLoading` is a
    /// wait the engine has already measured. "download one" is false advice while the weights are
    /// landing, and "Generation failed" sends the user to retry a request that cannot yet answer.
    internal nonisolated static func failureFace(
        for error: Error, locale: OCALocale = .userSelected()
    ) -> (message: String, offersModels: Bool) {
        if let appError = error as? AppError {
            switch appError {
            case .modelNotFound:
                return (StringKey.modelNotReadyTitle.localized(for: locale), true)
            case .modelLoading:
                return (StringKey.modelLoadingTitle.localized(for: locale), true)
            case .modelUnsupported:
                // Final, not a wait: the exit is the Models page (pick another, delete this),
                // never Retry — the same refusal repeats identically.
                return (StringKey.modelUnsupportedTitle.localized(for: locale), true)
            default:
                break
            }
        }
        return (StringKey.generationFailed.localized(for: locale), false)
    }

    /// The banner a failed turn leaves on screen. The catch site's whole job, split out so the
    /// state a user actually reads is reachable from a test. The streaming preview goes with the
    /// failure: a half-streamed answer that never completed is not a reply (see the catch in
    /// `chat`).
    func presentFailure(_ error: Error) {
        let face = Self.failureFace(for: error)
        errorMessage = face.message
        modelNotReady = face.offersModels
        // A new failure face replaces the download refusal: the banner shows one act, and
        // a stale Download target beside an engine error would offer a transfer the error
        // never asked for (the same stale-flag class `resetForTesting` names).
        refusedDownloadModelId = nil
        responseText = ""
        currentCancellation = nil
    }

    /// The banner a refused turn leaves: the model the turn named is not on this Mac, and
    /// the turn will not begin an unconfirmed download to get it (P12: a stranger's
    /// download is a confirmed act). The banner's Download act IS that confirmation, and
    /// it runs through the same tracked-load seam the first-run flow uses, so the progress
    /// face and Stop stay on the Models page where they already live.
    func presentModelNotDownloaded(modelId: String, locale: OCALocale = .userSelected()) {
        errorMessage = String(
            format: StringKey.modelNotDownloadedTitle.localized(for: locale), modelId)
        refusedDownloadModelId = modelId
        // One banner, one act: the Download step replaces the "Go to Models" step.
        modelNotReady = false
    }

    /// Test seam for the readiness fact (the FirstRunDriver pattern): production reads
    /// ModelManager; tests inject, so every boundary arm runs with no engine, no disk.
    var isModelReadyForTurn: (String) -> Bool = { ModelManager.shared.isReadyWithoutDownload($0) }

    /// The gate every GUI turn boundary runs before it starts a turn: refuse a model that
    /// is neither resident nor on disk, because starting it would begin an unconfirmed
    /// download. Returns true when the turn was refused — the caller stops there: nothing
    /// is persisted, nothing is truncated, and a boundary that owns a composer leaves the
    /// input untouched (the send site gates before it clears the field).
    @discardableResult
    func refuseTurnIfModelNotDownloaded(_ modelId: String) -> Bool {
        guard !isModelReadyForTurn(modelId) else { return false }
        presentModelNotDownloaded(modelId: modelId)
        return true
    }

    /// Test seam for the artifact fact (the ``isModelReadyForTurn`` pattern): production
    /// reads the wire's one home through ``ModelManager/isEmbedderModel(_:)``; tests
    /// inject, so every boundary arm runs with no engine and no disk.
    var isEmbedderModelForTurn: (String) -> Bool = { ModelManager.isEmbedderModel($0) }

    /// The banner a non-generating refusal leaves: the model is on this Mac but has no
    /// generation head — an embedding model loads and then answers nothing (live-observed
    /// 10-06: 90 s no-return behind a chat spinner). One banner, no Download act: the
    /// model is already here, and the way out is a chat model, not a transfer.
    func presentModelIsEmbedder(modelId: String, locale: OCALocale = .userSelected()) {
        errorMessage = String(
            format: StringKey.modelIsEmbedderTitle.localized(for: locale), modelId)
        // A stale Download target from an earlier refusal must not ride this banner:
        // the same stale-flag class `presentFailure` and `resetForTesting` name.
        refusedDownloadModelId = nil
        modelNotReady = false
    }

    /// The generation-capability half of the turn gate: refuse a model that is on this Mac
    /// but cannot take the turn — a known non-generating artifact (an embedding model).
    /// Runs BEFORE the download-refusal gate at every boundary, because for a model that
    /// is also absent the honest face is "this can never chat", not "download it". The
    /// picker keeps artifacts off its own list
    /// (``ModelManager/chatSelectableIds(_:)'`); this gate is the backstop for the routes
    /// the picker does not cover — the default-model fallback, a rerun of a turn that named
    /// an artifact, a stale selection.
    @discardableResult
    func refuseTurnIfModelIsEmbedder(_ modelId: String) -> Bool {
        // The seam's polarity is the artifact fact itself (true = an embedder), the
        // inverse of the readiness seam above — the guard reads with it, not against it.
        guard isEmbedderModelForTurn(modelId) else { return false }
        presentModelIsEmbedder(modelId: modelId)
        return true
    }

    var responseTextDisplay: String {
        Self.displayText(from: responseText)
    }
    /// Live reasoning text being accumulated during streaming.
    /// Updated incrementally when </thinking> blocks close mid-stream,
    /// so the UI can render reasoning progressively instead of after completion.
    var currentReasoningText: String = ""
    var errorMessage: String? {
        didSet {
            steerPersistenceFailed = false
        }
    }
    /// Composer-admission failures retry through the composer, not retryLastMessage.
    var steerPersistenceFailed = false
    /// True when the way out of the last failure is the Models page: a missing model
    /// (AppError.modelNotFound. Route to download) or one still loading (AppError.modelLoading,
    /// route to the bar that already reads `OcoreaiDownloadProgress`). The banner then gains the
    /// "Go to Models" step instead of only Retry/Dismiss.
    var modelNotReady: Bool = false
    /// The model a refused turn named (P12: the turn would have begun an unconfirmed
    /// download). Non-nil only beside the refusal banner, which renders its Download act
    /// from it; every event that replaces the banner clears it, so a stale target never
    /// rides a later error (the class `resetForTesting`'s `modelNotReady` comment names).
    var refusedDownloadModelId: String?
    var loading: Bool = false
    /// Live streaming throughput. Estimated tokens/second. Updated per chunk.
    var currentTokPerSec: Double?
    /// Live streaming prompt-phase throughput (tokens/second). Available at completion.
    var currentPromptTokPerSec: Double?
    /// Live streaming time-to-first-token (ms). Set on first chunk.
    var currentTTFTMs: Double?
    /// Reasoning tokens consumed. Surfaced from .done(reasoningTokenCount:).
    /// Nil for non-reasoning models. Set only at stream completion.
    var currentReasoningTokenCount: Int?
    /// MTP speculative decoding telemetry. Populated at stream completion.
    var currentMTPDraftProposed: Int?
    var currentMTPDraftAccepted: Int?
    /// Session context watermark. Tokens the current session's prompt holds
    /// (effective, post-compaction) and the model's window size. Bridged from
    /// the shared `ContextStatusStore` seam at turn end. The SAME source the
    /// `get_context_remaining` tool reads, so the UI and the model see one
    /// number. `nil` window = model has no configured cap (codex `unknown`
    /// path. Never fabricate a budget in UI).
    var contextUsedTokens: Int?
    var contextWindowLimit: Int?
    /// Remaining context tokens for the current session, `nil` when the model
    /// has no configured window (codex `unknown` path: report nothing rather
    /// than a fabricated budget). Computed through the codex-aligned pure
    /// function so the UI and the `get_context_remaining` tool stay on one
    /// definition (used may exceed limit → clamp 0, never negative).
    var contextRemainingTokens: Int? {
        guard let used = contextUsedTokens, let limit = contextWindowLimit else { return nil }
        return ContextRemaining.tokensRemaining(limit: limit, used: used)
    }

    /// Current inference phase for UI progress display.
    /// Drives contextual progress labels instead of a generic spinner.
    var inferencePhase: InferencePhase?
    /// P0: Compute channel used for the current streaming response.
    /// Drives the channel badge (GPU / ANE / CPU pill) in ChatView.
    var currentComputeChannel: ComputeChannel?

    /// Human-readable label for the current inference phase.
    /// Computed from inferencePhase for convenience.
    var phaseLabel: String? {
        switch inferencePhase {
        case .preparing:
            return StringKey.phasePreparing.l
        case .prefilling(let processed, let total):
            if let total, total > 0 {
                let pct = Int(Double(processed) / Double(total) * 100)
                return String(format: StringKey.phasePrefillingProgress.l, processed, total, pct)
            }
            return String(format: StringKey.phasePrefilling.l, processed)
        case .generating:
            return StringKey.phaseGenerating.l
        case .toolExecuting(let name):
            return String(format: StringKey.phaseToolExecuting.l, name)
        case .none:
            return nil
        }
    }

    // Single source of truth, no separate health polling task
    var connected: Bool {
        OcoreaiEngine.shared.engineReady
    }

    /// Strip reasoning blocks from the given text.
    ///
    /// DELEGATES to `OutputSanitizer.stripThinking`. The wire-path
    /// sanitizer is the single source of truth for ALL thinking markup
    /// (gemma spans, ` think/think`, ` thinking/thinking`, Qwen3
    /// `|begin_of_thought|>` with `|end_of_thought|>` OR `|eot_id|>`).
    /// The previous inline `stripTagFamily` implementation carried only a
    /// SUBSET of families (no gemma spans, and it cut the ENTIRE response
    /// Including the final answer. Whenever a `|begin_of_thought|>`
    /// family opened without the `|end_of_thought|>` closer it knew).
    private nonisolated static func stripThinkingTags(from text: String) -> String {
        OutputSanitizer.stripThinking(text)
    }

    // NOTE: the previous inline `stripTagFamily` + `regexEscape` pair is
    // gone. Span strip/extract now delegates to `OutputSanitizer`
    // (`stripThinking` / `splitThoughts`), the wire-path single source of
    // truth. The regex-escape double-backslash corruption that forced every
    // input through the incomplete-open tail cut is structurally no longer
    // possible (string scans, no pattern construction).

    /// Extract reasoning text from thought tags and remaining text.
    /// DELEGATES to `OutputSanitizer.splitThoughts`. Every family,
    /// including gemma spans (previously the UI fallback only knew
    /// ` think/think` + ` thinking/thinking`, and its unescaped `|` in the
    /// Qwen legacy pattern matched wrong spans).
    private nonisolated static func splitThinkingTags(from text: String) -> (
        reasoning: String?, remaining: String
    ) {
        let split = OutputSanitizer.splitThoughts(text)
        return (split.thinking, split.prose)
    }

    // MARK: - Persistence state

    /// SQLite-backed session ID for the current conversation.
    /// nil means no session yet (will be created on first chat).
    /// The session this transcript is bound to. Read by the restore/selection
    /// sites to tell a stale binding from the session the user asked for.
    private(set) var sessionId: Int64?

    /// Stable UUID string passed to InferenceRequest.sessionId. Persists across the
    /// chat() calls of one conversation, so the per-session keys that must survive a turn
    /// (the discovered tool surface, the pooled session) stay one key.
    private var inferenceSessionId: String?

    /// Current model for session scoping.
    /// The model the bound transcript was written with. The picker must seed
    /// from this, not a list default: a mismatch makes the next model-change
    /// create a fresh session and fork the open conversation.
    private(set) var activeModelId: String?
    /// Advances on every explicit transcript/model binding commit, including a rejected switch.
    private(set) var sessionBindingRevision = 0

    /// Test seam for the durable store. Production reads the engine's active compressor.
    internal var sessionCompressorProvider: @MainActor () -> SessionCompressor? = {
        OcoreaiEngine.shared.activeSessionCompressor
    }

    /// SessionCompressor accessor. Nil when engine not booted.
    private var compressor: SessionCompressor? {
        sessionCompressorProvider()
    }

    // MARK: - Cancellation (P0-3: mid-stream interrupt)

    /// Cancellation token for the active inference stream.
    /// When non-nil, a stream is in progress and can be cancelled.
    private var currentCancellation: InferenceCancellation?

    /// Idempotency barrier, `cancelInference()` appends the interrupted message
    /// and clears it; the stream tail check must NOT append again.
    /// internal (not private) so @testable import can reset it for test isolation.
    internal var _cancelledByUI = false

    // MARK: - Message filtering (exposed for test coverage)

    /// The terminal-word rule, one home: a turn's parts speak for themselves
    /// when they carry text or a budget terminus; anything else gets the
    /// empty-turn word. A tool card names an intent, not an outcome — a call
    /// the user denied (or any recovery that ends without an answer) leaves
    /// the card as the last part, and that silence must not read as finished.
    internal nonisolated static func appendingEmptyTurnWordIfNeeded(
        _ parts: [TranscriptPart]
    ) -> [TranscriptPart] {
        var parts = parts
        let hasAnswerBody = parts.contains { part in
            if case .text = part { return true }
            return false
        }
        let namesBudgetTerminus = parts.contains { part in
            if case .truncatedByBudget = part { return true }
            return false
        }
        if !hasAnswerBody && !namesBudgetTerminus {
            parts.append(.emptyTurn)
        }
        return parts
    }

    /// An assistant turn earns a stored row when the user saw anything in it:
    /// text, tool cards, thinking, or the empty-turn word. A turn whose only
    /// evidence is cards or a badge used to store nothing and vanish on reload;
    /// the record is what makes the terminal state honest after a re-open.
    /// internal (not private) so @testable import can exercise the real predicate.
    internal nonisolated static func assistantTurnIsPersistable(
        cleanedText: String,
        toolCallCount: Int,
        hasReasoning: Bool,
        hasEmptyTurnWord: Bool
    ) -> Bool {
        !cleanedText.trimmingCharacters(in: .whitespaces).isEmpty
            || toolCallCount > 0
            || hasReasoning
            || hasEmptyTurnWord
    }

    /// Filter out system messages and interrupted assistant messages.
    /// Same predicate used by `chat()` before sending to inference engine.
    /// internal (not private) so @testable import can exercise the real predicate.
    internal func cleanMessages(_ msgs: [ChatMessage]) -> [ChatMessage] {
        msgs.filter {
            $0.role != "system"
                && !($0.role == "assistant" && $0.interrupted)
        }
    }

    /// Cancel the current inference stream immediately.
    /// Safe to call multiple times and when no stream is active.
    func cancelInference() {
        guard !_cancelledByUI else { return }  // idempotent — prevents double-appended interrupted messages
        _cancelledByUI = true
        currentCancellation?.cancel()
        currentCancellation = nil
        // Turn-end TTS stop (openclaw d6afb1109a9 shape: "cancel narration requests when
        // their turn ends"). All six stop/reset/switch/reload/resend paths funnel through
        // here; pre-fix they cancelled the inference stream and never stopSpeak, so the
        // voice layer read the whole reply aloud. @MainActor synchronous; production binds
        // AudioIO.shared.stopSpeaking (idempotent), tests inject a spy, no AVFoundation.
        // Approval closure: a stop ends the turn ⇒ every pending decision is denied and
        // cleared (codex `Abort`). Absent broker, `clearApprovalSession()` stays silent; the
        // async clear inside a `Task` never blocks the synchronous path. Tests spy call
        // counts (same TTS-seam precedent).
        turnEndApprovalClosureHook()
        Task { [weak self] in
            await self?.clearApprovalSession()
        }
        turnEndVoiceStopHook()
        loading = false

        // P0-3 UX: Preserve the partial response instead of instantly blanking the screen.
        // The user can still see what was generated before interruption.
        // Same visible-text guard as the stream-cancel persist path: reasoning-only
        // or tool-only streams have nothing a bubble can honestly say.
        let visibleSoFar = Self.displayText(from: responseText)
        if !visibleSoFar.isEmpty {
            let interruptedContent =
                visibleSoFar + "\n\n...[" + StringKey.interruptedLabel.l + "]"
            messages.append(
                ChatMessage(role: "assistant", content: interruptedContent, interrupted: true))
            // The partial answer the user is looking at belongs to the record, same as
            // the stream-cancel path persists: without this the P0-3 promise ("preserve
            // the partial response") dies at re-open. The session handle is captured
            // synchronously — a stop must not await I/O, and a session switch landing
            // before the write must not retarget it.
            if let compressor, let sid = sessionId {
                let tokenCount = TokenEstimate.promptTokens(interruptedContent)
                Task {
                    do {
                        _ = try await compressor.addMessage(
                            sessionId: sid, role: "assistant", content: interruptedContent,
                            tokenCount: tokenCount, interrupted: true)
                    } catch {
                        // Non-fatal: the bubble lives in memory either way.
                        Self.logger.warning(
                            "Failed to persist interrupted message: \(error.localizedDescription)")
                    }
                }
            }
            responseText = ""
        }
    }

    // MARK: - P7: Resend / Regenerate

    /// Model a rerun should use: the current selection, else the pool default.
    private func rerunModelId() -> String {
        let modelID = activeModelId ?? ""
        return modelID.isEmpty
            ? OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId ?? "" : modelID
    }

    /// Drop the tail of the live transcript and mirror the same removal to
    /// SQLite; return the data URLs the anchor message carried.
    ///
    /// includingMessage: false keeps the anchor (Regenerate semantics. Rerun the
    /// same instruction); true removes it too (Edit-and-Resend. The old wording
    /// must not survive, because chat() re-appends the corrected text).
    ///
    /// Before this helper, truncation touched memory only. Inference reads memory,
    /// so the rerun behaved correctly at the time, and the abandoned turn came
    /// back on the next session open, because SQLite still had it. Mirroring is
    /// what makes "I fixed the instruction and reran" durable.
    ///
    /// A SQLite miss never blocks the rerun: the UI would otherwise freeze behind
    /// a storage error while the in-memory answer is perfectly re-runnable, so the
    /// failure is logged with the count that failed to drop, not swallowed.
    @discardableResult
    private func truncateTranscript(
        from index: Int, includingMessage: Bool
    ) async -> [String] {
        let keep = includingMessage ? index : index + 1
        let drop = max(0, messages.count - keep)
        let images = (0 ..< messages.count).contains(index) ? messages[index].imageURLs : []
        if keep < messages.count {
            messages.removeSubrange(keep ..< messages.endIndex)
        }
        if TranscriptEdit.shouldMirrorToStore(sessionId: sessionId, dropCount: drop),
            let compressor, let sid = sessionId
        {
            do {
                let dropped = try await compressor.dropTranscriptTail(sessionId: sid, count: drop)
                if dropped < drop {
                    Self.logger.warning(
                        "Transcript mirror short: dropped \(dropped) of \(drop) (fewer persisted rows than transcript items)"
                    )
                }
            } catch {
                Self.logger.warning(
                    "Transcript mirror failed (\(error.localizedDescription)) — rerun proceeds in memory"
                )
            }
        }
        return images
    }

    /// Resend from a given user message. Truncates everything after it and
    /// re-infers with the same text, the same attachments, and the same model.
    func resendFromMessage(with uuid: UUID) {
        // Cancel any in-flight stream
        cancelInference()

        guard let idx = messages.firstIndex(where: { $0.id == uuid && $0.role == "user" }) else {
            return
        }
        let userMsg = messages[idx]
        let modelID = rerunModelId()
        // The gates run before the truncation below: a refused turn drops nothing.
        if refuseTurnIfModelIsEmbedder(modelID) { return }
        if refuseTurnIfModelNotDownloaded(modelID) { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let images = await self.truncateTranscript(from: idx, includingMessage: false)
            await self.chat(
                userMsg.content, model: modelID,
                attachments: images.map { AttachedImage(dataURL: $0) })
        }
    }

    // MARK: - P7b: Edit-and-Resend

    /// Open a user message for in-place editing. Assistant messages are never
    /// editable. The model's words are not the user's to rewrite. Takes
    /// (id, text) rather than a `ChatMessage` so the row view, which renders a
    /// `ChatBubbleMessage`, drives the same entry point as any other caller.
    func beginEdit(id: UUID, text: String) {
        guard messages.first(where: { $0.id == id })?.role == "user" else { return }
        editingMessageID = id
        editingText = text
    }

    /// Close the inline editor without touching the transcript.
    func cancelEdit() {
        editingMessageID = nil
        editingText = ""
    }

    /// Commit the inline edit: drop the abandoned branch (memory + SQLite) and
    /// rerun with the corrected instruction, original attachments included.
    ///
    /// The rules live in the pure TranscriptEdit.plan so they are asserted by
    /// exact value rather than by reading this method: an unknown or non-user
    /// target closes the editor silently (nothing was destroyed), and an empty
    /// edit reports why nothing happened instead of firing a blank turn.
    func commitEdit(of uuid: UUID) async {
        let plan: TranscriptEdit.Plan
        switch TranscriptEdit.plan(
            roles: messages.map(\.role),
            editing: messages.firstIndex(where: { $0.id == uuid }),
            rawText: editingText
        ) {
        case .failure(.emptyText):
            errorMessage = StringKey.editNothingToSend.l
            refusedDownloadModelId = nil
            return
        case .failure(.notFound), .failure(.notUser):
            cancelEdit()
            return
        case .success(let resolved):
            plan = resolved
        }
        // The gates run before the truncation and the editor close: a refused turn
        // drops nothing, and the user's correction stays in the open editor.
        let modelID = rerunModelId()
        if refuseTurnIfModelIsEmbedder(modelID) { return }
        if refuseTurnIfModelNotDownloaded(modelID) { return }
        errorMessage = nil

        cancelInference()
        let images =
            (0 ..< messages.count).contains(plan.index)
            ? messages[plan.index].imageURLs : []
        cancelEdit()
        _ = await truncateTranscript(from: plan.index, includingMessage: true)
        await chat(
            plan.newText, model: modelID,
            attachments: images.map { AttachedImage(dataURL: $0) })
    }

    // MARK: - Model lifecycle (P0-2: hot-switch)

    /// Called when the user switches the model selector.
    /// Unloads the old model from EnginePool to free GPU memory.
    ///
    /// The active model-switch task. Tests read it to await a suspended operation.
    private(set) var pendingUnloadTask: Task<Void, Never>?
    private var pendingModelSwitchID: String?

    /// Monotonic version counter. Increments on every model switch.
    /// Stale tasks observe this counter and abort when the version changed.
    private var modelSwitchVersion: Int = 0

    /// Engine seams for model switching. Tests inject suspended closures to
    /// drive stale-task ordering without a GPU or database.
    var unloadModelForModelSwitch: @MainActor (String) async -> Bool = { modelId in
        guard let pool = OcoreaiEngine.shared.activeEnginePool else { return false }
        return await pool.unloadModel(modelId)
    }
    var createSessionForModelSwitch:
        @MainActor (
            SessionCompressor?, Int64?, String
        ) async throws -> Int64? = { compressor, sourceSessionID, modelId in
            guard let compressor else { return nil }
            if let sourceSessionID {
                return try await compressor.forkSession(from: sourceSessionID, modelId: modelId)
            }
            return try await compressor.createSession(modelId: modelId)
        }
    /// Refresh only the list; restoring a selection here could rebind a newer chat.
    var refreshSessionsForModelSwitch: @MainActor () async -> Void = {
        await SessionManager.shared.load(restoreSelection: false)
    }
    /// Synchronous commit seam after the model-switch version check.
    var activateSessionForModelSwitch: @MainActor (Int64) -> Void = { sessionID in
        SessionWorkspace.clear()
        SessionManager.shared.adoptActiveSession(sessionID)
    }

    private func invalidateModelSwitch() {
        modelSwitchVersion += 1
        pendingUnloadTask?.cancel()
        pendingUnloadTask = nil
        pendingModelSwitchID = nil
        loading = false
    }

    /// Resolve an explicit picker choice. Active-model reselection is forwarded so
    /// `onModelChanged` can cancel a pending switch back to the current model.
    func selectModel(_ model: String, defaultModelID: String) {
        let targetModel = model.isEmpty ? defaultModelID : model
        guard !targetModel.isEmpty else { return }
        onModelChanged(newModelId: targetModel)
    }

    func onModelChanged(newModelId: String) {
        if newModelId == pendingModelSwitchID { return }
        if newModelId == activeModelId && pendingUnloadTask == nil { return }

        invalidateModelSwitch()
        // Cancel any in-flight inference before switching
        cancelInference()

        let targetVersion = modelSwitchVersion
        guard let oldModel = activeModelId, oldModel != newModelId else { return }
        let sourceSessionID = sessionId
        let sessionStore = compressor

        loading = true
        pendingModelSwitchID = newModelId
        let task = Task { @MainActor in
            defer {
                if targetVersion == modelSwitchVersion {
                    pendingUnloadTask = nil
                    pendingModelSwitchID = nil
                    loading = false
                }
            }
            guard !Task.isCancelled, targetVersion == modelSwitchVersion else { return }
            _ = await unloadModelForModelSwitch(oldModel)
            guard !Task.isCancelled, targetVersion == modelSwitchVersion else { return }

            var createdSessionID: Int64?
            do {
                createdSessionID = try await createSessionForModelSwitch(
                    sessionStore, sourceSessionID, newModelId)
            } catch {
                Self.logger.warning(
                    "Model switch: failed to create session: \(error.localizedDescription)")
                if targetVersion == modelSwitchVersion {
                    errorMessage = StringKey.modelSwitchFailed.l
                    sessionBindingRevision += 1
                }
                return
            }
            guard !Task.isCancelled, targetVersion == modelSwitchVersion else { return }
            if sessionStore != nil && createdSessionID == nil {
                errorMessage = StringKey.modelSwitchFailed.l
                sessionBindingRevision += 1
                return
            }

            if let createdSessionID {
                // Refresh only the list. The binding commit below is synchronous, so
                // a stale refresh cannot reload a transcript over a newer selection.
                await refreshSessionsForModelSwitch()
                guard !Task.isCancelled, targetVersion == modelSwitchVersion else { return }
                sessionId = createdSessionID
                activateSessionForModelSwitch(createdSessionID)
            }

            activeModelId = newModelId
            inferenceSessionId = "chat-\(UUID().uuidString.prefix(8))"
            // Clear only the streaming response text. Preserve messages.
            responseText = ""
            currentReasoningText = ""
            sessionBindingRevision += 1
        }
        pendingUnloadTask = task
    }

    // MARK: - Undo support

    /// Snapshot capture before destructive operations (max one level).
    private var undoSnapshot: [ChatMessage]?
    private var undoResponseText: String?
    /// Undo snapshot: error message text
    private var undoErrorMessage: String?
    /// Undo snapshot: session state
    private var undoSessionId: Int64?
    private var undoActiveModelId: String?

    /// Returns true if there is an undoable action available.
    var hasUndo: Bool {
        undoSnapshot != nil
    }

    private func clearUndo() {
        undoSnapshot = nil
        undoResponseText = nil
        undoErrorMessage = nil
        undoSessionId = nil
        undoActiveModelId = nil
        AppState.shared.undoAction = nil
    }

    // MARK: - Lifecycle

    /// Start session: load historical messages from SQLite for the last-used session.
    func start() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await loadHistory()
        }
    }

    /// Stop streaming inference and cancel in-flight work.
    /// Called from ChatView.onDisappear to clean up resources on tab switch.
    func stop() {
        cancelInference()
    }

    /// Reload messages from SQLite for the given session.
    /// Called when the user switches sessions in the Session tab.
    func reloadSession(for session: SessionModel) async {
        invalidateModelSwitch()
        cancelInference()
        loading = true
        messages = []
        responseText = ""
        errorMessage = nil
        // An open inline editor points at a message of the PREVIOUS session,
        // keeping it would let ⌘↵ resend stale text into the newly opened chat.
        cancelEdit()
        if let compressor {
            do {
                bindTranscript(to: session)
                // Session-scoped workspace activation: bind the pointer to this
                // session's worktree directory, or clear it when the session has
                // none so `exec_command` / file tools / the system prompt all
                // land on the right cwd (a single shared pointer must never
                // bleed across sessions).
                SessionWorkspace.setDirectory(session.workspaceDirectory)
                let hotWindowLimit = compressor.hotWindow
                let dbMessages = try await compressor.getMessages(
                    session.id, limit: hotWindowLimit, offset: 0)
                let chronMessages = dbMessages.reversed().map { fromMessageModel($0) }
                messages = chronMessages
                inferenceSessionId = "chat-\(UUID().uuidString.prefix(8))"
                // Recover slice 1: session switch/reload → restore that session's task-state snapshot (empty = clear the panel)
                if let sid = sessionId {
                    await PlanTaskStore.shared.rehydrate(sessionID: sid)
                }
            } catch {
                Self.logger.warning(
                    "Failed to load session \(session.id): \(error.localizedDescription)")
            }
        }
        loading = false
    }

    /// Bind session identity and model atomically. The revision is the view's
    /// signal that a new transcript was explicitly loaded, even for equal models.
    internal func bindTranscript(to session: SessionModel) {
        sessionId = session.id
        activeModelId = session.modelId
        sessionBindingRevision += 1
    }

    // MARK: - Persistence

    /// Load messages from SQLite for the current session (if any).
    /// Idempotent. Skips if messages already present (singleton survived view recreation).
    private func loadHistory() async {
        // Skip reload if messages already in memory
        guard messages.isEmpty else { return }
        guard let compressor, let sid = sessionId else { return }
        do {
            // cap at hotWindow to prevent loading entire session into UI memory
            let hotWindowLimit = compressor.hotWindow
            let dbMessages = try await compressor.getMessages(sid, limit: hotWindowLimit, offset: 0)
            // Messages come in reverse chronological order from DB. Reverse for display
            let chronMessages = dbMessages.reversed().map { fromMessageModel($0) }
            messages = chronMessages
        } catch {
            // Non-fatal: fall back to empty in-memory state
            Self.logger.warning("Failed to load chat history: \(error.localizedDescription)")
        }
    }

    /// Create or reuse a persistent session for the given model.
    /// Reuses existing session if the model hasn't changed.
    private func ensureSession(for modelId: String) async {
        guard let compressor else { return }
        if sessionId != nil, activeModelId == modelId {
            return  // Session already exists for this model
        }
        do {
            // Clean up old session model association before creating new one
            activeModelId = modelId
            sessionId = try await compressor.createSession(modelId: modelId)
            // Blank session carries no worktree binding. Drop the previous
            // session's pointer so exec/file tools don't leak into it.
            SessionWorkspace.clear()
            // The ledger follows the chat the user is now in (resume lands here).
            if let sid = sessionId { SessionManager.shared.adoptActiveSession(sid) }
            // Project container: a chat started while a project is open runs
            // IN that folder (DB binding + live pointer. The verified
            // ExecTools.effectiveCwd / FileTools.resolve chain).
            if let sid = sessionId, let project = ProjectStore.shared.selectedProject,
                project.allowCoding, let folder = project.folderPath
            {
                await ProjectStore.shared.addSession(sid, to: project)
                SessionWorkspace.setDirectory(folder)
            }
            // A stable inference session UUID that persists across multiple chat()
            // calls: the surfaces keyed by it are per-conversation, not per-turn.
            inferenceSessionId = "chat-\(UUID().uuidString.prefix(8))"
            // Recover slice 1: new session activated → hydrate its task state (empty session = clear the panel)
            if let sid = sessionId {
                await PlanTaskStore.shared.rehydrate(sessionID: sid)
            }
        } catch {
            // Non-fatal: continue with in-memory mode
            Self.logger.warning("Failed to create session: \(error.localizedDescription)")
        }
    }

    private func writeMessage(
        compressor: SessionCompressor,
        sessionId: Int64,
        role: String,
        content: String,
        toolCalls: [ToolCallRecord]? = nil,
        reasoning: String? = nil,
        truncated: Bool = false,
        interrupted: Bool = false
    ) async throws {
        _ = try await compressor.addMessage(
            sessionId: sessionId,
            role: role,
            content: content,
            tokenCount: TokenEstimate.promptTokens(content),
            toolCalls: toolCalls,
            reasoning: reasoning,
            truncated: truncated,
            interrupted: interrupted
        )
    }

    /// Persist a single message to SQLite.
    /// - Parameter parts: Optional structured parts. Reasoning text and tool call records
    ///   are stored alongside the flat content for faithful round-trip persistence.
    private func persistMessage(
        role: String,
        content: String,
        toolCalls: [ToolCallRecord]? = nil,
        reasoning: String? = nil,
        truncated: Bool = false,
        interrupted: Bool = false
    ) async {
        guard let compressor, let sid = sessionId else { return }
        do {
            try await writeMessage(
                compressor: compressor,
                sessionId: sid,
                role: role,
                content: content,
                toolCalls: toolCalls,
                reasoning: reasoning,
                truncated: truncated,
                interrupted: interrupted
            )
        } catch {
            // Non-fatal: message still exists in memory
            Self.logger.warning("Failed to persist \(role) message: \(error.localizedDescription)")
        }
    }

    /// Parse a tool call's raw argument JSON into a flat `[String: String]`
    /// (the shape `ToolCallPart.arguments` + `ToolCallRecord.arguments` store).
    /// Codex `#46710` parity: values are surfaced, not dropped.
    ///
    /// - JSON object → each key's VALUE converted to a string scalar:
    ///   strings pass through, numbers/bools render with their JSON
    ///   representation, nested objects/arrays stay as their compact JSON.
    /// - Anything else (array at top level, scalar, malformed, empty) →
    ///   `[rawJSON: <original>]` so the information is NEVER silently lost
    ///   while the flat-map shape is preserved. An empty/nil input stays `[:]`.
    ///
    /// Internal (not private) so `@testable` tests can pin the parsing
    /// semantics exactly without standing up a real tool call.
    internal nonisolated static func parseToolArguments(_ rawJSON: String?) -> [String: String] {
        guard let rawJSON else { return [:] }
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let data = trimmed.data(using: .utf8),
            let top = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            return [:]
        }

        func valueToString(_ v: Any?) -> String {
            switch v {
            case let s as String:
                return s
            case let n as NSNumber:
                // NSNumber covers Int/Double/Bool. Use its JSON-like form.
                if CFEqual(n, kCFBooleanTrue) {
                    return "true"
                }
                if CFEqual(n, kCFBooleanFalse) {
                    return "false"
                }
                return n.stringValue
            default:
                // Nested object/array → compact JSON so structure survives.
                // `v` here is `Any?` (the switch default); `as Any` boxes it explicitly
                // for `withJSONObject(_:)`. Behavior is identical to the prior implicit coercion.
                if let serialized = try? JSONSerialization.data(
                    withJSONObject: v as Any, options: [.fragmentsAllowed])
                {
                    if let text = String(data: serialized, encoding: .utf8) {
                        return text
                    }
                }
                return String(describing: v)
            }
        }

        if let obj = top as? [String: Any] {
            var result = [String: String]()
            for (key, value) in obj {
                result[key] = valueToString(value)
            }
            return result
        }

        // Top-level array / scalar / unexpected shape: keep the RAW text intact
        // under a reserved key rather than dropping it.
        let rawText: String
        if let serialized = try? JSONSerialization.data(
            withJSONObject: top, options: [.fragmentsAllowed])
        {
            rawText = String(data: serialized, encoding: .utf8) ?? trimmed
        } else {
            rawText = trimmed
        }
        return ["rawJSON": rawText]
    }

    /// Convert DB MessageModel to our ChatMessage.
    // internal (not private) so the parts-rebuild contract (reasoning → text →
    // toolCall order, codex `#46711` parity) is directly unit-testable without
    // a live DB.
    nonisolated func fromMessageModel(_ mm: MessageModel) -> ChatMessage {
        // SQLite round-trip: rebuild the structured tool-call parts from the
        // persisted records so a re-opened session renders the same tool badges
        // (name + real result + measured ms) that the live stream showed,
        // NOT just a flat content string with the badges silently dropped.
        //
        // Codex `#46711` parity: the persisted `reasoning` column is restored
        // as a `.reasoning` part at the TOP of the parts list (matching the
        // live order: reasoning → text → tool calls), and a restored assistant
        // message with ONLY reasoning (no tool calls) still gets its parts
        // rebuilt so the thinking survives the round-trip instead of being
        // flattened into the plain text bubble.
        let hasToolCalls = (mm.toolCalls?.isEmpty == false)
        let hasReasoning = (mm.reasoning?.isEmpty == false)
        // A stored row carrying nothing is the record of an empty turn: it
        // re-opens with the terminal word the live stream showed, not a blank
        // bubble. The row is emptiness itself, so no column names it.
        let isEmptyRow =
            mm.content.trimmingCharacters(in: .whitespaces).isEmpty
            && !hasToolCalls && !hasReasoning && !mm.truncated
        if mm.role == "assistant", hasToolCalls || hasReasoning || mm.truncated || isEmptyRow {
            var parts: [TranscriptPart] = []
            // Reasoning first (live-stream order: thinking precedes the text
            // and the tool cards it produced).
            if let reasoningText = mm.reasoning, !reasoningText.isEmpty {
                parts.append(.reasoning(reasoningText))
            }
            // Keep the persisted assistant text (the model's narration) next
            // so the restored message renders reasoning + text + tool badges in
            // the same order the live stream produced.
            if !mm.content.trimmingCharacters(in: .whitespaces).isEmpty {
                parts.append(.text(mm.content))
            }
            if let calls = mm.toolCalls, !calls.isEmpty {
                parts.append(
                    contentsOf:
                        calls.map { rec in
                            .toolCall(
                                ToolCallPart(
                                    callId: rec.callId,
                                    name: rec.toolName,
                                    arguments: rec.arguments,
                                    resultSummary: rec.resultSummary,
                                    durationMs: rec.durationMs
                                )
                            )
                        })
            }
            // Truncation last, matching the live order (badges trail text and tool cards).
            // Without this hop an answer the budget cut re-opens as a finished one.
            if mm.truncated {
                parts.append(.truncatedByBudget)
            }
            return ChatMessage(
                role: mm.role, parts: Self.appendingEmptyTurnWordIfNeeded(parts),
                timestamp: mm.createdAt, interrupted: mm.interrupted)
        }
        return ChatMessage(
            role: mm.role, content: mm.content, timestamp: mm.createdAt,
            interrupted: mm.interrupted)
    }

    /// Map Client-layer DirectChatChunk.InferencePhase → UI-layer InferencePhase
    /// (decouples UI module from the Client module)
    private nonisolated static func mapPhase(
        from client: DirectChatChunk.InferencePhase
    ) -> InferencePhase {
        switch client {
        case .preparing: return .preparing
        case .prefilling(let p, let t): return .prefilling(processed: p, total: t)
        case .generating: return .generating
        case .toolExecuting(let name): return .toolExecuting(name: name)
        }
    }

    // MARK: - Chat (Fast Path)

    /// User-provided image attachment for multimodal input.
    struct AttachedImage: Identifiable {
        let id = UUID()
        let dataURL: String/// Base64 data URL (data:image/png;base64,...)
    }

    /// Send chat message via Fast Path. Bypasses HTTP entirely.
    ///
    /// Flow: ChatMessage → multimodal context capture → Message (typed, may include
    ///       image parts) → DirectInferenceClient.stream()
    ///       → EnginePool.acquire() → generateFromMessages()
    ///       → AsyncStream<InferenceEvent> → UI update → TTS (if speaker enabled)
    ///
    /// Multimodal integration:
    /// - If camera/screen capture is enabled, visual context is captured before inference
    ///   and injected as ContentPart.imageUrl parts in the user message.
    /// - If speaker is enabled, the final response is spoken via AudioIO TTS.
    /// - User-provided image attachments (via attach button) are merged as ContentPart.imageUrl
    ///
    /// Fix: Filter out interrupted assistant messages from the inference context.
    /// Interrupted messages (truncated by user cancel) are kept in UI history
    /// for display but excluded from the model's conversation context to prevent
    /// degraded inference quality from partial responses.
    ///
    /// FIX: Use structured .interrupted flag instead of string suffix matching
    /// Avoids collision when the model legitimately outputs " [Interrupted]".
    func chat(_ text: String, model: String, attachments: [AttachedImage] = []) async {
        // Store last user input for retry after inference failure
        _lastUserInput = text

        // Ensure persistent session exists
        let previousSessionId = sessionId
        await ensureSession(for: model)

        // MARK: - Perception context capture
        // Signal engine to throttle GPU-heavy sensors during generate.
        // Perception data is no longer injected as user message parts. It flows
        // through EngineInference as system prompt augmentation (P-S1 fix) and is
        // refreshed before each tool dispatch in the MTP loop (P-S2 fix).
        // Caller is @MainActor (ChatViewModel) and the method is @MainActor sync,
        // no actor hop, no await (was an UnnecessaryEffectMarker warning).
        PerceptionEngine.shared.inferenceStarted()

        // Merge user attachment images into multimodal context
        var attachmentParts: [ContentPart] = []
        for att in attachments {
            attachmentParts.append(
                ContentPart(
                    type: "image_url",
                    text: nil,
                    imageUrl: ContentPart.ImageURL(url: att.dataURL)
                ))
        }

        // Voice input from the microphone channel. Stays as a user message part
        // (not system context). Prefer the RAW recording when present so the VLM
        // hears it directly (bypasses STT); also keep the STT transcript as a text
        // caption so non-audio models still understand. This closes the previously
        // broken wire: stopRecording() stored lastRecordingDataURL but chat() only
        // forwarded the transcript, discarding the audio before it reached
        // EngineInference.makeMLXAudio / MLX UserInput.Audio.
        let rawRecording = MultimodalState.shared.lastRecordingDataURL
        let pendingVoice = MultimodalState.shared.pendingVoiceTranscript
        if let rawRecording, !rawRecording.isEmpty {
            attachmentParts.append(
                ContentPart(
                    type: "audio",
                    text: nil,
                    imageUrl: nil,
                    audioURL: ContentPart.AudioURL(url: rawRecording)
                )
            )
        }
        if let pendingVoice, !pendingVoice.isEmpty {
            let voicePart: ContentPart = .init(
                type: "text",
                text: " [Voice Input] \(pendingVoice)",
                imageUrl: nil
            )
            attachmentParts.append(voicePart)
        }
        // One-shot consumption. The .caf was already read from disk by stopRecording().
        MultimodalState.shared.lastRecordingDataURL = nil
        MultimodalState.shared.pendingVoiceTranscript = nil

        // Push and persist user message (text only for persistence)
        // Store attachment data URLs for inline preview
        let attachmentURLs = attachments.map { $0.dataURL }
        let userMsg = ChatMessage(role: "user", content: text, imageURLs: attachmentURLs)
        messages.append(userMsg)
        await persistMessage(role: "user", content: text)
        if previousSessionId != sessionId {
            // The first user row carries the session summary used by Recents.
            await SessionManager.shared.load()
        }

        responseText = ""
        currentReasoningText = ""
        loading = true
        errorMessage = nil
        // A turn that starts is not the refusal that preceded it: the Download act
        // leaves with the banner it belonged to.
        refusedDownloadModelId = nil
        // reset idempotency barrier so cancelInference can fire clean this turn
        _cancelledByUI = false

        // P0-3: Create cancellable token for mid-stream interrupt
        let cancellation = InferenceCancellation.cancellable()
        currentCancellation = cancellation

        do {
            // Build InferenceRequest. Exclude interrupted assistant messages and system messages.
            // cleanMessages delegates to the same predicate exposed for test coverage.
            let cleanMsgs = cleanMessages(messages)

            // Extract system messages from cleanMessages so they reach the engine
            // via the systemPrompt path (MessageBuilderContext.userSystemPrompt).
            let systemMessages = messages.filter { $0.role == "system" }
            var systemPrompt = systemMessages.map { $0.content }.joined(separator: "\n")

            // Merge user's custom system prompt from SettingsStore. Highest priority.
            let custom = SettingsStore.shared.customSystemPrompt
            if !custom.isEmpty {
                systemPrompt = custom + (systemPrompt.isEmpty ? "" : "\n\n" + systemPrompt)
            }

            // Convert to typed Messages. Last user message gets attachment parts
            let typedMessages: [Message] = {
                var result: [Message] = []
                let count = cleanMsgs.count
                for (idx, msg) in cleanMsgs.enumerated() {
                    let isLastUserMsg =
                        (msg.role == "user") && (idx == count - 1)
                    if isLastUserMsg, !attachmentParts.isEmpty {
                        var parts: [ContentPart] = [
                            ContentPart(type: "text", text: msg.content, imageUrl: nil)
                        ]
                        parts.append(contentsOf: attachmentParts)
                        result.append(Message(role: "user", content: .parts(parts)))
                    } else {
                        result.append(Message(role: msg.role, content: .text(msg.content)))
                    }
                }
                return result
            }()

            // Load persisted sampling config for this model
            let samplingCfg = SettingsStore.shared.loadSamplingConfig(for: model)

            // Coding-agent tool surface. This native path IS the agent's face.
            // Pass the full registry surface (P0-3 / local-first semantics,
            // InferenceStubs `declaredToolNames` contract: the client's declared
            // surface = what the engine exposes; nil was the UI's wiring
            // omission, never a product choice). Native-side contract:
            // InferenceOptions.toolRouting → hasNativeTools → ChatSession tool
            // loop (the same engine path the HTTP wire proves live).
            let fullSurface: [ToolDef]? =
                await OcoreaiEngine.shared.activeToolRegistry?.toToolDefs()
            // The conversation's own key, minted once so the discovered-set lookup and the
            // request's sessionId are the same string (the engine's convKey, § SteerQueue).
            let sessionKey = inferenceSessionId ?? "chat-\(UUID().uuidString.prefix(8))"
            // The reachable arm (`settings.toolSurface.reachable.enabled`) is default ON since
            // 12-12 (paired board p=0.79 against the 6-tool arm; the full-40 surface the flag
            // replaces measured −18.8 pp, p<0.0001); explicit false keeps the P0-3 semantics
            // byte-identical. Plain curation stays opt-in. The arm choice is `apply`'s, tested.
            // Reachable ON reads this conversation's discovered set so a `tool_search` hit
            // declares itself next turn.
            let reachable = SettingsStore.shared.toolSurfaceReachableEnabled
            let toolSurface = ToolSurfaceCuration.apply(
                fullSurface,
                enabled: SettingsStore.shared.toolSurfaceCurationEnabled,
                reachable: reachable,
                discovered: reachable
                    ? await ToolSurfaceDiscovery.shared.names(for: sessionKey) : [])

            let request = InferenceRequest(
                modelId: model,
                messages: typedMessages,
                systemPrompt: systemPrompt.isEmpty ? nil : systemPrompt,
                tools: toolSurface,
                temperature: samplingCfg.temperature != 0 ? Double(samplingCfg.temperature) : nil,
                topP: samplingCfg.topP.map(Double.init),
                topK: samplingCfg.topK,
                maxTokens: samplingCfg.maxTokens,
                sessionId: sessionKey,
                cancellation: cancellation,
                reasoningEffort: samplingCfg.reasoningEffort,
                midTurnSteer: SettingsStore.shared.midTurnSteerEnabled,
            )

            // Stream via Fast Path
            var streamingToolCalls: [ToolCallPart] = []
            // Compaction badges observed mid-stream (context auto-compacted to fit
            // the model's window). Consumed when building the final assistant
            // message so the pruned-context event stays visible in the transcript.
            var partsQueue: [TranscriptPart] = []
            for await chunk in try await DirectInferenceClient.shared.stream(request: request) {
                // P0-3: respect cancellation from both the token and outer Task
                guard !cancellation.isCancelled, !Task.isCancelled else { break }
                // Steering badge refresh: an engine drain happened if the queue
                // shrank. Keep the "Queued · N" chip truthful without polling.
                if pendingSteerCount > 0 {
                    refreshSteerBadge()
                }
                // Wire live metrics to ChatState so the UI can display them
                if let ttft = chunk.ttftMs {
                    currentTTFTMs = ttft
                }
                if let tokPerSec = chunk.tokPerSec {
                    currentTokPerSec = tokPerSec
                }
                if let text = chunk.text, !text.isEmpty {
                    responseText += text
                }
                // Reasoning content is now properly separated upstream via ReasoningEventEmitter.
                // Consume directly instead of regex-based post-processing.
                if let reasoningText = chunk.reasoningContent, !reasoningText.isEmpty {
                    currentReasoningText += reasoningText
                }
                // Wire prompt throughput from final chunk
                if let ptps = chunk.promptTokPerSec {
                    currentPromptTokPerSec = ptps
                }
                // GAP-3: Wire reasoning token count from .done
                if let rtc = chunk.reasoningTokenCount {
                    currentReasoningTokenCount = rtc
                }
                // GAP-2: Wire MTP speculative decoding telemetry
                if let mtp = chunk.mptMetrics {
                    currentMTPDraftProposed = mtp.proposedDraftTokens
                    currentMTPDraftAccepted = mtp.acceptedDraftTokens
                }
                // Wire inference phase for UI progress display
                if let chunkPhase = chunk.phase {
                    inferencePhase = Self.mapPhase(from: chunkPhase)
                }
                // P0: Wire compute channel for badge display
                if let ch = chunk.channel {
                    currentComputeChannel = ch
                }
                // GAP-4 close: wire the budget-truncation signal (Engine
                //  .guidedGenDiagnostic(incompleteOutput:) → final chunk) to the
                // transcript. Without this hop a truncated answer renders as a
                // normal ending. The signal was captured but never consumed.
                if let tbb = chunk.truncatedByBudget, tbb {
                    partsQueue.append(.truncatedByBudget)
                }
                // Consume tool call metadata during streaming. Makes tool-use progress visible
                if let meta = chunk.metadata {
                    switch meta {
                    case .toolCall(let tcMeta):
                        // Preserve the engine's call id (when present) so the
                        // later .toolResult event can match this exact card.
                        let cardId =
                            tcMeta.id.isEmpty
                            ? String(UUID().uuidString.prefix(8)) : tcMeta.id
                        // Codex `#46710` ("Restore rich tool details in persisted
                        // TUI transcripts"): the engine's ToolCallMeta carries the
                        // RAW argument JSON. Surface it faithfully into the
                        // transcript part so it both renders (detailed view) and
                        // survives persistence into MessageRecords instead of
                        // being dropped to an empty [:]. JSONSerialization
                        // (not a bespoke parser) keeps the value faithful;
                        // non-object / unparseable args fall back to an empty
                        // map rather than crashing the streaming loop.
                        let parsedArgs: [String: String] = Self.parseToolArguments(tcMeta.arguments)
                        let toolPart = ToolCallPart(
                            callId: cardId,
                            name: tcMeta.name,
                            arguments: parsedArgs,
                            resultSummary: tcMeta.resultSummary,
                            durationMs: tcMeta.durationMs
                        )
                        streamingToolCalls.append(toolPart)
                    case .toolResult(let tr):
                        // Tool finished. Upgrade the matching in-flight card with the
                        // truthful result + measured duration (success or failure) so
                        // the UI never shows a finished call as "…/still running".
                        var hitIdx: Int? = nil
                        if !tr.id.isEmpty {
                            hitIdx = streamingToolCalls.lastIndex(where: { $0.callId == tr.id })
                        }
                        if hitIdx == nil {
                            hitIdx = streamingToolCalls.lastIndex(where: { $0.name == tr.name })
                        }
                        if let idx = hitIdx {
                            let inFlight = streamingToolCalls[idx]
                            streamingToolCalls[idx] = ToolCallPart(
                                callId: inFlight.callId,
                                name: tr.name,
                                arguments: inFlight.arguments,
                                resultSummary: tr.resultSummary,
                                durationMs: tr.durationMs
                            )
                        }
                    case .reasoningStart, .reasoningEnd:
                        // Signaled by ReasoningEventEmitter. ReasoningContent already handled above
                        break
                    case .compactionNote(let removed):
                        // Context was auto-compacted to fit the model's window
                        // before this turn. Queue a transcript part so the final
                        // assistant message shows the compaction badge.
                        partsQueue.append(.compactionNote(removedCount: removed))
                    }
                }
                if chunk.isComplete {
                    // FIX: distinguish error terminal chunks from successful completion.
                    // Do not persist error-truncated responses as normal assistant messages.
                    // Also detect cancelled (user stopped generation). Build parts with
                    // interrupted flag so UI can show the interrupted badge.
                    let isCancelled = chunk.stopReason == "cancelled"
                    if chunk.stopReason == "error" {
                        Self.logger.warning(
                            "Inference ended with error after accumulating \(responseText.utf8.count) bytes"
                        )
                        // D1 fix: surface actual error from inference layer,
                        // but localized, not raw ("breathe" consumer-facing
                        // principle; the raw string is preserved for diagnostics
                        // in the `raw` branch if unknown).
                        errorMessage =
                            chunk.error.map { Self.consumerFacingError($0) }
                            ?? StringKey.generationFailed.l
                        responseText = ""
                    } else {
                        // Conversation complete. Build structured parts.
                        // P0-1: Always enter even when responseText empty (tool-call-only models).
                        // P0-2: Use currentReasoningText which accumulated .reasoningContent
                        // during streaming. splitThinkingTags stays as fallback for models
                        // without ReasoningEventEmitter support (primedInside was false).
                        // NOTE: After primedInside fix, responseText contains no reasoning markup,
                        // so splitThinkingTags is now purely a fallback for older model configs.
                        var reasoningTextFinal: String?
                        var splitResult: (reasoning: String?, remaining: String)?
                        if !currentReasoningText.isEmpty {
                            // Primary: use streaming-accumulated reasoning (ReasoningEventEmitter path)
                            reasoningTextFinal = currentReasoningText
                        } else {
                            // Fallback: extract <thinking> tags from responseText (pre-emitter path)
                            splitResult = Self.splitThinkingTags(from: responseText)
                            if let reasoning = splitResult?.reasoning, !reasoning.isEmpty {
                                reasoningTextFinal = reasoning
                            }
                        }

                        // Clean text: reuse the split from above (avoid redundant regex pass).
                        let partsSourceText =
                            if let split = splitResult {
                                // Fallback path. Use cleaned text from splitThinkingTags
                                split.remaining
                            } else {
                                responseText
                            }
                        // Wire parity (OutputSanitizer): strip the fake tool-plan
                        // array before it becomes a text bubble. Without this the
                        // UI double-prints one tool call. Raw JSON text AND the
                        // [Tool:] chip, and TTS reads the JSON aloud. (The
                        // fallback `parseToolCalls` below still sees the raw text
                        // on purpose: the chip for a planned call is signal, the
                        // raw JSON in the bubble is the extra output.)
                        let cleanedText = OutputSanitizer.removeToolCallArrays(partsSourceText)

                        var parts: [TranscriptPart] = []

                        // Append reasoning part if present
                        if let reasoningText = reasoningTextFinal, !reasoningText.isEmpty {
                            parts.append(.reasoning(reasoningText))
                        }

                        // Append text body (with thinking tags removed)
                        if !cleanedText.trimmingCharacters(in: .whitespaces).isEmpty {
                            parts.append(.text(cleanedText))
                        }

                        // Inject tool calls observed during streaming (from chunk.metadata)
                        // These are the actual tool calls the engine dispatched. More
                        // reliable than regex-based detection on raw response.
                        for tcPart in streamingToolCalls {
                            parts.append(.toolCall(tcPart))
                        }

                        // Inject compaction badge. Oldest turns were pruned to fit
                        // the model's window before this turn was generated.
                        for pqPart in partsQueue {
                            parts.append(pqPart)
                        }

                        // Detect tool calls in raw response (fallback for non-streaming-metadata paths)
                        let detectedToolCalls = parseToolCalls(from: responseText)
                        if let tcs = detectedToolCalls {
                            for tc in tcs {
                                parts.append(
                                    .toolCall(
                                        ToolCallPart(
                                            callId: tc.id,
                                            name: tc.function.name,
                                            resultSummary: tc.function.arguments.isEmpty
                                                ? "executed"
                                                : "\(tc.function.arguments.utf8.count) bytes args",
                                            durationMs: nil
                                        )))
                            }
                        }

                        // The terminal word lands last, after every card has — it is
                        // the turn's closer, not an entry among the parts.
                        parts = Self.appendingEmptyTurnWordIfNeeded(parts)

                        // Build assistant message. Use structured parts when available,
                        // fallback to flat content (including empty messages for tool-use models)
                        // Wire interrupted flag when cancelled so UI shows the interrupted badge.
                        if !parts.isEmpty {
                            let assistantMsg = ChatMessage(
                                role: "assistant", parts: parts, interrupted: isCancelled)
                            messages.append(assistantMsg)
                        } else {
                            // Tool-use model returned empty. Still create the message
                            // so the conversation state is correct
                            let assistantMsg = ChatMessage(
                                role: "assistant", content: "", interrupted: isCancelled)
                            messages.append(assistantMsg)
                        }

                        // Persist cleaned text (without thinking tags) for readability.
                        // Include tool call records for SQLite round-trip. Sourced from
                        // the authoritative streaming metadata (real resultSummary +
                        // durationMs from the engine's .toolResult event), NOT from the
                        // regex-parsed fallback (which only carries arguments + 0ms).
                        // The row is stored whenever the turn showed anything — text,
                        // cards, thinking, or the empty-turn word — so a tool-only or
                        // badge-only turn survives a reload instead of vanishing.
                        if Self.assistantTurnIsPersistable(
                            cleanedText: cleanedText,
                            toolCallCount: streamingToolCalls.isEmpty
                                ? (detectedToolCalls?.count ?? 0) : streamingToolCalls.count,
                            hasReasoning: reasoningTextFinal?.isEmpty == false,
                            hasEmptyTurnWord: parts.contains { part in
                                if case .emptyTurn = part { return true }
                                return false
                            }
                        ) {
                            let persistToolCalls: [ToolCallRecord]? =
                                streamingToolCalls.isEmpty
                                ? detectedToolCalls?.compactMap { tc in
                                    ToolCallRecord(
                                        callId: tc.id,
                                        toolName: tc.function.name,
                                        arguments: [String: String](),
                                        resultSummary: tc.function.arguments.isEmpty
                                            ? "executed"
                                            : "\(tc.function.arguments.utf8.count) bytes args",
                                        durationMs: nil
                                    )
                                }
                                : streamingToolCalls.map { tc in
                                    ToolCallRecord(
                                        callId: tc.callId,
                                        toolName: tc.name,
                                        arguments: tc.arguments,
                                        resultSummary: tc.resultSummary,
                                        durationMs: tc.durationMs
                                    )
                                }
                            await persistMessage(
                                role: "assistant", content: cleanedText,
                                toolCalls: persistToolCalls,
                                reasoning: reasoningTextFinal?.isEmpty == false
                                    ? reasoningTextFinal : nil,
                                truncated: parts.contains {
                                    if case .truncatedByBudget = $0 { return true }
                                    return false
                                },
                                // The engine reported this turn cancelled (e.g. the turn
                                // budget pulled cancellation): the row must carry that, or
                                // a re-opened session shows it as a completed turn.
                                interrupted: isCancelled
                            )
                        }

                        // MARK: - Post-inference TTS
                        // If speaker is enabled, speak the cleaned response (no thinking tags)
                        if !cleanedText.trimmingCharacters(in: .whitespaces).isEmpty {
                            MultimodalState.shared.speakIfEnabled(cleanedText)
                        }
                    }
                }
            }
            // If interrupted mid-stream but accumulated text exists, save it.
            // skip if cancelInference() already ran. It appends the interrupted message
            // itself; we only reach here when the stream was cancelled without UI intervention.
            if !self._cancelledByUI && (Task.isCancelled || cancellation.isCancelled) {
                // Only persist an interrupted bubble when there is VISIBLE text.
                // A stream that emitted only reasoning/tool-call tokens has nothing
                // to show. Persisting "…[已中断]" there would claim a half-spoken
                // answer that never existed (the tool cards already tell the truth).
                let visibleSoFar = Self.displayText(from: responseText)
                if !visibleSoFar.isEmpty {
                    let interruptedContent =
                        visibleSoFar + "\n\n...[" + StringKey.interruptedLabel.l + "]"
                    let assistantMsg = ChatMessage(
                        role: "assistant", content: interruptedContent, interrupted: true)
                    messages.append(assistantMsg)
                    // The flag rides the row, not just the suffix: a re-opened session
                    // restores the badge AND keeps `cleanMessages` excluding this partial
                    // text from the model's context, exactly as the live transcript does.
                    await persistMessage(
                        role: "assistant", content: assistantMsg.content, interrupted: true)
                }
            }
            // Finalize cancellation handle
            currentCancellation = nil
        } catch {
            // Do not surface raw localizedDescription to the user. It leaks technical details and
            // may not match UI language. Which banner a refusal earns is one decision, in
            // `failureFace`; a cold load gets the loading face, not a generic failure.
            presentFailure(error)
            Self.logger.warning("Chat failed: \(error.localizedDescription)")
        }
        // Steering turn-end flush: anything the engine loop never drained
        // returns to the composer (visible, editable). Never silently lost.
        flushPendingSteersToComposer()
        // Caller is @MainActor (ChatViewModel); inferenceEnded() is @MainActor sync,
        // no await needed. Fires at the common exit point of chat().
        PerceptionEngine.shared.inferenceEnded()
        // Session context watermark. Bridge the seam (already written at turn
        // start by ChatHandler / enforceContextWindow on both routes) to the UI.
        // This is session state, not per-turn telemetry, so it is NOT cleared by
        // the tok/s·TTFT reset below; it persists for the active conversation.
        if let ctx = await ContextStatusStore.shared.peek() {
            contextUsedTokens = ctx.usedTokens
            contextWindowLimit = ctx.windowLimit
        }
        loading = false
        // The transcript owns the turn's text now. The live streaming preview
        // (`ChatView` messageList, keyed on `responseTextDisplay`) renders
        // whatever is in `responseText`; left set, it keeps showing every
        // finished answer a second time below its own bubble until the next
        // turn starts. `cancelInference()` clears for the UI-initiated path at
        // press time; this is the common exit of every path.
        responseText = ""
        currentTokPerSec = nil
        currentTTFTMs = nil
        currentReasoningTokenCount = nil
        currentMTPDraftProposed = nil
        currentMTPDraftAccepted = nil
        inferencePhase = nil
    }

    /// Store the last user input for retry after inference failure.
    private var _lastUserInput: String?

    /// Retry the last message after an error. UI calls this when user taps retry button.
    /// Clears the error state before re-attempting inference.
    func retryLastMessage() {
        guard let lastInput = _lastUserInput,
            let model = activeModelId
                ?? OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId
        else { return }
        if refuseTurnIfModelIsEmbedder(model) { return }
        if refuseTurnIfModelNotDownloaded(model) { return }
        errorMessage = nil
        Task { await chat(lastInput, model: model) }
    }

    func loadModels() async -> [String] {
        guard let pool = OcoreaiEngine.shared.activeEnginePool else { return [] }
        let models = await pool.listModels()
        return models.map { $0["id"] ?? "unknown" }
    }

    /// Start a blank conversation without deleting the current session's history.
    /// The next sent message creates its persistent session through `ensureSession`.
    func startNewChat(sessionManager: SessionManager = .shared) {
        resetConversation()
        inputText = ""
        pendingAttachments = []
        steerComposerText = ""
        clearUndo()
        sessionManager.clearActiveSession()
    }

    /// Snapshot current state, then clear the conversation.
    /// Also resets SQLite session ID to prevent new messages bleeding
    /// into the old session's database record.
    func resetConversation() {
        invalidateModelSwitch()
        // cancel in-flight inference FIRST, before clearing any state.
        // Before: resetConversation cleared messages/responseText/sessionId but never
        // stopped the running stream, and actively re-opened the `_cancelledByUI` append
        // gate, so the still-running stream tail resumed, re-appended the partial into
        // the just-cleared UI state and re-persisted it, resurrecting the "cleared"
        // conversation (violating the invariant: "prevent new messages bleeding into the
        // old session"). cancelInference() is the in-repo precedent (onModelChanged
        // L396-398, stop() L473): stops the stream, preserves the partial as an
        // interrupted message (captured by the undo snapshot below for Cmd+Z), and
        // closes the `_cancelledByUI` gate.
        cancelInference()
        // Steering leak guard: queued steers belong to THIS conversation,
        // carrying them across a reset would act on stale intent (same class
        // as session-approved tools surviving ApprovalBroker.cancelAll()).
        if let key = inferenceSessionId {
            SteerQueue.shared.discard(sessionKey: key)
        }
        pendingSteerCount = 0
        // cap undo snapshot to last 50 messages. Prevents holding entire
        // conversation in memory when user clears a long-running session
        let maxUndoMessages = 50
        undoSnapshot = Array(messages.suffix(maxUndoMessages))
        undoResponseText = responseText
        undoErrorMessage = errorMessage
        // Save session state for undo
        undoSessionId = sessionId
        undoActiveModelId = activeModelId
        messages = []
        responseText = ""
        errorMessage = nil
        // FIX: clear session state to prevent DB session bleed
        sessionId = nil
        activeModelId = nil
        // The edited message no longer exists in this conversation.
        cancelEdit()
        // Worktree session: a reset chat must not keep the previous session's
        // worktree as its working directory (codex: blank session = fresh binding).
        SessionWorkspace.clear()
        // Session end = approval-session end (codex semantics: approvals are session-scoped):
        // every pending decision becomes `.denied("session-ended")` and the session-level grant
        // cache clears, so nothing stays approved across sessions. The UI banner clears too —
        // otherwise a stale card could resolve after reset and resurrect a dead call.
        Task { [weak self] in
            await self?.clearApprovalSession()
        }
        // Register undo with AppState for Cmd+Z access
        AppState.shared.undoAction = { [weak self] in self?.undoReset() }
    }

    /// Session-level approval clear (called by `resetConversation()`): every broker pending row
    /// becomes `.denied("session-ended")`, the session grant cache and the UI banner clear.
    /// With no broker started the banner still clears and the rest is a silent no-op (the
    /// `AppState` "absent broker → silent no-op" convention).
    func clearApprovalSession() async {
        await OcoreaiEngine.shared.activeApprovalBroker?.cancelAll()
        AppState.shared.pendingApprovals.removeAll()
    }

    /// Restore from the last snapshot if one exists.
    func undoReset() {
        guard let snapshot = undoSnapshot else { return }
        messages = snapshot
        responseText = undoResponseText ?? ""
        errorMessage = undoErrorMessage
        // Restore session state
        sessionId = undoSessionId
        activeModelId = undoActiveModelId
        undoSnapshot = nil
        undoResponseText = nil
        undoErrorMessage = nil
        undoSessionId = nil
        // Inline editor state
        editingMessageID = nil
        editingText = ""
        undoActiveModelId = nil
    }

    /// Reset all internal state to initial values. Exhaustive cleanup for test isolation.
    /// Internal (not private) so @testable import in tests can use it.
    internal func resetForTesting() {
        // Cancel any in-flight operations
        invalidateModelSwitch()
        currentCancellation = nil
        // Clear all mutable state
        messages = []
        responseText = ""
        errorMessage = nil
        // Travels with the banner: the overlay only reads it beside `errorMessage`, so a stale
        // `true` here is a Models step offered on a turn that never refused anything.
        modelNotReady = false
        // Same class for the download refusal's target: a stale id here is a Download act
        // offered on a turn that never refused anything.
        refusedDownloadModelId = nil
        loading = false
        _cancelledByUI = false
        // Persistence state
        sessionId = nil
        activeModelId = nil
        sessionBindingRevision = 0
        // Inline editor state. An editor open against a wiped transcript has
        // nothing to commit to.
        editingMessageID = nil
        editingText = ""
        clearUndo()
    }
}
