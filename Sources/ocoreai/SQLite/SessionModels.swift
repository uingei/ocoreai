// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// SessionModels.swift. ORM data models for session persistence
///
/// Maps to SQLite tables: sessions, messages, session_summaries.

import Foundation

// MARK: - Session

struct SessionModel: Codable {
    let id: Int64
    let modelId: String
    let createdAt: Date
    let updatedAt: Date
    var messageCount: Int
    var tokenCount: Int
    var summary: String?
    let ttlDays: Int
    /// Bound worktree working directory (codex new_worktree), or nil when the
    /// session uses the global configured workspace.
    var workspaceDirectory: String?
    /// The client's own conversation key, or nil for rows no client can name (GUI rows
    /// open by row id). It is what `session/load` matches on and what `session/list`
    /// must report, so only rows carrying it are visible to an external client.
    var externalKey: String? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case messageCount = "message_count"
        case tokenCount = "token_count"
        case summary
        case ttlDays = "ttl_days"
        case modelId = "model_id"
        case workspaceDirectory = "workspace_directory"
        case externalKey = "external_key"
    }
}

// MARK: - Message

struct MessageModel: Codable {
    let id: Int64
    let sessionId: Int64
    let role: String  // "user", "assistant", "system", "tool"
    let content: String
    let createdAt: Date
    var tokenCount: Int
    var toolCalls: [ToolCallRecord]?
    /// Reasoning trace (codex `#46711` parity). Persists the assistant's
    /// thinking so a re-opened session shows the SAME reasoning the live
    /// stream rendered. `nil` for pre-migration rows and non-reasoning turns.
    var reasoning: String?
    /// Output was cut by the token budget before finishing. The persisted form of
    /// `TranscriptPart.truncatedByBudget`, so a re-opened session keeps the marker that tells
    /// the user this answer is incomplete. `false` for pre-migration rows: absence is never a
    /// claim that the turn finished.
    var truncated: Bool = false
    /// The turn was cancelled before it finished (user stop, or the engine pulling
    /// cancellation). The persisted form of `ChatMessage.interrupted`: without it a
    /// re-opened session shows a cancelled turn as a completed one, and the
    /// context filter (`cleanMessages`) stops excluding its partial text. `false`
    /// for pre-migration rows: absence is never a claim that the turn finished.
    var interrupted: Bool = false
    var embedVector: Data?

    enum CodingKeys: String, CodingKey {
        case id
        case sessionId = "session_id"
        case role, content
        case createdAt = "created_at"
        case tokenCount = "token_count"
        case toolCalls = "tool_calls"
        case reasoning
        case truncated
        case interrupted
        case embedVector = "embed_vector"
    }

    /// Serialize tool calls from SQLite JSON blob.
    static func deserializeToolCalls(_ json: String?) -> [ToolCallRecord]? {
        guard let json, !json.isEmpty,
            let data = json.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode([ToolCallRecord].self, from: data)
    }

}

// MARK: - Tool Call Record

struct ToolCallRecord: Codable {
    let callId: String
    let toolName: String
    let arguments: [String: String]
    let resultSummary: String?
    let durationMs: Double?
    /// Whether the reported result was a failure; `nil` = never recorded. A summary alone
    /// cannot tell success from failure, and a replay guessing "completed" would assert
    /// a completion the tool never had — so the lanes that know, say so.
    var resultFailed: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case callId = "call_id"
        case toolName = "tool_name"
        case arguments
        case resultSummary = "result_summary"
        case durationMs = "duration_ms"
        case resultFailed = "result_failed"
    }
}

// MARK: - FTS Search Result

struct FTSSearchResult: Codable {
    let messageIds: [Int64]
    let snippet: String
    let score: Double
    let sessionId: Int64
}
