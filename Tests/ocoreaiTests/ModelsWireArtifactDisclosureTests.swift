// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// `/v1/models` artifact disclosure — the handler's decision, driven through the real route.
///
/// The defect (measured 12-15 on the shipped bundle): a standalone MTP drafter sat in
/// `/v1/models` beside the chat checkpoints as `state:"ready"` — disk truth with no answer
/// behind it — and a harness taking `data[0]` landed on a checkpoint that answers no chat
/// turn (probe 53's own history: the harness exited 1 without one turn). The route now tags
/// such a row `capabilities:["drafter"]` on the axis clients already route on (the embedder
/// tag), so a picker skips it without learning a `model_type` table.
///
/// Home: neither existing `/v1/models` file fits. `ModelsWireShapeTests` declares itself pure
/// Codable (no EnginePool), `ChatEmbedderGateTests` declares itself engine-free/disk-free, and
/// `MiddlewareChainTests` is the auth subject. This is the handler decision on wire bytes:
/// in-process app (the `HTTPHandlerE2ESmokeTests` harness shape), fake artifacts on a leased
/// `OCOREAI_MODELS_DIR` (the `CoreAIModelIdRoutingGateTests` fixture shape), no real weights.

import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import Testing

@testable import ocoreai

@Suite("Models endpoint — artifact disclosure on the wire", .serialized)
struct ModelsWireArtifactDisclosureTests {

    private static func makeTestApp(_ db1: String, _ db2: String) async throws
        -> some ApplicationProtocol
    {
        // Empty-default engine fixture (the smoke suite's): this route lists disk, loads nothing.
        var config = EnginePoolConfig.default
        config.defaultModelId = ""
        let enginePool = EnginePool(
            config: config, logger: Logger(label: "test.wire.artifact"),
            tokenizerManager: TokenizerManager())
        let store = SQLiteStore(path: db1)
        try await store.open()
        let compressor = SessionCompressor(store: store, fts: FTS5Search(store: store))
        let mbStore = SQLiteStore(path: db2)
        try await mbStore.open()
        let mb = MessageBuilder(
            systemPromptBuilder: SystemPromptBuilder(basePrompt: "test"),
            sessionCompressor: SessionCompressor(
                store: mbStore, fts: FTS5Search(store: mbStore)),
            complexityAnalyzer: ComplexityAnalyzer(),
            thinkingBudget: ThinkingBudget()
        )
        return try await buildApplication(
            enginePool: enginePool,
            scheduler: SchedulerActor(
                maxQueueSize: 4, memoryTracker: nil,
                log: Logger(label: "test.wire.artifact")),
            metrics: MetricsRegistry(),
            sessionCompressor: compressor,
            semanticSearch: nil,
            mcpBridge: MCPBridge(
                toolRegistry: ToolRegistry(log: Logger(label: "test.wire.artifact")),
                transport: MCPStdioTransport(log: Logger(label: "test.wire.artifact"))),
            systemPromptBuilder: SystemPromptBuilder(basePrompt: "test"),
            messageBuilder: mb,
            logger: Logger(label: "test.wire.artifact"),
            authMiddleware: AuthMiddleware<OCoreAIContext>(
                config: .default, logger: Logger(label: "test.wire.artifact")),
            rateLimitMiddleware: RateLimitMiddleware(
                provider: RateLimitProvider(
                    config: RateLimitProvider.Config(
                        globalRate: 1000, globalBurst: 2000, perModelRate: 500,
                        perModelBurst: 1000, perIPRate: 500, perIPBurst: 1000, enabled: true),
                    logger: Logger(label: "test.wire.artifact")),
                logger: Logger(label: "test.wire.artifact")),
            hfToken: nil,
            msToken: nil
        )
    }

    /// One ready artifact dir in the flat discovery layout (`root/<org>/<name>/`):
    /// a non-empty `.safetensors` plus the `config.json` whose `model_type` decides the tag.
    private static func makeArtifact(root: URL, org: String, name: String, modelType: String)
        throws -> String
    {
        let dir = root.appendingPathComponent(org).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"\#(modelType)"}"#.utf8)
            .write(to: dir.appendingPathComponent("config.json"))
        try Data("ocoreai-fake-weight".utf8)
            .write(to: dir.appendingPathComponent("model.safetensors"))
        return "\(org)/\(name)"
    }

    @Test(
        "a drafter-only artifact is disclosed as capabilities:[\"drafter\"]; a plain checkpoint carries no capabilities key"
    )
    func drafterRowTaggedPlainRowUntagged() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ocoreai-wire-artifact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let run = UUID().uuidString.prefix(8)
        let drafterId = try Self.makeArtifact(
            root: root, org: "probe-org", name: "probe-mtp-\(run)", modelType: "qwen3_5_mtp")
        let chatId = try Self.makeArtifact(
            root: root, org: "probe-org", name: "probe-chat-\(run)", modelType: "llama")

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", root.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        let db1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wire-artifact_\(UUID().uuidString.prefix(8)).sqlite").path
        let db2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wire-artifact_\(UUID().uuidString.prefix(8)).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: db1)
            try? FileManager.default.removeItem(atPath: db2)
        }
        let app = try await Self.makeTestApp(db1, db2)
        try await app.test(.router) { client in
            try await client.execute(uri: "/v1/models", method: .get) { response in
                #expect(response.status == .ok)
                let text =
                    response.body.getString(at: 0, length: response.body.readableBytes) ?? ""
                let json = try #require(
                    try JSONSerialization.jsonObject(with: Data(text.utf8))
                        as? [String: Any], "list did not decode: \(text)")
                let rows = try #require(
                    json["data"] as? [[String: Any]], "no data array: \(text)")
                func row(_ id: String) throws -> [String: Any] {
                    try #require(
                        rows.first { $0["id"] as? String == id },
                        "fixture premise red — discovery did not publish \(id): \(text)")
                }

                // The drafter row: ready on disk, and the wire says what it cannot do.
                let drafter = try row(drafterId)
                #expect(drafter["state"] as? String == "ready")
                #expect(
                    drafter["capabilities"] as? [String] == ["drafter"],
                    "a data[0] pick must be able to skip the drafter on the axis the embedder already uses"
                )

                // A plain checkpoint of the same shape: the key stays absent (absent = chat model).
                let chat = try row(chatId)
                #expect(
                    chat["capabilities"] == nil,
                    "an ordinary checkpoint may not carry an artifact tag: \(chat)")
            }
        }
    }
}
