// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// WireWorkspaceContextTests.swift. A compat face sends only what the caller sent.
///
/// Measured 12-03 on this host against a live `serve` (scripted lane, so the numbers below cost no
/// checkpoint): a request that sent `{"messages":[{"role":"user","content":"hi"}]}` to
/// `/v1/chat/completions` was assembled as `Assembled prompt [chat]: … systemChars=19365`, while the
/// same binary with no workspace stated assembled `systemChars=2692`. The 16.7 KB difference was this
/// server's own instruction chain, the `working_directory:` line plus the discovered `AGENTS.md`
/// chain, appended to a stranger's prompt. The kept codex transcript names what that cost
/// (`docs/agent/open-items.md`, the Codex row): the model read our README's probe lines out of its
/// own prompt, decided "the task seems to be about running probes", and one run wrote its
/// deliverable into the battery's directory because the injected chain named that path. vllm, sglang
/// and ollama each serve only what the caller sends.
///
/// Pinned here, exact values, no live server:
///   1. consent absent (the field's default) injects no workspace text, on both builders;
///   2. an opted-in lane injects the planted doc AND the `working_directory:` line;
///   3. the env seat is pinned by raw string and accepts exactly `1`;
///   4. every `MessageBuilderContext` construction site has been asked (scan, count pinned).
import Foundation
import Testing

@testable import ocoreai

@Suite("the wire's workspace consent — default off, asked per lane", .serialized)
struct WireWorkspaceContextTests {

    private func testDBPath() -> String {
        String(
            FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "ocoreai_wirewsconsent_\(UUID().uuidString.prefix(8)).sqlite"
                )
                .path)
    }

    /// A workspace holding one `AGENTS.md` whose body carries `marker`. `WorkspaceContext` walks up
    /// for a `.git` root, finds none under the temp directory, and so considers only this cwd:
    /// exactly one doc is discovered, which keeps the assertion about one string.
    private func makeWorkspace(marker: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ocoreai-wirews-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "Project rule \(marker): every reply must end in a haiku.\n".write(
            to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        return root
    }

    private func makeBuilder() async throws -> MessageBuilder {
        let store = SQLiteStore(path: testDBPath())
        try await store.open()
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

    @Test("consent absent: the field's default carries no workspace text")
    func defaultCarriesNoWorkspaceSection() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let ws = try makeWorkspace(marker: "WIREOFF")
        defer { try? FileManager.default.removeItem(at: ws) }
        setenv(WorkspaceContext.workspaceEnvironmentKey, ws.path, 1)
        defer { unsetenv(WorkspaceContext.workspaceEnvironmentKey) }
        SessionWorkspace.clear()

        let builder = try await makeBuilder()
        let msgs = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hi")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "s-wire-off"))
        let text = systemText(msgs)
        #expect(
            !text.contains("WIREOFF"),
            "consent absent must not leak the discovered doc into the caller's prompt")
        #expect(
            !text.contains("working_directory:"),
            "consent absent must not even name the server's directory: \(text.prefix(200))")
    }

    @Test("opted-in lane: the planted doc and the working_directory line both arrive")
    func optedInLaneCarriesTheChain() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let ws = try makeWorkspace(marker: "WIREON")
        defer { try? FileManager.default.removeItem(at: ws) }
        setenv(WorkspaceContext.workspaceEnvironmentKey, ws.path, 1)
        defer { unsetenv(WorkspaceContext.workspaceEnvironmentKey) }
        SessionWorkspace.clear()

        let builder = try await makeBuilder()
        let msgs = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hi")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "s-wire-on",
                workspaceContextEnabled: true))
        let text = systemText(msgs)
        #expect(text.contains("WIREON"), "an opted-in lane must carry the doc")
        #expect(
            text.contains("working_directory:"),
            "an opted-in lane must name the anchor the agent's relative paths use")
    }

    @Test("Anthropic face, same gate: off leaks nothing, on carries the doc")
    func anthropicFaceHonoursTheSameConsent() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let ws = try makeWorkspace(marker: "WIREANTHRO")
        defer { try? FileManager.default.removeItem(at: ws) }
        setenv(WorkspaceContext.workspaceEnvironmentKey, ws.path, 1)
        defer { unsetenv(WorkspaceContext.workspaceEnvironmentKey) }
        SessionWorkspace.clear()

        let builder = try await makeBuilder()
        let json = #"{"model":"test","max_tokens":32,"messages":[{"role":"user","content":"hi"}]}"#
        let request = try JSONDecoder().decode(
            AnthropicMessageRequest.self, from: Data(json.utf8))

        let off = try await buildAnthropicMessageList(request: request, messageBuilder: builder)
        #expect(!systemText(off).contains("working_directory:"), "off must name nothing")

        let on = try await buildAnthropicMessageList(
            request: request, messageBuilder: builder, workspaceContextEnabled: true)
        #expect(systemText(on).contains("WIREANTHRO"), "on must carry the doc")
    }

    @Test("the seat: raw string pinned, and only exactly 1 turns it on")
    func envSeatIsPinned() {
        #expect(
            WorkspaceContext.wireInstructionsEnvironmentKey
                == "OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS")
        #expect(
            WorkspaceContext.wireInstructionsEnabled(environment: [:]) == false,
            "absent means the caller gets the engine, not our context")
        #expect(WorkspaceContext.wireInstructionsEnabled(environment: ["x": "1"]) == false)
        #expect(
            WorkspaceContext.wireInstructionsEnabled(
                environment: [WorkspaceContext.wireInstructionsEnvironmentKey: "0"]) == false,
            "0 is not a spelling of on")
        #expect(
            WorkspaceContext.wireInstructionsEnabled(
                environment: [WorkspaceContext.wireInstructionsEnvironmentKey: "1"]))
    }

    @Test("scan: every MessageBuilderContext site answers the workspace question")
    func everyConstructionSiteIsAsked() throws {
        // Root found by climbing to the directory that carries `Sources/`, never by a fixed
        // number of hops from this file (the scan-root precedent in `MemoryRecallConsentTests`).
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("Sources").path) {
            let parent = dir.deletingLastPathComponent()
            #expect(parent.path != dir.path, "no repository root carrying Sources/")
            dir = parent
        }
        let root = dir.appendingPathComponent("Sources")
        let swiftFiles = try FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var sites: [(file: String, line: Int)] = []
        var filesAsked: Set<String> = []
        for url in swiftFiles {
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains("workspaceContextEnabled") {
                filesAsked.insert(url.lastPathComponent)
            }
            for (idx, line) in source.split(separator: "\n").enumerated()
            where line.contains("MessageBuilderContext(") {
                sites.append((url.lastPathComponent, idx + 1))
            }
        }
        // Re-pinned 12-10 at 5 (was 6; SummarizerActor left with the dormant compression
        // stage): ChatHandler 1, AnthropicMessagesHandler 1, ResponsesHandler 1,
        // DirectInferenceClient 2 (the GUI and the ACP turn over it). A new lane that
        // builds a context changes this count and must answer the question at its seat.
        #expect(
            sites.count == 5,
            "construction sites pinned at 5, measured \(sites.count): \(sites.map { "\($0.file):\($0.line)" })"
        )
        for site in sites {
            #expect(
                filesAsked.contains(site.file),
                "\(site.file):\(site.line) builds a context without answering the workspace question"
            )
        }
    }
}
