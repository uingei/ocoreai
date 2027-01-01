// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// MessageBuilderTests.swift. Tests for the message assembly pipeline
///
/// Tests real production paths by constructing the full actor chain:
/// SQLiteStore → FTS5Search → SessionCompressor.
///
/// Focus:
///  - System prompt injection (Phase 1-4)
///  - Tool definition injection (Phase 5)
///  - Empty-message guard (Phase 6)
///  - The system message carries exactly what the phases above wrote (no turn-local mutation)

import Foundation
import Logging
import Testing
import ocoreaiTestUtilities

@testable import ocoreai

private func makeFixture() async throws -> MessageBuilder {
    let tmpPath = "/tmp/ocoreai_test_\(UUID().uuidString.prefix(8)).db"
    let store = SQLiteStore(path: tmpPath)
    try await store.open()

    let registry = SkillRegistry()
    try await registry.bootstrap(skillsDir: nil)

    let fts = FTS5Search(store: store)

    let spb = SystemPromptBuilder(basePrompt: "You are an AI assistant.")
    await spb.setRegistry(registry)

    let compressor = SessionCompressor(store: store, fts: fts)

    return MessageBuilder(
        systemPromptBuilder: spb,
        sessionCompressor: compressor,
    )
}

private func makeFixtureNoRegistry() async throws -> MessageBuilder {
    let tmpPath = "/tmp/ocoreai_test_\(UUID().uuidString.prefix(8)).db"
    let store = SQLiteStore(path: tmpPath)
    try await store.open()

    let fts = FTS5Search(store: store)

    let spb = SystemPromptBuilder(basePrompt: "You are an AI assistant.")
    let compressor = SessionCompressor(store: store, fts: fts)

    return MessageBuilder(
        systemPromptBuilder: spb,
        sessionCompressor: compressor,
    )
}

@Suite("MessageBuilder — Phase 1-4: system prompt injection")
struct SystemPromptInjectionTests {
    @Test("an explicit workspace overrides the ambient session directory")
    func explicitWorkspaceOverridesAmbientDirectory() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        SessionWorkspace.setDirectory("/tmp/global-b")
        let builder = try await makeFixture()
        let messages = try await builder.buildMessages(
            context: MessageBuilderContext(
                modelId: "test",
                rawMessages: [Message(role: "user", content: "hello")],
                userSystemPrompt: nil,
                tools: nil,
                sessionId: "session-a",
                workspaceContextEnabled: true,
                workspaceDirectory: "/tmp/session-a"))
        let text = messages.first(where: { $0.role == "system" })?.textContent() ?? ""

        #expect(text.contains("working_directory: /tmp/session-a"))
        #expect(!text.contains("working_directory: /tmp/global-b"))
    }

    @Test("buildMessages prepends system message")
    func prependsSystem() async throws {
        let builder = try await makeFixture()
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [Message(role: "user", content: "hello")],
            userSystemPrompt: nil,
            tools: nil,
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        #expect(msgs.first?.role == "system")
        guard case .text(let content) = msgs.first?.content else {
            Issue.record("First message should be .text")
            return
        }
        #expect(content.contains("You are an AI assistant"))
    }

    @Test("the system message carries no turn-local scaffold text")
    func systemMessageCarriesNoScaffold() async throws {
        // The scaffold lane (ComplexityAnalyzer → ThinkingBudget → a Phase-7 append) is deleted,
        // not flagged off: what the phases above write is what the turn sends, on every face.
        // The prompt that used to trigger it — a code-shaped query over a long transcript.
        let builder = try await makeFixture()
        let msgs: [Message] = (0 ..< 20).map { i in
            Message(role: i % 2 == 0 ? "user" : "assistant", content: "refactor the parser \(i)")
        }
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: msgs,
            userSystemPrompt: nil,
            tools: nil,
            sessionId: "no_scaffold"
        )
        let built = try await builder.buildMessages(context: ctx)
        #expect(built.first?.role == "system")
        guard case .text(let content) = built.first?.content else {
            Issue.record("System message should have .text content")
            return
        }
        #expect(
            content.hasPrefix("You are an AI assistant."),
            "the built prompt must arrive first, not behind injected text. Got: '\(content.prefix(80))'"
        )
        for marker in ["## Reasoning Protocol", "## Code Protocol", "PERCEIVE"] {
            #expect(
                !content.contains(marker),
                "turn-local scaffold '\(marker)' must not reach the system message")
        }
    }

    @Test("user system prompt overrides built prompt and takes priority")
    func userSystemOverride() async throws {
        let builder = try await makeFixture()
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [Message(role: "user", content: "hello")],
            userSystemPrompt: "CUSTOM OVERRIDE",
            tools: nil,
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        guard case .text(let content) = msgs.first?.content else {
            Issue.record("First message should be .text")
            return
        }
        #expect(content.hasPrefix("CUSTOM OVERRIDE"))
    }

    @Test("raw messages preserved in order after system injection")
    func rawMessagesOrder() async throws {
        let builder = try await makeFixture()
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [
                Message(role: "user", content: "first"),
                Message(role: "assistant", content: "ok"),
                Message(role: "user", content: "second"),
            ],
            userSystemPrompt: nil,
            tools: nil,
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        #expect(msgs.count == 4)
        #expect(msgs[1].role == "user")
        #expect(msgs[2].role == "assistant")
        #expect(msgs[3].role == "user")
    }

    @Test("returns system message from basePrompt when no registry")
    func emptySystemSkipped() async throws {
        let builder = try await makeFixtureNoRegistry()
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [Message(role: "user", content: "hello")],
            userSystemPrompt: nil,
            tools: nil,
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        // SystemPromptBuilder has a base prompt, so system message IS prepended
        #expect(msgs.first?.role == "system")
        #expect(msgs.count == 2)
    }
}

@Suite("MessageBuilder — Phase 5: tool definition injection")
struct ToolDefinitionInjectionTests {
    @Test("tool defs appended to system message content")
    func toolDefsAppended() async throws {
        let builder = try await makeFixture()
        let tool = ToolDef(
            type: "function",
            function: FunctionDef(
                name: "calc",
                description: "Calculate",
                parameters: nil
            )
        )
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [Message(role: "user", content: "3+3")],
            userSystemPrompt: nil,
            tools: [tool],
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        guard let system = msgs.first, system.role == "system",
            case .text(let content) = system.content
        else {
            Issue.record("No system message with .text content")
            return
        }
        #expect(content.contains("## Tool: calc"))
        #expect(content.contains("Calculate"))
    }

    @Test("tool defs create system message when none exists")
    func toolDefsCreateSystem() async throws {
        let builder = try await makeFixtureNoRegistry()
        let tool = ToolDef(
            type: "function",
            function: FunctionDef(
                name: "search",
                description: "Web search",
                parameters: nil
            )
        )
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [Message(role: "user", content: "query")],
            userSystemPrompt: nil,
            tools: [tool],
            sessionId: "s1"
        )
        let msgs = try await builder.buildMessages(context: ctx)
        #expect(msgs.first?.role == "system")
    }
}

@Suite("MessageBuilder — Phase 6: empty message guard")
struct EmptyMessageGuardTests {
    @Test("empty raw messages throw when system prompt is also empty")
    func emptyRawThrows() async throws {
        // This guard fires only while the process-global workspace anchor is unset
        // (`MessageBuilder` injects `SessionWorkspace.currentDirectory()`'s context, so an
        // anchor another suite moved through production code makes the prompt non-empty
        // and the throw disappears). A reader of the DEFAULT global state holds the lease:
        // same rule as today's mover round (11-27), sampled against this suite's full-run
        // red — the convoy's reader half.
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let tmpPath = "/tmp/ocoreai_test_empty_\(UUID().uuidString.prefix(8)).db"
        let store = SQLiteStore(path: tmpPath)
        try await store.open()
        let fts = FTS5Search(store: store)
        let spb = SystemPromptBuilder(basePrompt: "")  // Empty base prompt
        let compressor = SessionCompressor(store: store, fts: fts)

        let builder = MessageBuilder(
            systemPromptBuilder: spb,
            sessionCompressor: compressor,
        )
        let ctx = MessageBuilderContext(
            modelId: "test",
            rawMessages: [],
            userSystemPrompt: nil,
            tools: nil,
            sessionId: "s1"
        )
        do {
            _ = try await builder.buildMessages(context: ctx)
            #expect(Bool(false), "buildMessages should throw for empty message list")
        } catch {
            #expect(error is AppError)
        }
    }

    @Test(
        "empty basePrompt → build() returns empty (capability injection must not break empty-guard contract)"
    )
    func emptyBasePromptYieldsEmptyOutput() async throws {
        let spb = SystemPromptBuilder(basePrompt: "")
        let built = await spb.build()
        #expect(
            built.isEmpty,
            "empty basePrompt must yield empty output (empty-guard contract). Got: '\(built.prefix(120))'"
        )
    }
}
