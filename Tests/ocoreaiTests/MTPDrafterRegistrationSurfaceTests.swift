// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Exact-value verification that the MTP drafter-type registry (shared with
/// upstream `MTPDrafterModelFactory`) covers the families ocoreai's id-whitelist
/// admits: Gemma-4 assistant, the Qwen3.5-generation self-spec drafters, and the
/// Qwen4 architectures (`qwen4_exp` = Qwen3.8-Flash-Next, `qwen4_moe` =
/// Qwen4-35B-A3B). A family the guard admits but the registry cannot answer means
/// the load throws `ModelFactoryError.unsupportedModelType` after the guard passed.
///
/// The registry self-populates: `MTPDrafterModelFactory` discovers architectures
/// through the `MLXLLM`/`MLXVLM` `TrampolineModelFactory` classes at registry
/// construction. The old `…Registration.register()` calls are deprecated no-ops.

import Foundation
import MLXLLM
import MLXLMCommon
import MLXVLM
import Testing

@testable import ocoreai

@Suite("MTP DrafterType Registration surface")
struct MTPDrafterRegistrationSurfaceTests {

    /// The registry self-populates: `MTPDrafterModelFactory` discovers the drafter
    /// architectures through the `MLXLLM`/`MLXVLM` trampoline classes when the shared
    /// registry is built, so the former `register()` calls are deprecated no-ops and
    /// neither EnginePool nor a test owes one. Reading the registry is the seam.
    private static func ensureRegistered() async {}

    // MARK: - Qwen3.5 (dense text)

    @Test
    func qwen35DenseTextIsRegistered() async {
        await Self.ensureRegistered()
        // "qwen3_5" is the model_type of mlx-community/Qwen3.5-4B-… (dense text).
        #expect(
            await MTPDrafterTypeRegistry.shared.contains("qwen3_5") == true,
            "Qwen3.5 dense-text drafter must be in the registry")
    }

    @Test
    func qwen35TextAliasIsRegistered() async {
        await Self.ensureRegistered()
        // "qwen3_5_text". Text-alias registration (no vision_config in config.json).
        #expect(await MTPDrafterTypeRegistry.shared.contains("qwen3_5_text") == true)
    }

    // MARK: - Qwen3.5 (MoE text)

    @Test
    func qwen35MoEIsRegistered() async {
        await Self.ensureRegistered()
        #expect(await MTPDrafterTypeRegistry.shared.contains("qwen3_5_moe") == true)
    }

    // MARK: - Qwen3.5 (standalone-MTP checkpoint)

    @Test
    func qwen35StandaloneMtpIsRegistered() async {
        await Self.ensureRegistered()
        // "qwen3_5_mtp". PreconvertedNorms drafter (separate checkpoint with mtp.* keys).
        #expect(await MTPDrafterTypeRegistry.shared.contains("qwen3_5_mtp") == true)
    }

    @Test
    func standaloneMtpIsAlsoInVisionLanguageRegistry() async {
        await Self.ensureRegistered()
        // The VLM half of the same checkpoint. The 35B-A3B arm drafts through
        // this registry: its target loads via VLMModelFactory (`Qwen35MoE`),
        // and the text-side class rejects that target at the generation gate.
        #expect(
            await MTPDrafterTypeRegistry.visionLanguage.contains("qwen3_5_mtp") == true,
            "loadMTPDrafter's visionLanguage factory resolves nothing without this entry")
    }

    // MARK: - Gemma-4 assistant drafter (separate checkpoint)

    @Test
    func gemma4AssistantIsRegistered() async {
        await Self.ensureRegistered()
        // "gemma4_assistant". The drafter type for gemma-4-26B/31B assistant repos.
        let present = await MTPDrafterTypeRegistry.shared.contains("gemma4_assistant")
        #expect(
            present == true,
            "Gemma-4 assistant drafter must be registered (EnginePool depends on it)")
    }

    // MARK: - Qwen4 family (Qwen3.8-Flash-Next and Qwen4-35B-A3B)

    @Test(arguments: ["qwen4_exp", "qwen4_moe", "qwen4_moe_text"])
    func qwen4ArchitecturesAreDiscovered(modelType: String) async {
        await Self.ensureRegistered()
        #expect(
            await MTPDrafterTypeRegistry.shared.contains(modelType) == true,
            "Qwen4ExpMTPDraftModel must answer \(modelType) without any explicit registration")
    }

    @Test(arguments: ["qwen4_exp", "qwen4_moe"])
    func qwen4IsAlsoInVisionLanguageRegistry(modelType: String) async {
        await Self.ensureRegistered()
        // Qwen4MoEMTPDraftModel (MLXVLM trampoline) serves VLM-registry targets.
        #expect(await MTPDrafterTypeRegistry.visionLanguage.contains(modelType) == true)
    }

    // MARK: - Negative: families NOT in ocreai's guard must be unregistered

    @Test
    func qwen34IsNotRegistered() async {
        await Self.ensureRegistered()
        // Qwen3.4 is the preceding generation, not in the Qwen3.5/3.6 self-spec family.
        // If this ever flips to true, the upstream registration surface changed and
        // our EnginePool guard (which keys off "qwen3.5" / "qwen3.6") is still correct,
        // but we should re-audit which families ocreai advertises.
        #expect(await MTPDrafterTypeRegistry.shared.contains("qwen3_4") == false)
    }

    @Test
    func llama4IsNotRegistered() async {
        await Self.ensureRegistered()
        // Llama-4 does not have an upstream MTP drafter. Negative sentinel.
        #expect(await MTPDrafterTypeRegistry.shared.contains("llama4") == false)
    }
}

@Suite("MTP self-spec admission gate (pureMTPDrafterSelection)")
struct MTPAdmissionGateTests {
    // Exact-value pinning of the pure admission + drafter-model-id decision that
    // `EnginePool.loadModel`'s self-spec guard calls
    // (`if mode == "mtp" && model.mtpDrafterContainer == nil`).
    // This is the single source of the generation whitelist, so a regression of the
    // Qwen3.8 self-spec path (the bug this round fixed) is caught here, not just documented.
    //
    // Note: the `mode == "mtp"` gate lives at the call site (loadModel), not in this pure
    // function. The function only decides "which family is admitted, and which draft id".

    @Test
    func qwen35IsAdmittedAndSelfSpecs() {
        let sel = pureMTPDrafterSelection(modelId: "qwen3.5-4b")
        #expect(sel.admit == true, "Qwen3.5 must be admitted to self-spec MTP")
        #expect(
            sel.drafterModelId == "qwen3.5-4b", "Qwen3.5 must self-spec from its own checkpoint")
    }

    @Test
    func qwen36IsAdmittedAndSelfSpecs() {
        let sel = pureMTPDrafterSelection(modelId: "qwen3.6-4b")
        #expect(sel.admit == true, "Qwen3.6 must be admitted to self-spec MTP")
        #expect(
            sel.drafterModelId == "qwen3.6-4b", "Qwen3.6 must self-spec from its own checkpoint")
    }

    /// The regression this fix exists for: Qwen3.8-27B's config.json carries
    /// `model_type: "qwen3_5"` + `mtp_num_hidden_layers: 1` (the qwen3.5 MTP arch).
    /// The old guard was `contains("qwen3.5") || contains("qwen3.6")` → "qwen3.8-27b"
    /// matched NEITHER → MTP was silently dropped on ocoreai's flagship model.
    @Test
    func qwen38IsAdmittedAndSelfSpecs() {
        let sel = pureMTPDrafterSelection(modelId: "qwen3.8-27b")
        #expect(
            sel.admit == true,
            "Qwen3.8 (model_type qwen3_5, mtp_num_hidden_layers 1) must be admitted to self-spec MTP"
        )
        #expect(
            sel.drafterModelId == "qwen3.8-27b", "Qwen3.8 must self-spec from its own checkpoint")
    }

    @Test
    func qwen38UppercasedRepoNameIsStillAdmitted() {
        // model id is compared case-insensitively (lowercased before the guard).
        let sel = pureMTPDrafterSelection(modelId: "Qwen3.8-27B-4bit")
        #expect(sel.admit == true, "case must not affect admission")
        #expect(sel.drafterModelId == "Qwen3.8-27B-4bit")
    }

    // MARK: - Gemma-4: separate assistant checkpoint, selected by size marker
    // (the seam returns the real upstream HuggingFace assistant asset id)

    @Test
    func gemma4_12BIsAdmittedAndLoads12BAssistantAsset() {
        let sel = pureMTPDrafterSelection(modelId: "gemma-4-12b-it")
        #expect(sel.admit == true)
        #expect(sel.drafterModelId == "mlx-community/gemma-4-12B-it-assistant-bf16")
    }

    @Test
    func gemma4_31BIsAdmittedAndLoads31BAssistantAsset() {
        let sel = pureMTPDrafterSelection(modelId: "gemma-4-31b-it")
        #expect(sel.admit == true)
        #expect(sel.drafterModelId == "mlx-community/gemma-4-31B-it-assistant-bf16")
    }

    @Test
    func gemma4_26BDefaultIsAdmittedAndLoads26BA4BAssistantAsset() {
        // Neither "12" nor "31" → the 26B-A4B default assistant asset.
        let sel = pureMTPDrafterSelection(modelId: "gemma-4-26b-a4b-it")
        #expect(sel.admit == true)
        #expect(
            sel.drafterModelId == "mlx-community/gemma-4-26B-A4B-it-assistant-bf16",
            "Gemma-4 uses a separate assistant checkpoint for the drafter")
    }

    // MARK: - Negative: non-MTP families are NOT admitted (guard stays a guard)

    @Test
    func llamaIsNotAdmitted() {
        let sel = pureMTPDrafterSelection(modelId: "llama4-8b")
        #expect(
            sel.admit == false,
            "unknown family → no known drafter → skip to prevent token-table mismatch")
        #expect(sel.drafterModelId == nil)
    }

    @Test
    func gptIsNotAdmitted() {
        let sel = pureMTPDrafterSelection(modelId: "gpt-4-turbo")
        #expect(sel.admit == false)
        #expect(sel.drafterModelId == nil)
    }

    @Test
    func qwen25IsNotAdmitted() {
        let sel = pureMTPDrafterSelection(modelId: "qwen2.5-32b")
        #expect(sel.admit == false, "pre-3.5 generation is not in the self-spec family")
        #expect(sel.drafterModelId == nil)
    }

    // MARK: - Registry kind + standalone companion (the 12-15 VLM wiring)
    //
    // The 35B arm measured both halves of the dead lane: the main checkpoint holds
    // zero `mtp.*` tensors, and the text-side drafter class rejects the loaded
    // `Qwen35MoE` target at the generation gate (wire 500). Selection must answer
    // the companion id AND the visionLanguage registry for that target.

    @Test(arguments: [
        // (modelId, targetIsVlm, embeddedMTPHead, expected drafterId, expected registry)
        (
            "mlx-community/Qwen3.6-35B-A3B-4bit", true, false,
            "mlx-community/Qwen3.6-35B-A3B-MTP-4bit", true
        ),
        (
            "mlx-community/Qwen3.6-35B-A3B-4bit", false, false,
            "mlx-community/Qwen3.6-35B-A3B-MTP-4bit", false
        ),
        (
            "mlx-community/Qwen3.6-35B-A3B-4bit", true, true,
            "mlx-community/Qwen3.6-35B-A3B-4bit", true
        ),
        ("qwen3.8-27b", false, true, "qwen3.8-27b", false),
        // An id with no quantization marker still lands on the registered
        // companion shape (`Qwen3.8-27B-MTP-4bit`).
        ("qwen3.6-35b-a3b", true, false, "qwen3.6-35b-a3b-MTP-4bit", true),
        // The prefix rides through: readyWeightsDir strips it at resolution.
        (
            "mscope:mlx-community/Qwen3.6-35B-A3B-4bit", true, false,
            "mscope:mlx-community/Qwen3.6-35B-A3B-MTP-4bit", true
        ),
        // Gemma-4's assistant declares no visionLanguage registry: VLM never
        // re-routes it.
        ("gemma-4-31b-it", true, true, "mlx-community/gemma-4-31B-it-assistant-bf16", false),
        // Qwen4 family: the -mtp checkpoints ship the head (self-spec); a headless
        // checkpoint falls to the companion shape. Upstream resolves the architecture
        // by model_type (qwen4_exp / qwen4_moe), so only the family gate lives here.
        (
            "mlx-community/Qwen4-35B-A3B-oQ4e-mtp", false, true,
            "mlx-community/Qwen4-35B-A3B-oQ4e-mtp", false
        ),
        (
            "mlx-community/Qwen4-35B-A3B-4bit", false, false,
            "mlx-community/Qwen4-35B-A3B-MTP-4bit", false
        ),
        // Qwen3.8-Flash-Next's id rides the qwen3.8 substring; its own -mtp head
        // self-specs like every embedded case.
        (
            "mlx-community/Qwen3.8-Flash-Next-oQ4h-ngram-mtp", false, true,
            "mlx-community/Qwen3.8-Flash-Next-oQ4h-ngram-mtp", false
        ),
    ])
    func registryKindAndCompanionSelection(
        modelId: String, targetIsVlm: Bool, embeddedMTPHead: Bool,
        expectedDrafter: String, expectedVisionRegistry: Bool
    ) {
        let sel = pureMTPDrafterSelection(
            modelId: modelId, targetIsVlm: targetIsVlm, embeddedMTPHead: embeddedMTPHead)
        #expect(sel.admit == true)
        #expect(sel.drafterModelId == expectedDrafter, "modelId \(modelId)")
        #expect(
            sel.usesVisionLanguageRegistry == expectedVisionRegistry,
            "modelId \(modelId), targetIsVlm \(targetIsVlm)")
    }

    @Test
    func unknownFamilyReportsNoRegistry() {
        let sel = pureMTPDrafterSelection(modelId: "llama4-8b", targetIsVlm: true)
        #expect(sel.admit == false)
        #expect(sel.drafterModelId == nil)
        #expect(sel.usesVisionLanguageRegistry == false)
    }
}

/// The head-embedded fact that feeds `embeddedMTPHead`: `mtp.*` keys in the
/// target's own weights index. Asserted against written bytes, exact values.
@Suite("MTP head fact from the safetensors index (MLXModelLoader.mtpHeadEmbedded)")
struct MTPHeadEmbeddedFactTests {
    private func makeWeightsDir(name: String, indexJSON: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtp-head-fact-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let indexJSON {
            try Data(indexJSON.utf8).write(
                to: dir.appendingPathComponent("model.safetensors.index.json"))
        }
        return dir
    }

    private func teardown(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    @Test
    func embeddedHeadIsDetected() throws {
        let dir = try makeWeightsDir(
            name: "embedded",
            indexJSON: """
                {"metadata":{},"weight_map":{"mtp.fc.weight":"a.safetensors",\
                "model.layers.0.self_attn.q_proj.weight":"a.safetensors"}}
                """)
        defer { teardown(dir) }
        #expect(MLXModelLoader.mtpHeadEmbedded(inTargetWeightsAt: dir) == true)
    }

    @Test
    func standaloneHeadCheckpointReportsAbsent() throws {
        // The measured 35B-A3B shape: zero `mtp.*` keys among the main weights.
        let dir = try makeWeightsDir(
            name: "standalone",
            indexJSON: """
                {"metadata":{},"weight_map":{"model.layers.0.mlp.gate_proj.weight":"a.safetensors",\
                "model.norm.weight":"a.safetensors"}}
                """)
        defer { teardown(dir) }
        #expect(MLXModelLoader.mtpHeadEmbedded(inTargetWeightsAt: dir) == false)
    }

    @Test
    func unreadableIndexKeepsTheSelfSpecDefault() throws {
        // Fail-toward-today: an unreadable index must not send an embedded
        // checkpoint to a companion repo it never had.
        let dir = try makeWeightsDir(name: "no-index", indexJSON: nil)
        defer { teardown(dir) }
        #expect(MLXModelLoader.mtpHeadEmbedded(inTargetWeightsAt: dir) == true)
    }
}

/// The drafter load ladder in `MLXModelLoader.loadMTPDrafter`: ready weights on
/// disk are the first rung, exactly as the main load's. A hub-only ladder sent
/// a ready companion to the configured hub's API and 404'd it on a
/// modelscope-default host — the weights were on disk the whole time.
@Suite("MTP drafter load ladder (loadMTPDrafter)")
struct MTPDrafterLoadLadderTests {

    /// Repo-root walk, the `DisconnectCancellationTests` shape: a scan that cannot
    /// find its files reports itself instead of passing vacuously.
    private static func repoRoot() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0 ..< 6 {
            if FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("Sources/ocoreai").path)
            {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        throw MissingRepoFile(path: "Sources/ocoreai under \(dir.path)")
    }

    struct MissingRepoFile: Error {
        let path: String
        var description: String { "no repo file at \(path) (walked up from #filePath)" }
    }

    private static func loadMTPDrafterBody() throws -> String {
        let url = try repoRoot().appendingPathComponent("Sources/ocoreai/Engine/MLXBridge.swift")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MissingRepoFile(path: "Sources/ocoreai/Engine/MLXBridge.swift")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let start = text.range(of: "func loadMTPDrafter(") else {
            throw MissingRepoFile(path: "func loadMTPDrafter in MLXBridge.swift")
        }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "// MARK: - Teardown")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    @Test("the ready-weights rung precedes both hub branches and loads from the directory")
    func readyRungPrecedesHubBranches() throws {
        let body = try Self.loadMTPDrafterBody()
        guard let readyAt = body.range(of: "Self.readyWeightsDir(for: modelId)"),
            let loadAt = body.range(of: "from: readyDir, using: NoOpTokenizerLoader()"),
            let hubAt = body.range(of: #"defaultHub != "huggingface""#)
        else {
            #expect(
                false,
                "the loadMTPDrafter body lost a rung — ready-dir check, directory load, or the hub branch"
            )
            return
        }
        #expect(
            readyAt.lowerBound < loadAt.lowerBound,
            "the ready check must guard its own directory load"
        )
        #expect(
            loadAt.lowerBound < hubAt.lowerBound,
            "the ready rung must precede the hub ladder: a ready id served by a hub branch goes to the network (the convicted 404)"
        )
    }

    @Test("every rung picks its factory from the one registry decision")
    func factorySelectionIsOneSeam() throws {
        // Whitespace-folded so swift-format wrapping cannot move an anchor.
        let body = try Self.loadMTPDrafterBody()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Floor its own hit counts: three rungs, one selection.
        #expect(
            body.components(separatedBy: "factory.load(").count - 1 == 3,
            "all three rungs (ready dir, ModelScope, HF) must load through the selected factory")
        #expect(
            body.components(separatedBy: "MTPDrafterModelFactory.visionLanguage").count - 1 == 1,
            "the registry ternary must name the visionLanguage factory exactly once")
        #expect(
            body.components(separatedBy: "MTPDrafterModelFactory.shared").count - 1 == 1,
            "and the shared fallback exactly once — re-hardcoding either factory un-wires the fix")
    }

    @Test("the pool passes both target facts into the selection and the load")
    func poolWiresTargetFacts() throws {
        let url = try Self.repoRoot()
            .appendingPathComponent("Sources/ocoreai/Engine/EnginePool.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(
            text.components(separatedBy: "targetIsVlm: model.isVlm").count - 1 == 1,
            "the selection must read the post-download VLM re-detect, exactly once")
        #expect(
            text.components(
                separatedBy: "usesVisionLanguageRegistry: selection.usesVisionLanguageRegistry"
            ).count - 1 == 1,
            "the load call must consume the selection's registry answer")
    }
}
