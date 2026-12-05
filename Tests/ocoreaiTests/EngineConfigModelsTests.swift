import Foundation
import Testing

@testable import ocoreai

@Suite("EnginePoolConfig models.<id> parsing (enabled gate)")
struct EngineConfigModelsTests {
    private func makeApp(
        modelId: String? = nil,
        source: String? = nil,
        enabled: Bool? = nil
    ) -> AppConfig {
        var app = AppConfig()
        if let modelId {
            var e = ModelConfigEntry.defaultEntry
            e.modelId = modelId
            e.source = source ?? "huggingface"
            e.enabled = enabled ?? true
            app.models["default"] = e
        }
        return app
    }

    @Test func defaultEntryEnabledHfPrefixesHf() {
        let cfg = EnginePoolConfig(
            from: makeApp(modelId: "org/repo", source: "huggingface", enabled: true),
            logger: .init(label: "t")
        )
        #expect(cfg.defaultModelId == "hf:org/repo")
    }

    @Test func defaultEntryEnabledNonHfKeepsRaw() {
        let cfg = EnginePoolConfig(
            from: makeApp(
                modelId: "mlx-community/gemma-4-e2b-it-4bit", source: "modelscope", enabled: true),
            logger: .init(label: "t")
        )
        #expect(cfg.defaultModelId == "mlx-community/gemma-4-e2b-it-4bit")
    }

    @Test func defaultEntryDisabledFallsBackToBuiltin() {
        let cfg = EnginePoolConfig(
            from: makeApp(modelId: "org/repo", source: "huggingface", enabled: false),
            logger: .init(label: "t")
        )
        #expect(cfg.defaultModelId == EnginePoolConfig.default.defaultModelId)
        #expect(cfg.defaultModelId == "LiquidAI/LFM3-1.7B-MLX-4bit")
    }

    @Test func noDefaultEntryFallsBackToBuiltin() {
        var app = AppConfig()
        app.models = [:]
        let cfg = EnginePoolConfig(from: app, logger: .init(label: "t"))
        #expect(cfg.defaultModelId == EnginePoolConfig.default.defaultModelId)
    }

    /// The first-run default is a ruled decision, not a taste: owner ruling 12-03 moved the
    /// default first-run checkpoint toward the eval baseline (board 33/44; consumer sessions
    /// 12-04/12-05 — LFM3 completed the coding task in one turn with a verbatim-faithful
    /// report, gemma needed two and shipped an off-by-one script unnoticed). The id resolves on
    /// the default hub (ModelScope API Code 200, verified 12-05). Red sample: reverting either
    /// default without a new ruling reddens this pin.
    @Test func firstRunDefaultIsTheRuledEvalBaseline() {
        #expect(EnginePoolConfig.default.defaultModelId == "LiquidAI/LFM3-1.7B-MLX-4bit")
        #expect(ModelConfigEntry.defaultEntry.modelId == "LiquidAI/LFM3-1.7B-MLX-4bit")
    }
}
