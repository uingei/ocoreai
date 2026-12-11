// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ChatModelDownloadGateTests.swift. The GUI's turn boundaries refuse to begin an
/// unconfirmed download.
///
/// The defect this file was written for (read 12-11, closed the same day): a stranger who
/// bypasses the first-run flow ("Choose another model", an affordance of the `.needsModel`
/// step itself) lands on a chat whose picker is empty, and the send path falls back to
/// `config.defaultModelId` — a hub id with no weights on disk. `ensureModelLoaded` then
/// begins the hub download inside the chat's own task: P12 makes a stranger's download a
/// confirmed act, and the first screen's two buttons are where that confirmation lives; the
/// bypass path skipped both, and the chat spinner hid a multi-gigabyte transfer.
///
/// The gate: every GUI turn boundary — send, retry, resend-from-message, commit-edit —
/// refuses a model that is neither resident nor on disk, BEFORE anything is persisted or
/// truncated. The refusal's act (the banner's Download) is the confirmation, through the
/// same tracked-load seam the first-run flow uses.
///
/// Weight-free, engine-free, disk-free: the readiness fact is an injected seam (the
/// FirstRunDriver pattern), so every boundary arm asserts state a user would read. The
/// send site is the one boundary a test cannot drive (no window on this host), so a pinned
/// scan counts the gate at all four boundaries — the evidence shape this folder's send-seam
/// file names: "the state the user would see plus the rows the UI reads back".

import Foundation
import Testing

@testable import ocoreai

/// Byte-exact refusal copy per delivered table, traversed by name the way
/// `ChatFailureFaceTests` does: a locale count would pass while one table rendered the
/// wrong face.
private let notDownloadedCopy: [(locale: OCALocale, copy: String)] = [
    (
        .en,
        "Model LiquidAI/LFM3-1.7B-MLX-4bit is not downloaded — download it to start chatting."
    ),
    (.zhHans, "模型 LiquidAI/LFM3-1.7B-MLX-4bit 尚未下载 — 下载后即可开始对话。"),
]

private func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

@Suite("Chat turn gate — no unconfirmed download from the GUI")
struct ChatModelDownloadGateTests {

    // MARK: - The readiness fact

    @Test("isLocallyReady: canonical membership — both spellings of a listed id match")
    func isLocallyReadyCanonicalMembership() {
        let list = [ModelID(id: "mlx-community/Qwen3.5-0.8B-4bit")]
        #expect(ModelManager.isLocallyReady("mlx-community/Qwen3.5-0.8B-4bit", localModels: list))
        #expect(
            ModelManager.isLocallyReady(
                "mscope:mlx-community/Qwen3.5-0.8B-4bit", localModels: list))
        #expect(!ModelManager.isLocallyReady("LiquidAI/LFM3-1.7B-MLX-4bit", localModels: list))
        #expect(!ModelManager.isLocallyReady("LiquidAI/LFM3-1.7B-MLX-4bit", localModels: []))
    }

    @Test("engine absent is not a download refusal: the turn's own path answers the engine")
    @MainActor
    func engineAbsentFallsThroughToTheTurnsOwnPath() {
        guard OcoreaiEngine.shared.activeEnginePool == nil else {
            print("[GATE] SKIP — an engine pool is live in this process")
            return
        }
        // With no engine the turn fails honest at the wire seam (ChatStateSendPathTests
        // test 1); the gate must not preempt that answer with a download refusal.
        #expect(ModelManager.shared.isReadyWithoutDownload("LiquidAI/LFM3-1.7B-MLX-4bit"))
    }

    // MARK: - The refusal face

    @MainActor
    @Test(arguments: notDownloadedCopy)
    func refusalRendersItsOwnTable(locale: OCALocale, copy: String) {
        let state = ChatState()
        state.resetForTesting()
        // A stale "Go to Models" face does not survive the refusal: one banner, one act.
        state.modelNotReady = true
        state.presentModelNotDownloaded(modelId: "LiquidAI/LFM3-1.7B-MLX-4bit", locale: locale)
        #expect(state.errorMessage == copy)
        #expect(state.refusedDownloadModelId == "LiquidAI/LFM3-1.7B-MLX-4bit")
        #expect(!state.modelNotReady)
        state.resetForTesting()
    }

    @Test("the composition: refused returns true and paints the face; ready returns false")
    @MainActor
    func compositionRefusesOnlyWhenNotReady() {
        let state = ChatState()
        state.resetForTesting()
        state.isModelReadyForTurn = { _ in false }
        #expect(state.refuseTurnIfModelNotDownloaded("LiquidAI/LFM3-1.7B-MLX-4bit"))
        #expect(state.refusedDownloadModelId == "LiquidAI/LFM3-1.7B-MLX-4bit")
        state.isModelReadyForTurn = { _ in true }
        #expect(!state.refuseTurnIfModelNotDownloaded("LiquidAI/LFM3-1.7B-MLX-4bit"))
        state.resetForTesting()
    }

    // MARK: - The boundaries

    @Test("retryLastMessage: with no resolvable model the boundary starts nothing")
    @MainActor
    func retryWithoutAResolvableModelStartsNothing() async {
        // chat() runs ensureSession, the anchor driver (lease, don't hand-restore —
        // the send-seam file's rule).
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        guard OcoreaiEngine.shared.activeEnginePool == nil else {
            print("[GATE] SKIP — an engine pool is live in this process")
            return
        }
        let state = ChatState()
        state.resetForTesting()
        // The first ask sets the retry anchor (_lastUserInput) and fails honest on the
        // engine-less seam — the transcript state a retry starts from.
        await state.chat("first ask", model: "test/model")
        #expect(state.messages.count == 1)

        // No pool and no active model: the boundary's own guard resolves no model, so a
        // retry starts nothing — no second bubble, and the gate does not run on a nil
        // model. The gate AT retry is pinned by the wiring scan plus the composition arm;
        // in an engine-less process the boundary is unreachable before it, which is why
        // no behavioral arm can drive it here (the production shape — a live pool
        // resolving the default — runs the same composition the resend and commit-edit
        // arms drive).
        state.isModelReadyForTurn = { _ in false }
        state.retryLastMessage()
        #expect(state.messages.count == 1, "a retry with no resolvable model starts nothing")
        #expect(state.refusedDownloadModelId == nil, "the gate does not run on a nil model")
        state.resetForTesting()
    }

    @Test("resendFromMessage: a refused resend truncates nothing")
    @MainActor
    func resendRefusesBeforeTruncation() {
        let state = ChatState()
        state.resetForTesting()
        let anchor = ChatMessage(role: "user", content: "the instruction")
        state.messages = [anchor, ChatMessage(role: "assistant", content: "the answer")]
        state.isModelReadyForTurn = { _ in false }
        state.resendFromMessage(with: anchor.id)
        // Refused before the truncating Task: the transcript is byte-intact.
        #expect(state.messages.count == 2, "a refused resend must not truncate the transcript")
        #expect(state.messages[0].content == "the instruction")
        #expect(state.messages[1].content == "the answer")
        #expect(state.refusedDownloadModelId != nil)
        state.resetForTesting()
    }

    @Test("commitEdit: a refused edit keeps the transcript AND the open editor")
    @MainActor
    func commitEditRefusesKeepsEditor() async {
        let state = ChatState()
        state.resetForTesting()
        let anchor = ChatMessage(role: "user", content: "original")
        state.messages = [anchor]
        state.beginEdit(id: anchor.id, text: "the correction")
        state.isModelReadyForTurn = { _ in false }
        await state.commitEdit(of: anchor.id)
        // Refused before the truncation and the editor close: the abandoned branch
        // stays, and the user's correction stays editable.
        #expect(state.messages.count == 1, "a refused edit must not drop the abandoned branch")
        #expect(state.editingMessageID == anchor.id, "the correction stays in the open editor")
        #expect(state.editingText == "the correction")
        #expect(state.refusedDownloadModelId != nil)
        state.resetForTesting()
    }

    // MARK: - The wiring a test cannot drive

    @Test("all four turn boundaries run the gate — the send site counted where no window exists")
    func allFourBoundariesRunTheGate() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var repoRoot = root
        while repoRoot.path != "/",
            !FileManager.default.fileExists(
                atPath: repoRoot.appendingPathComponent("Package.swift").path)
        {
            repoRoot.deleteLastPathComponent()
        }
        #expect(repoRoot.path != "/", "repo root not found from \(#filePath)")

        let chatView = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/ocoreai/UI/Views/ChatView.swift"),
            encoding: .utf8)
        let chatVM = try String(
            contentsOf:
                repoRoot.appendingPathComponent(
                    "Sources/ocoreai/UI/ViewModels/ChatViewModel.swift"),
            encoding: .utf8)
        // Floor: the scan read the files it claims to read, not empty neighbours.
        #expect(chatView.contains("func sendVoiceMessage"), "wrong file or a gutted one")
        #expect(
            chatVM.contains("func refuseTurnIfModelNotDownloaded"),
            "the composition home is gone — the scan would pass vacuously")

        let viewFlat = chatView.components(separatedBy: .whitespacesAndNewlines).joined()
        let vmFlat = chatVM.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            count("refuseTurnIfModelNotDownloaded", in: viewFlat) == 1,
            "the send site runs the gate exactly once")
        #expect(
            count("refuseTurnIfModelNotDownloaded", in: vmFlat) == 4,
            "the composition home plus the retry, resend and commit-edit boundaries — once each")
    }
}
