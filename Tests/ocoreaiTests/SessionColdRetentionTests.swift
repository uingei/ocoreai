// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The durable store stays durable. Until 12-10 `SessionCompressor` carried a scaffolding-era
/// compression stage: past a 128K token total it wrote a summary and DELETED every row outside
/// the hot window — and `messages_fts` is an external-content index with a delete trigger, so
/// the pruning removed old turns from `/sessions/search` as well. The promise the published
/// skill makes ("what a past turn said stays findable there even when the context window no
/// longer carries it") was only true below that total. The stage is gone; model-side fitting is
/// `ConversationCompaction`, per request, on both lanes. This suite is the lock that it stays
/// gone: cold rows survive, stay searchable, and the hot window is a read cap only.

import Foundation
import Testing

@testable import ocoreai

private func tempDB() -> String {
    (NSTemporaryDirectory() as NSString).appendingPathComponent(
        "session-cold-retention-\(UUID().uuidString).sqlite")
}

@Suite("SessionCompressor — retention is not windowed, hotWindow is a read cap")
struct SessionColdRetentionTests {

    /// 61 rows, one session: the coldest row is a term nothing else carries.
    /// The gate that went red on the old code: 11 rows gone from `messages`
    /// and from `messages_fts` once the session total crossed the trigger.
    @Test("rows past the hot window survive and stay searchable")
    func coldRowsSurviveAndStaySearchable() async throws {
        let store = SQLiteStore(path: tempDB())
        try await store.open()
        defer { Task { await store.close() } }
        let fts = FTS5Search(store: store)
        let compressor = SessionCompressor(store: store, fts: fts)
        let session = try await compressor.createSession(modelId: "test/model")

        try await compressor.addMessage(
            sessionId: session, role: "user",
            content: "aurora seed line, the coldest row of this session", tokenCount: 8)
        for i in 1 ... 60 {
            try await compressor.addMessage(
                sessionId: session, role: i % 2 == 1 ? "user" : "assistant",
                content: "warm row \(i)", tokenCount: 8)
        }

        let rawRows = try await store.scalarQuery(
            sql: "SELECT COUNT(*) FROM messages WHERE session_id = ?",
            parameters: [session])?.asInt64
        #expect(
            rawRows == 61,
            "cold rows were pruned: raw row count is \(rawRows?.description ?? "nil")")

        let hot = try await compressor.getMessages(session)
        #expect(hot.count == 50, "the hot window read cap moved: \(hot.count)")

        let hits = try await fts.search("aurora")
        #expect(hits.count == 1)
        #expect(hits[0].sessionId == session)
        #expect(hits[0].snippet.contains("aurora"))
    }

    /// `summary` is now a zero-cost session-list preview: the first USER message, recorded
    /// once. A second user message must not move it; a session whose first row is an
    /// assistant row has no preview rather than a fabricated one.
    @Test("summary previews the first user message, once, without a model call")
    func summaryPreviewIsTheFirstUserMessageRecordedOnce() async throws {
        let store = SQLiteStore(path: tempDB())
        try await store.open()
        defer { Task { await store.close() } }
        let fts = FTS5Search(store: store)
        let compressor = SessionCompressor(store: store, fts: fts)
        let session = try await compressor.createSession(modelId: "test/model")
        let other = try await compressor.createSession(modelId: "test/model")

        let first = "first ask: fix the failing test\nsecond line gets folded"
        try await compressor.addMessage(
            sessionId: session, role: "user", content: first, tokenCount: 5)
        try await compressor.addMessage(
            sessionId: session, role: "user", content: "a later ask that must not move it",
            tokenCount: 5)
        try await compressor.addMessage(
            sessionId: other, role: "assistant", content: "assistant opened this session",
            tokenCount: 5)

        let expected = SessionCompressor.summaryPreview(first)
        #expect(expected.contains("first ask: fix the failing test second line gets folded"))
        let summary = try await compressor.getSessionSummary(session)
        #expect(summary == expected, "summary drifted from the first-user-message preview")
        let reopened = try await compressor.getSessionSummary(session)
        #expect(reopened == expected)

        let noUserYet = try await compressor.getSessionSummary(other)
        #expect(noUserYet == nil, "a session with no user message must report no preview")
    }
}
