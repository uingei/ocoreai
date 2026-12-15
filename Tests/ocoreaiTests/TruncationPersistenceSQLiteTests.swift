import Foundation
import Testing

@testable import ocoreai

// The budget-truncation marker's round-trip. `.truncatedByBudget` is the user's only signal
// that an answer was cut before finishing; it used to exist only in the live transcript, so
// re-opening a session rendered a cut answer as a finished one.
//
// Chain under test: `addMessage(truncated:)` → `getMessages` → `fromMessageModel`.
// Absence is never a claim: a row that does not carry the fact must not produce the part.
@MainActor
final class TruncationPersistenceSQLiteTests {

    private func uniqueDB() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("trunc_sql_\(UUID().uuidString).sqlite").path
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
    func roundTripCarriesTheMarkerExactly(truncated: Bool) async throws {
        let path = uniqueDB()

        let store1 = SQLiteStore(path: path)
        try await store1.open()
        let sid = try await makeSession(store1)
        _ = try await SessionCompressor(store: store1, fts: FTS5Search(store: store1)).addMessage(
            sessionId: sid, role: "assistant",
            content: "Here is the patch, split across", tokenCount: 7,
            truncated: truncated)
        await store1.close()

        // A fresh instance, the way a restarted app reads the session.
        let store2 = SQLiteStore(path: path)
        try await store2.open()
        let msgs = try await SessionCompressor(store: store2, fts: FTS5Search(store: store2))
            .getMessages(sid, limit: 10, offset: 0)
        await store2.close()

        #expect(msgs.count == 1)
        let row = msgs[0]
        #expect(row.truncated == truncated)

        let parts = ChatState.shared.fromMessageModel(row).parts ?? []
        let badgeCount = parts.filter {
            if case .truncatedByBudget = $0 { return true }
            return false
        }.count
        #expect(badgeCount == (truncated ? 1 : 0), "parts=\(parts)")
        if truncated {
            // Live order: text first, the badge trails it.
            #expect(parts.count == 2)
            #expect(parts[0] == .text("Here is the patch, split across"))
            #expect(parts[1] == .truncatedByBudget)
        } else {
            // No reasoning, no tool calls, no marker → flat fallback, no invented parts.
            #expect(parts.isEmpty)
        }
    }

    /// A row read without the column (pre-migration row, or a narrower SELECT) decodes
    /// `truncated == false`: the turn is never called truncated on evidence it does not carry.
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
        #expect(row.truncated == false)
        let msg = ChatState.shared.fromMessageModel(row)
        #expect((msg.parts ?? []).isEmpty)
        #expect(msg.content == "legacy answer")
    }

    /// A database written before this column existed still opens, and its rows read `false`.
    /// The legacy shape is rebuilt by rename-and-recreate so the migration's probe-then-ADD leg
    /// is the code that actually adds the column.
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
                    embed_vector BLOB
                );
                """)
        try await store1.execute(
            sql: """
                INSERT INTO messages (id, session_id, role, content, created_at, token_count, tool_calls, reasoning)
                SELECT id, session_id, role, content, created_at, token_count, tool_calls, reasoning
                FROM messages_legacy;
                """)
        try await store1.execute(sql: "DROP TABLE messages_legacy;")
        await store1.close()

        let store2 = SQLiteStore(path: path)
        try await store2.open()
        let cols = try await store2.scalarQuery(
            sql: "SELECT COUNT(*) FROM pragma_table_info('messages') WHERE name = 'truncated';")
        let msgs = try await SessionCompressor(store: store2, fts: FTS5Search(store: store2))
            .getMessages(sid, limit: 10, offset: 0)
        await store2.close()

        #expect(
            cols?.asInt64 == 1,
            "the migration leg must add the column, got \(String(describing: cols))")
        #expect(msgs.count == 1)
        #expect(msgs[0].content == "before the column")
        #expect(msgs[0].truncated == false)
    }
}
