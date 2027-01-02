// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// SemanticSearch.swift. Vector-based semantic search over session messages
///
/// Complements FTS5 keyword search with dense vector similarity recall.
/// Uses EmbeddingService (MLXEmbedders) to produce embeddings, then performs
/// cosine similarity search against pre-computed message embeddings stored
/// in SQLite's `embed_vector` BLOB column.

import Foundation
import Logging

/// Semantic search result. Message matched by vector similarity.
struct SemanticSearchResult: Identifiable, Sendable {
    let id: Int64
    let sessionId: Int64
    let snippet: String
    let score: Double  // cosine similarity, 0.0..1.0
    let createdAt: Date
}

/// Semantic search and embedding pipeline. Actor-isolated via SQLiteStore.
actor SemanticSearch {
    private let store: SQLiteStore
    private let embeddingService: EmbeddingService
    private let logger = Logger(label: "ocoreai.sqlite.semantic")
    private var indexTasks: [Task<Void, Never>] = []
    private var isShuttingDown = false

    // The BLOB's width IS the embedder's output width. One home (§ one decision,
    // one owner): EmbeddingService owns the number the vectors were produced with.
    private static let vectorDim = EmbeddingService.embeddingDimension
    private static let defaultLimit = 20
    private static let minScore = 0.6

    init(store: SQLiteStore, embeddingService: EmbeddingService? = nil) {
        self.store = store
        self.embeddingService = embeddingService ?? EmbeddingService()
    }

    // MARK: - Embedding

    /// Public passthrough for the wire surface (`POST /v1/embeddings`),
    /// same actor-isolated EmbeddingService, same circuit breaker: the wire
    /// inherits fail-fast offline degradation instead of becoming a second
    /// unthrottled HF hammer. Throws when the breaker is open; consumes via
    /// `try` at the router → honest 503, never a fabricated vector.
    func embedTextsDetailed(
        _ texts: [String]
    ) async throws -> (vectors: [Data], tokenCounts: [Int]) {
        guard !isShuttingDown else { throw CancellationError() }
        return try await embeddingService.embedTextsDetailed(texts)
    }

    /// Start one turn's index without making the response wait for the embedder.
    /// The task is owned here so shutdown can drain it before MLX is torn down.
    @discardableResult
    func indexMessagesInBackground(_ rows: [(id: Int64, text: String)]) -> Task<Void, Never>? {
        guard !isShuttingDown, !rows.isEmpty else { return nil }
        let task = Task { await indexMessages(rows) }
        indexTasks.append(task)
        Task {
            await task.value
            removeIndexTask(task)
        }
        return task
    }

    private func removeIndexTask(_ task: Task<Void, Never>) {
        indexTasks.removeAll { $0 == task }
    }

    /// Stop accepting new work and wait for every accepted index and embedding load.
    func shutdown() async {
        isShuttingDown = true
        let tasks = indexTasks
        indexTasks.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for task in tasks {
                group.addTask { _ = await task.value }
            }
        }
        await embeddingService.shutdown()
    }

    /// Embed a turn's rows in one pass and write their vectors.
    ///
    /// One call per turn, not one per message. The per-row shape this replaces started a `Task`
    /// for every added message, and a first turn's additions are the whole client history — so
    /// the cold path paid one embedder load per caller that arrived before the first landed
    /// (measured 12-23: five 350M containers for one eight-message turn, before the coalescing
    /// latch in `EmbeddingService.ensureContainer`) and then one forward per row. The batch seam
    /// already existed — `EmbeddingService.embedTextsDetailed`, which the wire's `/v1/embeddings`
    /// reaches through `SemanticSearch.embedTextsDetailed` above; `embedTexts` is its vectors-only
    /// wrapper. This is that seam's second consumer, not a new mechanism.
    func indexMessages(_ rows: [(id: Int64, text: String)]) async {
        guard !rows.isEmpty else { return }
        let vectors: [Data]
        do {
            vectors = try await embeddingService.embedTexts(rows.map { $0.text })
        } catch {
            // Silent loss would make these rows permanently absent from semantic search with no
            // trace; they stay unembedded and the log says why, for the whole batch at once.
            logger.warning(
                "semantic embed batch failed for \(rows.count) message(s): \(error)")
            return
        }
        for (row, vector) in zip(rows, vectors) {
            do {
                _ = try await store.execute(
                    sql: "UPDATE messages SET embed_vector = ? WHERE id = ?",
                    parameters: [vector, row.id]
                )
            } catch {
                // One row's write failing must not drop the others: each says so on its own.
                logger.warning("semantic embed write failed for message \(row.id): \(error)")
            }
        }
    }

    // MARK: - Semantic Search

    /// Search by semantic similarity to a query string.
    func search(
        _ query: String,
        sessionId: Int64? = nil,
        limit: Int? = nil
    ) async throws -> [SemanticSearchResult] {
        guard !isShuttingDown else { throw CancellationError() }
        let actualLimit = limit ?? Self.defaultLimit
        let queryVector = try await embeddingService.embedText(query)
        return try await searchWithVector(queryVector, sessionId: sessionId, limit: actualLimit)
    }

    /// Search using a pre-computed query vector directly.
    func searchWithVector(
        _ queryVector: Data,
        sessionId: Int64? = nil,
        limit: Int? = nil
    ) async throws -> [SemanticSearchResult] {
        let actualLimit = limit ?? Self.defaultLimit
        let whereClause: String
        let params: [AnyHashable]

        if let sid = sessionId {
            whereClause =
                "WHERE embed_vector IS NOT NULL AND session_id = ? AND LENGTH(embed_vector) > 0"
            params = [sid]
        } else {
            whereClause = "WHERE embed_vector IS NOT NULL AND LENGTH(embed_vector) > 0"
            params = []
        }

        let sql = """
                SELECT id, session_id, content, created_at
                FROM messages
                \(whereClause)
                ORDER BY created_at DESC
                LIMIT 500
            """

        do {
            let rows = try await store.query(sql, parameters: params)
            let results = cosineSimilarityBatch(queryVector, rows: rows)
            return
                results
                .filter { $0.score >= Self.minScore }
                .sorted { $0.score > $1.score }
                .prefix(actualLimit)
                .map { $0 }
        } catch let sqliteErr as SQLiteError {
            throw sqliteErr
        } catch {
            throw SQLiteError.queryFailed(detail: error.localizedDescription)
        }
    }

    /// Compute cosine similarity between query vector and all row vectors.
    private func cosineSimilarityBatch(
        _ queryVector: Data,
        rows: [[String: SendableValue]]
    ) -> [SemanticSearchResult] {
        guard let qFloats = queryVector.floatArray(from: Self.vectorDim) else { return [] }
        var results: [SemanticSearchResult] = []

        for row in rows {
            guard let embedData = row["embed_vector"]?.asData,
                let rowFloats = embedData.floatArray(from: Self.vectorDim)
            else { continue }

            let sim = cosineSimilarity(qFloats, rowFloats)
            guard sim > 0 else { continue }

            let content = row["content"]?.asString ?? ""
            let createdAtTs = row["created_at"]?.asInt64 ?? 0
            let sessionId = row["session_id"]?.asInt64 ?? 0
            let id = row["id"]?.asInt64 ?? 0

            results.append(
                SemanticSearchResult(
                    id: id,
                    sessionId: sessionId,
                    snippet: String(content.prefix(300)),
                    score: Double(sim),
                    createdAt: Date(timeIntervalSince1970: Double(createdAtTs) / 1_000_000)
                ))
        }

        return results
    }
}

// MARK: - Helpers

private func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    var dot: Float = 0
    var normA: Float = 0
    var normB: Float = 0
    for i in 0 ..< a.count {
        dot += a[i] * b[i]
        normA += a[i] * a[i]
        normB += b[i] * b[i]
    }
    guard normA > 0 && normB > 0 else { return 0 }
    return dot / (sqrt(normA) * sqrt(normB))
}

extension Data {
    /// Parse as [Float] of expected dimension. Returns nil on size mismatch.
    func floatArray(from dim: Int) -> [Float]? {
        guard self.count == dim * MemoryLayout<Float>.size else { return nil }
        let floats = self.withUnsafeBytes {
            $0.bindMemory(to: Float.self).withMemoryRebound(to: Float.self) {
                Array(UnsafeBufferPointer(start: $0.baseAddress, count: dim))
            }
        }
        return floats
    }
}
