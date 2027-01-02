import Foundation
import Testing

@testable import ocoreai

@Suite("SessionCompressor: model-switch transcript fork")
struct SessionForkTests {
    @Test("fork copies the complete persisted transcript and metadata")
    func forkCopiesCompleteTranscript() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("session_fork_\(UUID().uuidString).sqlite").path
        let store = SQLiteStore(path: path)
        try await store.open()
        let compressor = SessionCompressor(store: store, fts: FTS5Search(store: store))
        let sourceID = try await compressor.createSession(
            modelId: "model-a", externalKey: "client-key")
        try await compressor.bindWorkspace("/tmp/source-workspace", for: sourceID)
        for index in 0 ..< 55 {
            let content = index == 0 ? "durablemarker message-0" : "message-\(index)"
            _ = try await compressor.addMessage(
                sessionId: sourceID, role: "user", content: content, tokenCount: 1)
        }
        let record = ToolCallRecord(
            callId: "tool-1", toolName: "exec_command", arguments: ["command": "ls"],
            resultSummary: "2 files", durationMs: 42)
        _ = try await compressor.addMessage(
            sessionId: sourceID, role: "assistant", content: "answer", tokenCount: 5,
            toolCalls: [record], reasoning: "reason", truncated: true)
        _ = try await compressor.addMessage(
            sessionId: sourceID, role: "assistant", content: "partial", tokenCount: 2,
            interrupted: true)

        let sourceSession = try #require(await compressor.getSession(sourceID))
        let sourceRows = try await compressor.getMessages(sourceID, limit: 100)
        let destinationID = try await compressor.forkSession(from: sourceID, modelId: "model-b")
        let destinationRows = try await compressor.getMessages(destinationID, limit: 100)

        func shape(_ rows: [MessageModel]) -> [String] {
            rows.map { row in
                [
                    row.role, row.content, String(row.tokenCount), row.reasoning ?? "<nil>",
                    String(row.truncated), String(row.interrupted),
                    String(row.toolCalls?.count ?? 0),
                ].joined(separator: "|")
            }
        }

        #expect(sourceRows.count == 57)
        #expect(destinationRows.count == sourceRows.count)
        #expect(destinationRows.count > 50, "the fork must not be limited to the UI hot window")
        #expect(shape(destinationRows) == shape(sourceRows))
        let copiedAnswer = try #require(destinationRows.first { $0.content == "answer" })
        #expect(copiedAnswer.reasoning == "reason")
        #expect(copiedAnswer.toolCalls?.first?.callId == "tool-1")
        #expect(copiedAnswer.toolCalls?.first?.arguments == ["command": "ls"])
        #expect(copiedAnswer.truncated)
        let copiedPartial = try #require(destinationRows.first { $0.content == "partial" })
        #expect(copiedPartial.interrupted)

        let destinationSession = try #require(await compressor.getSession(destinationID))
        #expect(destinationSession.modelId == "model-b")
        #expect(destinationSession.messageCount == sourceRows.count)
        #expect(
            destinationSession.tokenCount
                == sourceRows.reduce(into: 0) { $0 += $1.tokenCount })
        #expect(destinationSession.summary == sourceSession.summary)
        #expect(destinationSession.workspaceDirectory == nil)
        #expect(try await compressor.countMessages(sourceID) == sourceRows.count)
        let hits = try await compressor.searchFTS5(
            query: "durablemarker", sessionId: destinationID, limit: 10)
        #expect(hits.count == 1)
        await store.close()
    }
}
