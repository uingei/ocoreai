// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ChatEmbedderGateTests.swift. The GUI refuses to run a model with no generation head.
///
/// The defect this file was written for (registered 12-11, closed this round): the chat
/// picker lists every on-disk artifact — `discoverReady` admits any directory with
/// safetensors — and the GUI chat path had zero `generationRefusal` references while all
/// four wire faces refuse an embedding model at chat time. An embedder selected in the GUI
/// (or selected without being chosen: the picker's default is its first row, and an embedder id sorts ahead
/// of the chat checkpoints) reached the non-generating container the 10-06 live observation
/// hung on: 90 s no-return behind a chat spinner.
///
/// Two rungs, one fact home (``ModelManager/isEmbedderModel(_:)`` — the wire's
/// `embedderModelIds`, normalized): the picker keeps artifacts off its own list
/// (``ModelManager/chatSelectableIds(_:)'`), and every GUI turn boundary refuses an artifact
/// BEFORE the download gate — the backstop for the routes the picker does not cover (the
/// default-model fallback, a rerun, a stale selection).
///
/// Weight-free, engine-free, disk-free: the artifact fact is an injected seam (the
/// `isModelReadyForTurn` pattern), so every boundary arm asserts state a user would read.
/// The send site is the one boundary a test cannot drive (no window on this host), so a
/// pinned scan counts the gate at all four boundaries — the evidence shape
/// `ChatModelDownloadGateTests` names.

import Foundation
import Testing

@testable import ocoreai

/// Byte-exact refusal copy per delivered table, traversed by name the way
/// `ChatModelDownloadGateTests` does: a locale count would pass while one table rendered
/// the wrong face.
private let embedderCopy: [(locale: OCALocale, copy: String)] = [
    (
        .en,
        "Model mlx-community/LFM2.5-Embedding-350M-4bit is an embedding model — choose a chat model to start chatting."
    ),
    (
        .zhHans,
        "模型 mlx-community/LFM2.5-Embedding-350M-4bit 是嵌入模型 — 请选择对话模型开始聊天。"
    ),
]

private func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

@Suite("Chat turn gate — embedding models never take a GUI turn")
struct ChatEmbedderGateTests {

    // MARK: - The fact home

    @Test("isEmbedderModel: normalized membership — prefixed ids fire, chat models do not")
    func isEmbedderModelNormalizedMembership() {
        // The registered caveat: discoverReady ids carry mscope:/hf: prefixes while
        // embedderModelIds holds bare ids, so a raw contains would not fire.
        #expect(ModelManager.isEmbedderModel("mlx-community/LFM2.5-Embedding-350M-4bit"))
        #expect(ModelManager.isEmbedderModel("mscope:mlx-community/LFM2.5-Embedding-350M-4bit"))
        #expect(ModelManager.isEmbedderModel("hf:mlx-community/LFM2.5-Embedding-350M"))
        #expect(!ModelManager.isEmbedderModel("mlx-community/LFM3-1.7B-MLX-4bit"))
        #expect(!ModelManager.isEmbedderModel("LiquidAI/LFM3-1.7B-MLX-4bit"))
        #expect(!ModelManager.isEmbedderModel(""))
    }

    @Test("chatSelectableIds: the picker's list drops artifacts, keeps the rest in order")
    func pickerListDropsArtifacts() {
        let models = [
            ModelID(id: "mlx-community/LFM2.5-Embedding-350M-4bit"),
            ModelID(id: "mlx-community/LFM3-1.7B-MLX-4bit"),
            ModelID(id: "mscope:mlx-community/Qwen3.5-0.8B-4bit"),
        ]
        #expect(
            ModelManager.chatSelectableIds(models)
                == ["mlx-community/LFM3-1.7B-MLX-4bit", "mscope:mlx-community/Qwen3.5-0.8B-4bit"])
        #expect(ModelManager.chatSelectableIds([]) == [])
        #expect(
            ModelManager.chatSelectableIds(
                [ModelID(id: "mscope:mlx-community/LFM2.5-Embedding-350M")]) == [])
    }

    @Test("the picker's list is the filtered one — modelIdStrings delegates to it")
    func pickerListDelegatesToTheFilter() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var repoRoot = root
        while repoRoot.path != "/",
            !FileManager.default.fileExists(
                atPath: repoRoot.appendingPathComponent("Package.swift").path)
        {
            repoRoot.deleteLastPathComponent()
        }
        #expect(repoRoot.path != "/", "repo root not found from \(#filePath)")

        let manager = try String(
            contentsOf:
                repoRoot.appendingPathComponent("Sources/ocoreai/UI/ViewModels/ModelManager.swift"),
            encoding: .utf8)
        // Floor: the scan read the file it claims to read, not a gutted neighbour.
        #expect(manager.contains("func modelIdStrings"), "wrong file or a gutted one")
        let flat = manager.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            count("Self.chatSelectableIds(localModels)", in: flat) == 1,
            "the picker's accessor is the filtered list exactly once — reverting it to a raw map reddens this arm"
        )
    }

    // MARK: - The refusal face

    @MainActor
    @Test(arguments: embedderCopy)
    func refusalRendersItsOwnTable(locale: OCALocale, copy: String) {
        let state = ChatState()
        state.resetForTesting()
        // A stale Download act and a stale Models step do not survive this refusal: the
        // artifact is already on disk, and one banner carries one act.
        state.refusedDownloadModelId = "LiquidAI/LFM3-1.7B-MLX-4bit"
        state.modelNotReady = true
        state.presentModelIsEmbedder(
            modelId: "mlx-community/LFM2.5-Embedding-350M-4bit", locale: locale)
        #expect(state.errorMessage == copy)
        #expect(state.refusedDownloadModelId == nil, "no Download act for a model already here")
        #expect(!state.modelNotReady)
        state.resetForTesting()
    }

    @Test("the composition: an artifact refuses and paints the face; a chat model passes")
    @MainActor
    func compositionRefusesOnlyArtifacts() {
        let state = ChatState()
        state.resetForTesting()
        state.isEmbedderModelForTurn = { _ in true }
        #expect(state.refuseTurnIfModelIsEmbedder("mlx-community/LFM2.5-Embedding-350M-4bit"))
        #expect(state.errorMessage != nil)
        state.isEmbedderModelForTurn = { ModelManager.isEmbedderModel($0) }
        #expect(!state.refuseTurnIfModelIsEmbedder("mlx-community/LFM3-1.7B-MLX-4bit"))
        state.resetForTesting()
    }

    // MARK: - The boundaries

    @Test("resendFromMessage: a refused resend truncates nothing")
    @MainActor
    func resendRefusesBeforeTruncation() {
        let state = ChatState()
        state.resetForTesting()
        let anchor = ChatMessage(role: "user", content: "the instruction")
        state.messages = [anchor, ChatMessage(role: "assistant", content: "the answer")]
        state.isEmbedderModelForTurn = { _ in true }
        state.resendFromMessage(with: anchor.id)
        // Refused before the truncating Task: the transcript is byte-intact.
        #expect(state.messages.count == 2, "a refused resend must not truncate the transcript")
        #expect(state.messages[0].content == "the instruction")
        #expect(state.messages[1].content == "the answer")
        #expect(
            state.refusedDownloadModelId == nil, "the artifact's banner carries no Download act")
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
        state.isEmbedderModelForTurn = { _ in true }
        await state.commitEdit(of: anchor.id)
        // Refused before the truncation and the editor close: the abandoned branch
        // stays, and the user's correction stays editable.
        #expect(state.messages.count == 1, "a refused edit must not drop the abandoned branch")
        #expect(state.editingMessageID == anchor.id, "the correction stays in the open editor")
        #expect(state.editingText == "the correction")
        state.resetForTesting()
    }

    @Test(
        "order: a model both gates would refuse is named for the artifact fact, not offered a download"
    )
    @MainActor
    func artifactRefusalPrecedesTheDownloadRefusal() {
        let state = ChatState()
        state.resetForTesting()
        let anchor = ChatMessage(role: "user", content: "the instruction")
        state.messages = [anchor]
        // Both facts hold at once: the gate's model is an artifact AND not on disk. The
        // download face's marker (refusedDownloadModelId — the download face sets it to
        // the refused id) staying nil proves the artifact gate ran first; offering to
        // download a model that can never chat would be the surface claiming more than
        // the engine delivers.
        state.isEmbedderModelForTurn = { _ in true }
        state.isModelReadyForTurn = { _ in false }
        state.resendFromMessage(with: anchor.id)
        #expect(state.errorMessage != nil, "the turn was refused")
        #expect(
            state.refusedDownloadModelId == nil,
            "the download face never ran: the artifact fact is the honest one")
        state.resetForTesting()
    }

    // MARK: - The wiring a test cannot drive

    @Test(
        "all four turn boundaries run the artifact gate — the send site counted where no window exists"
    )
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
            chatVM.contains("func refuseTurnIfModelIsEmbedder"),
            "the gate home is gone — the scan would pass vacuously")

        let viewFlat = chatView.components(separatedBy: .whitespacesAndNewlines).joined()
        let vmFlat = chatVM.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            count("refuseTurnIfModelIsEmbedder", in: viewFlat) == 1,
            "the send site runs the gate exactly once")
        #expect(
            count("refuseTurnIfModelIsEmbedder", in: vmFlat) == 4,
            "the gate home plus the retry, resend and commit-edit boundaries — once each")
    }
}
