// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// InterruptedPersistenceSQLiteTests. A cancelled turn re-opens as cancelled.
///
/// The GUI marks a cancelled turn with `ChatMessage.interrupted` (badge + the
/// context filter `cleanMessages` excludes it), but the fact lived only in
/// memory: the `messages` table had no column for it. A re-opened session then
/// showed a cancelled turn as a completed one, and its partial text re-entered
/// the model's context because the filter keys on the flag the row did not
/// carry. The user-stop path was worse — its partial answer was never persisted
/// at all, so the "preserve the partial response" promise died at re-open.
///
/// Chain under test: `addMessage(interrupted:)` → `getMessages` →
/// `fromMessageModel`. Same honesty rule as `truncated`: a row that does not
/// carry the fact never claims its turn was cancelled.

import Foundation
import Testing

@testable import ocoreai

@MainActor
final class InterruptedPersistenceSQLiteTests {

    private func uniqueDB() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt_sql_\(UUID().uuidString).sqlite").path
    }

    private struct NoSID: Error {}

    private func makeSession(_ s: SQLiteStore) async throws -> Int64 {
        try await s.execute(
            sql:
                "INSERT INTO sessions (model_id, created_at, updated_at) VALUES ('t', 1735689600000, 1735689600000);"
        )
        let v = try await s.scalarQuery(sql: "SELECT last_insert_rowid();")
        guard let id = v?.asInt64 else { throw NoSID() }
        return id
    }

    @Test(arguments: [true, false])
    func roundTripCarriesTheFlagExactly(interrupted: Bool) async throws {
        let path = uniqueDB()

        let store1 = SQLiteStore(path: path)
        try await store1.open()
        let sid = try await makeSession(store1)
        _ = try await SessionCompressor(store: store1, fts: FTS5Search(store: store1)).addMessage(
            sessionId: sid, role: "assistant",
            content: "partial answer before the stop", tokenCount: 7,
            interrupted: interrupted)
        await store1.close()

        // A fresh instance, the way a restarted app reads the session.
        let store2 = SQLiteStore(path: path)
        try await store2.open()
        let msgs = try await SessionCompressor(store: store2, fts: FTS5Search(store: store2))
            .getMessages(sid, limit: 10, offset: 0)
        await store2.close()

        #expect(msgs.count == 1)
        let row = msgs[0]
        #expect(row.interrupted == interrupted)

        let msg = ChatState.shared.fromMessageModel(row)
        #expect(msg.interrupted == interrupted, "restored bubble lost the cancel marker")
        // Flat path: text-only row, no reasoning, no tool calls → no invented parts.
        #expect((msg.parts ?? []).isEmpty)
    }

    @Test("the flag survives the structured-parts path too")
    func flagSurvivesThePartsPath() async throws {
        let path = uniqueDB()

        let store1 = SQLiteStore(path: path)
        try await store1.open()
        let sid = try await makeSession(store1)
        _ = try await SessionCompressor(store: store1, fts: FTS5Search(store: store1)).addMessage(
            sessionId: sid, role: "assistant",
            content: "answer so far", tokenCount: 9,
            reasoning: "thinking about the fix",
            interrupted: true)
        await store1.close()

        let store2 = SQLiteStore(path: path)
        try await store2.open()
        let msgs = try await SessionCompressor(store: store2, fts: FTS5Search(store: store2))
            .getMessages(sid, limit: 10, offset: 0)
        await store2.close()

        let msg = ChatState.shared.fromMessageModel(msgs[0])
        #expect(msg.interrupted)
        let parts = msg.parts ?? []
        // Live order: reasoning precedes the text it produced.
        #expect(parts.count == 2)
        #expect(parts[0] == .reasoning("thinking about the fix"))
        #expect(parts[1] == .text("answer so far"))
    }

    /// A row read without the column (pre-migration row, or a narrower SELECT)
    /// decodes `interrupted == false`: absence is never a claim of cancellation.
    @Test func rowWithoutTheColumnDecodesFalse() async throws {
        let path = uniqueDB()
        let store = SQLiteStore(path: path)
        try await store.open()
        let sid = try await makeSession(store)
        let nowUs = Int64(Date().timeIntervalSince1970 * 1_000_000)
        try await store.execute(
            sql: """
                INSERT INTO messages (session_id, role, content, created_at, token_count, tool_calls)
                VALUES (?, 'assistant', 'legacy answer', ?, 3, '');
                """,
            parameters: [sid, nowUs])
        let rows = try await store.query(
            "SELECT id, session_id, role, content, created_at, token_count, tool_calls, reasoning FROM messages WHERE session_id = ?;",
            parameters: [sid])
        await store.close()

        #expect(rows.count == 1)
        guard let row = rows.first.flatMap(MessageModel.init) else {
            #expect(false, "row deserializes to nil")
            return
        }
        #expect(row.interrupted == false)
        let msg = ChatState.shared.fromMessageModel(row)
        #expect(msg.interrupted == false)
        #expect(msg.content == "legacy answer")
    }

    /// A database written before this column existed still opens, and its rows read
    /// `false`. The legacy shape (post-truncation, pre-interrupted) is rebuilt by
    /// rename-and-recreate so the migration's probe-then-ADD leg is the code that
    /// actually adds the column.
    @Test func preMigrationDatabaseGainsTheColumnOnOpen() async throws {
        let path = uniqueDB()
        let store1 = SQLiteStore(path: path)
        try await store1.open()
        let sid = try await makeSession(store1)
        _ = try await SessionCompressor(store: store1, fts: FTS5Search(store: store1)).addMessage(
            sessionId: sid, role: "assistant", content: "before the column", tokenCount: 4)
        try await store1.execute(sql: "ALTER TABLE messages RENAME TO messages_legacy;")
        try await store1.execute(
            sql: """
                CREATE TABLE messages (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    role TEXT NOT NULL CHECK(role IN ('user', 'assistant', 'system', 'tool')),
                    content TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    token_count INTEGER DEFAULT 0,
                    tool_calls TEXT,
                    reasoning TEXT,
                    truncated INTEGER NOT NULL DEFAULT 0,
                    embed_vector BLOB
                );
                """)
        try await store1.execute(
            sql: """
                INSERT INTO messages (id, session_id, role, content, created_at, token_count, tool_calls, reasoning, truncated)
                SELECT id, session_id, role, content, created_at, token_count, tool_calls, reasoning, truncated
                FROM messages_legacy;
                """)
        try await store1.execute(sql: "DROP TABLE messages_legacy;")
        await store1.close()

        let store2 = SQLiteStore(path: path)
        try await store2.open()
        let cols = try await store2.scalarQuery(
            sql: "SELECT COUNT(*) FROM pragma_table_info('messages') WHERE name = 'interrupted';")
        #expect(cols?.asInt64 == 1, "migration did not add the interrupted column")
        let msgs = try await SessionCompressor(store: store2, fts: FTS5Search(store: store2))
            .getMessages(sid, limit: 10, offset: 0)
        await store2.close()
        #expect(msgs.count == 1)
        #expect(msgs[0].interrupted == false)
    }
}
