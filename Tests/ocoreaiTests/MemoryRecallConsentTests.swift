// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// MemoryRecallConsentTests.swift. 记忆召回的读侧同意门,精确值测试
///
/// 写入 `memory_events` 是逐请求同意的(`self_correction:true`),读侧在 11-30 之前
/// 没有任何门:每条请求的 prompt 都带着召回文本,两个注入面(MessageBuilder Phase 2
/// 的 "## Recalled Memory"、ChatHandler P1-5 的 system 行)都无门。本轮一个开关
/// `settings.memory.recall.enabled` 默认关。这里钉死:
///   1. 关(含字段省略的默认值):库里有可召回行也不注入
///   2. 开:两个注入面都注入同一批行
///   3. 每个 MessageBuilderContext 构造点都被同意问题过(扫描钉死构造点数量)
///   4. ChatHandler 的 P1-5 召回块在 `if memoryRecallEnabled` 之内
///   5. 旋钮本身:raw string 钉死,默认 OFF,scratch suite 内往返(不碰宿主 domain)
import Foundation
import Testing

@testable import ocoreai

@Suite("memory recall 读侧同意门 — 默认关,开了才注入")
struct MemoryRecallConsentTests {

    /// Tests/ocoreaiTests/<this file> → repo root, by climbing to a directory that carries
    /// `Sources/` (scan-root precedent: no fixed path hops).
    private func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Sources").path) {
            let parent = url.deletingLastPathComponent()
            #expect(parent.path != url.path, "未找到含 Sources/ 的仓库根")
            url = parent
        }
        return url
    }

    private func testPath() -> String {
        String(
            FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "ocoreai_recallconsent_\(UUID().uuidString.prefix(8)).sqlite"
                )
                .path)
    }

    /// 一条 session(满足 memory_events 的外键)+ 一条高置信 fact 行,
    /// result 文本带 marker,便于在 prompt 里精确断言。
    private func seedFactRow(store: SQLiteStore, marker: String) async throws {
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        try await store.execute(
            sql:
                "INSERT INTO sessions (model_id, created_at, updated_at, message_count, token_count) "
                + "VALUES (?, ?, ?, ?, ?)",
            parameters: ["model", now, now, 0, 0])
        let sid = try await store.scalarQuery(
            sql: "SELECT id FROM sessions ORDER BY id DESC LIMIT 1")
        try await store.execute(
            sql:
                "INSERT INTO memory_events (session_id, timestamp, context, cause, process, "
                + "result, memory_type, dedup_key, tags, confidence) "
                + "VALUES (?, ?, ?, ?, ?, ?, 'fact', ?, '[]', 0.9)",
            parameters: [
                sid?.asInt64 ?? 1, now,
                "context-\(marker)", "cause-\(marker)", "process-\(marker)", "result-\(marker)",
                "dedup-\(marker)-\(UUID().uuidString)",
            ])
    }

    private func makeBuilder(store: SQLiteStore) async throws -> MessageBuilder {
        let registry = SkillRegistry()
        try await registry.bootstrap(skillsDir: nil)
        let spb = SystemPromptBuilder(basePrompt: "You are an AI assistant.")
        await spb.setRegistry(registry)
        return MessageBuilder(
            systemPromptBuilder: spb,
            sessionCompressor: SessionCompressor(store: store, fts: FTS5Search(store: store)),
            complexityAnalyzer: ComplexityAnalyzer(),
            thinkingBudget: ThinkingBudget())
    }

    private func systemText(_ messages: [Message]) -> String {
        messages.first(where: { $0.role == "system" })?.textContent() ?? ""
    }

    @Test("consent absent(字段省略,默认值):库里有 0.9 置信行也不注入 '## Recalled Memory'")
    func omittedFieldMeansNoRecall() async throws {
        let p = testPath()
        let store = SQLiteStore(path: p)
        try await store.open()
        defer { try? FileManager.default.removeItem(atPath: p) }
        try await seedFactRow(store: store, marker: "OMIT")

        let builder = try await makeBuilder(store: store)
        let msgs = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hello")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "s-omit"))
        let text = systemText(msgs)
        #expect(!text.contains("## Recalled Memory"), "默认关:省略字段绝不能注入召回段")
        #expect(!text.contains("result-OMIT"))
        await store.close()
    }

    @Test("explicitly false:同样的库,同样不注入")
    func explicitFalseMeansNoRecall() async throws {
        let p = testPath()
        let store = SQLiteStore(path: p)
        try await store.open()
        defer { try? FileManager.default.removeItem(atPath: p) }
        try await seedFactRow(store: store, marker: "OFF")

        let builder = try await makeBuilder(store: store)
        let msgs = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hello")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "s-off",
                memoryRecallEnabled: false))
        #expect(!systemText(msgs).contains("result-OFF"))
        await store.close()
    }

    @Test("consented:true 时 '## Recalled Memory' 带 marker 行进入 system prompt")
    func consentInjects() async throws {
        let p = testPath()
        let store = SQLiteStore(path: p)
        try await store.open()
        defer { try? FileManager.default.removeItem(atPath: p) }
        try await seedFactRow(store: store, marker: "ON")

        let builder = try await makeBuilder(store: store)
        let msgs = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hello")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "s-on",
                memoryRecallEnabled: true))
        let text = systemText(msgs)
        #expect(text.contains("## Recalled Memory"))
        #expect(text.contains("result-ON"))
        await store.close()
    }

    @Test("Anthropic 面同门:同一 builder,关不注入、开注入")
    func anthropicFaceHonoursSameFlag() async throws {
        let p = testPath()
        let store = SQLiteStore(path: p)
        try await store.open()
        defer { try? FileManager.default.removeItem(atPath: p) }
        try await seedFactRow(store: store, marker: "ANTHRO")
        let builder = try await makeBuilder(store: store)
        let json = #"{"model":"test","max_tokens":32,"messages":[{"role":"user","content":"hi"}]}"#
        let request = try JSONDecoder().decode(
            AnthropicMessageRequest.self, from: Data(json.utf8))

        let off = try await buildAnthropicMessageList(
            request: request, messageBuilder: builder)
        #expect(!systemText(off).contains("result-ANTHRO"), "关:Anthropic 面不得注入")

        let on = try await buildAnthropicMessageList(
            request: request, messageBuilder: builder, memoryRecallEnabled: true)
        #expect(systemText(on).contains("## Recalled Memory"))
        #expect(systemText(on).contains("result-ANTHRO"))
        await store.close()
    }

    @Test("旋钮:raw string 钉死,默认 OFF,scratch suite 内往返")
    @MainActor
    func knobIsOptIn() throws {
        #expect(
            SettingsStore.Key.memoryRecallEnabled.rawValue == "settings.memory.recall.enabled")
        let suite = try #require(
            UserDefaults(suiteName: "test.ocoreai.\(UUID().uuidString)"),
            "fresh suite for the default-OFF assertion")
        let store = SettingsStore(defaults: suite)
        #expect(store.memoryRecallEnabled == false, "默认关 = 本会话实测(宿主库 0 条可召回行)的延续")
        store.memoryRecallEnabled = true
        #expect(store.memoryRecallEnabled == true)
    }

    @Test("扫描:每个 MessageBuilderContext 构造点都被问过同意(钉死构造点数量)")
    func everyConstructionSiteIsConsented() throws {
        let root = repoRoot().appendingPathComponent("Sources")
        let swiftFiles = try FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var sites: [(file: String, line: Int)] = []
        var filesMentioningConsent: Set<String> = []
        for url in swiftFiles {
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains("memoryRecallEnabled") {
                filesMentioningConsent.insert(url.lastPathComponent)
            }
            for (idx, line) in source.split(separator: "\n").enumerated()
            where line.contains("MessageBuilderContext(") {
                sites.append((url.lastPathComponent, idx + 1))
            }
        }
        // Re-pinned 12-10 at 5 (was 6; SummarizerActor left with the dormant compression
        // stage): AnthropicMessagesHandler 1, ChatHandler 1, DirectInferenceClient 2,
        // ResponsesHandler 1 (the responses face, which takes the flag as a parameter and
        // hands it to its own context). A new lane that builds a context changes this count
        // and must answer the consent question at its site — the loop below checks exactly
        // that, per site.
        #expect(
            sites.count == 5,
            "MessageBuilderContext 构造点计数钉死为 5,实测 \(sites.count): \(sites.map { "\($0.file):\($0.line)" })"
        )
        for site in sites {
            #expect(
                filesMentioningConsent.contains(site.file),
                "\(site.file):\(site.line) 构造 context 却没有提到 memoryRecallEnabled — 新注入面漏了同意门")
        }
    }

    @Test("扫描:ChatHandler 的 P1-5 召回块位于 if memoryRecallEnabled 之内")
    func p15BlockIsInsideTheConsentGate() throws {
        let url = repoRoot().appendingPathComponent("Sources/ocoreai/Handlers/ChatHandler.swift")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let gateLines = lines.enumerated()
            .filter { $0.element.contains("if memoryRecallEnabled {") }
            .map(\.offset)
        #expect(gateLines.count == 1, "ChatHandler 的同意门计数钉死为 1")
        let recallLines = lines.enumerated()
            .filter { $0.element.contains("recallPermanentMemory(") }
            .map(\.offset)
        #expect(recallLines.count == 1, "ChatHandler 的召回调用点钉死为 1")
        // Inside the gate = a few lines below it (the `if` wraps a do-catch opening).
        #expect(
            recallLines[0] > gateLines[0] && recallLines[0] - gateLines[0] <= 3,
            "recallPermanentMemory 调用点(行 \(recallLines[0]))不在 if memoryRecallEnabled(行 \(gateLines[0]))之内"
        )
    }
}
