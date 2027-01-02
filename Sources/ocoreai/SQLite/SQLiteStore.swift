// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// SQLiteStore.swift. WAL-mode SQLite connection management and schema initialization
///
/// Actor-isolated for strict concurrency safety. Handles schema migration, WAL configuration,
/// and provides a safe connection pool for session/message storage.

import Darwin
import Foundation
import Logging

// MARK: - SQLite3 C Bindings

// SQLite result codes
private let SQLITE_OK: CInt = 0
private let SQLITE_ERROR: CInt = 1
private let SQLITE_ROW: CInt = 100
private let SQLITE_DONE: CInt = 101
private let SQLITE_TOOBIG: CInt = 18

// SQLite value types
private let SQLITE_INTEGER: CInt = 1
private let SQLITE_FLOAT: CInt = 2
private let SQLITE_TEXT: CInt = 3
private let SQLITE_BLOB: CInt = 4
private let SQLITE_NULL: CInt = 5

// Open flags
private let SQLITE_OPEN_READWRITE: CInt = 0x0002
private let SQLITE_OPEN_CREATE: CInt = 0x0004
private let SQLITE_OPEN_FULLMUTEX: CInt = 0x00010

// ─── C function imports via @_silgen_name ───

@_silgen_name("sqlite3_open_v2")
private func _open_v2(
    _ filename: UnsafePointer<Int8>?,
    _ ppDb: UnsafeMutablePointer<OpaquePointer?>?,
    _ flags: CInt,
    _ zVfs: UnsafePointer<Int8>?,
) -> CInt

@_silgen_name("sqlite3_close")
private func _close(_ db: OpaquePointer) -> CInt

@_silgen_name("sqlite3_prepare_v2")
private func _prepare_v2(
    _ db: OpaquePointer,
    _ sql: UnsafePointer<Int8>,
    _ len: CInt,
    _ ppStmt: UnsafeMutablePointer<OpaquePointer?>?,
    _ pzTail: UnsafeMutablePointer<UnsafePointer<Int8>?>?,
) -> CInt

@_silgen_name("sqlite3_step")
private func _step(_ stmt: OpaquePointer) -> CInt

@_silgen_name("sqlite3_finalize")
private func _finalize(_ stmt: OpaquePointer?) -> CInt

@_silgen_name("sqlite3_bind_int64")
private func _bind_int64(_ stmt: OpaquePointer, _ index: CInt, _ value: Int64) -> CInt

@_silgen_name("sqlite3_bind_double")
private func _bind_double(_ stmt: OpaquePointer, _ index: CInt, _ value: Double) -> CInt

@_silgen_name("sqlite3_bind_text")
private func _bind_text(
    _ stmt: OpaquePointer,
    _ index: CInt,
    _ text: UnsafePointer<Int8>,
    _ len: CInt,
    _ pDestroy: @convention(c) (UnsafeMutableRawPointer?) -> Void,
) -> CInt

@_silgen_name("sqlite3_bind_blob")
private func _bind_blob(
    _ stmt: OpaquePointer,
    _ index: CInt,
    _ blob: UnsafeRawPointer?,
    _ len: CInt,
    _ pDestroy: @convention(c) (UnsafeMutableRawPointer?) -> Void,
) -> CInt

@_silgen_name("sqlite3_bind_parameter_count")
private func _parameter_count(_ stmt: OpaquePointer) -> CInt

@_silgen_name("sqlite3_column_count")
private func _column_count(_ stmt: OpaquePointer) -> CInt

@_silgen_name("sqlite3_column_type")
private func _column_type(_ stmt: OpaquePointer, _ index: CInt) -> CInt

@_silgen_name("sqlite3_column_int64")
private func _column_int64(_ stmt: OpaquePointer, _ index: CInt) -> Int64

@_silgen_name("sqlite3_column_double")
private func _column_double(_ stmt: OpaquePointer, _ index: CInt) -> Double

@_silgen_name("sqlite3_column_text")
private func _column_text(_ stmt: OpaquePointer, _ index: CInt) -> UnsafePointer<Int8>?

@_silgen_name("sqlite3_column_blob")
private func _column_blob(_ stmt: OpaquePointer, _ index: CInt) -> UnsafeRawPointer?

@_silgen_name("sqlite3_column_bytes")
private func _column_bytes(_ stmt: OpaquePointer, _ index: CInt) -> CInt

@_silgen_name("sqlite3_column_name")
private func _column_name(_ stmt: OpaquePointer, _ index: CInt) -> UnsafePointer<Int8>?

@_silgen_name("sqlite3_errmsg")
private func _errmsg(_ db: OpaquePointer) -> UnsafePointer<Int8>?

// SQLITE_TRANSIENT is the sentinel -1, not a no-op destructor. A real callback
// makes SQLite retain the caller's pointer instead of copying the bytes.
private typealias SQLiteDestructor = @convention(c) (UnsafeMutableRawPointer?) -> Void
private let SQLITE_TRANSIENT: SQLiteDestructor = unsafeBitCast(-1, to: SQLiteDestructor.self)

// MARK: - Connection Wrapper

/// Wrapper around C sqlite3 opaque pointer. Sendable because connection is actor-isolated.
final class SQLiteConnection: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        _ = _close(pointer)
    }
}

// MARK: - SQLiteStore Actor

/// Actor managing the SQLite database connection and lifecycle.
actor SQLiteStore {
    /// The outcome of the WAL truncation attempted by the most recent ``open()``.
    ///
    /// `PRAGMA wal_checkpoint(TRUNCATE)` reports contention in the **first column of a returned
    /// row**, not as an error code, so ``exec``, which treats SQLITE_ROW as success. Cannot see a
    /// truncation that never happened. Reading the column is the only way this promise is either
    /// kept or honestly reported (AGENTS.md invariant 2: a surface may not claim more than the
    /// engine delivered).
    struct WALCheckpoint: Equatable, Sendable {
        /// True when another connection held the WAL and the truncation was refused.
        let busy: Bool
        /// Pages in the WAL log when the checkpoint ran.
        let logPages: Int
        /// Pages written back into the database file.
        let checkpointedPages: Int
        /// Milliseconds spent inside the statement itself, i.e. inside SQLite's busy handler.
        ///
        /// This is the only number that can answer "was ``walBusyTimeoutMilliseconds`` honoured",
        /// because ``open()``'s own wall time also carries actor hops and whatever the process is
        /// doing: a CI run measured 8.30 s for `open()` and nothing in it can say whether the
        /// wait was SQLite's or the machine's. The wait lives here, so the bound is priced here.
        let statementMs: Int
    }

    /// nil until ``open()`` has run; set by every subsequent open on this instance.
    private(set) var lastOpenWALCheckpoint: WALCheckpoint?

    private let dbPath: String
    private var connection: SQLiteConnection?
    private let logger = Logger(label: "ocoreai.sqlite")

    /// Path description for logging
    nonisolated var dbPathDescription: String {
        dbPath
    }

    /// Default database path. Cross-platform (macOS/iOS/iPadOS).
    /// `OCOREAI_DATA_DIR` env override (same pattern as `OCOREAI_MODELS_DIR`,
    /// ModelStore.swift:56) > platform default. The env gate is what lets a
    /// live-inference regression harness run a real server end-to-end without
    /// touching the operator's production `ocoreai.sqlite`. Without it every
    /// `sessionID`-routed API request writes into the live DB (R2b lesson:
    /// manual post-hoc cleanup is error-prone). Empty/unset → platform default.
    static let defaultPath: String = resolveDefaultPath(ProcessInfo.processInfo.environment)

    /// Pure path resolution (seam for exact-value tests. Decoupled from
    /// process env so tests are deterministic regardless of suite order).
    static func resolveDefaultPath(_ env: [String: String]) -> String {
        if let override = env["OCOREAI_DATA_DIR"], !override.isEmpty {
            let baseDir = (override as NSString).expandingTildeInPath
            try? FileManager.default.createDirectory(
                atPath: baseDir, withIntermediateDirectories: true)
            return (baseDir as NSString).appendingPathComponent("ocoreai.sqlite")
        }
        let baseDir: String
        if let supportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first?.appendingPathComponent("ocoreai/data") {
            baseDir = supportURL.path
        } else if let cacheURL = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask,
        ).first?.appendingPathComponent("ocoreai/data") {
            baseDir = cacheURL.path
        } else {
            // Last resort. Use temp directory
            baseDir = (NSTemporaryDirectory() as NSString).appendingPathComponent("ocoreai/data")
        }
        try? FileManager.default.createDirectory(atPath: baseDir, withIntermediateDirectories: true)
        return (baseDir as NSString).appendingPathComponent("ocoreai.sqlite")
    }

    /// Create store at the given path. The default is `resolveDefaultPath`'s ladder
    /// (`OCOREAI_DATA_DIR` → Application Support → Caches → temp), measured 12-09 from a
    /// live `serve` log line, not `~/.ocoreai` (that directory holds `config.yaml` and
    /// `models/` only; its 0-byte `ocoreai.db` is an October orphan no code path opens).
    init(path: String = SQLiteStore.defaultPath) {
        dbPath = path
    }

    /// Open the database connection and ensure schema is current.
    func open() throws {
        guard connection == nil else { return }

        var dbPtr: OpaquePointer?
        let result =
            (dbPath as NSString).utf8String.map {
                _open_v2(
                    $0, &dbPtr, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
                    nil)
            } ?? SQLITE_OK

        guard result == SQLITE_OK else {
            if let ptr = dbPtr { _ = _close(ptr) }
            throw SQLiteError.connectionFailed(detail: "sqlite3_open error: \(result)")
        }
        guard let ptr = dbPtr else {
            throw SQLiteError.connectionFailed(detail: "sqlite3_open returned no handle")
        }
        let conn = SQLiteConnection(ptr)
        var opened = false
        // The local wrapper owns ptr on every exit; a failed migration must not
        // leave connection non-nil and make the next open a no-op.
        defer {
            if !opened {
                connection = nil
                lastOpenWALCheckpoint = nil
            }
        }

        // PRAGMAs, `busy_timeout` must be the *first* statement, because everything below it
        // either contends with another connection or is guarded by the timeout. Measured 10-20 on
        // macOS' system libsqlite3, two connections on one file, the writer holding
        // `BEGIN IMMEDIATE` and committing 300 ms later (pinned by
        // Tests/ocoreaiTests/SQLiteOpenBusyTimeoutTests.swift):
        //  * `wal_checkpoint(TRUNCATE)` reports contention in column 0 of its result row, not as
        //     an error code: at timeout=0 it answers busy=1/log=2 in ~4 ms and leaves the WAL to
        //     grow, unnoticed; with the timeout in force it waits for the writer (262 ms) and
        //     truncates (busy=0).
        //  * `journal_mode=WAL` is a no-op row in the steady state (the file is already WAL).
        //     Converting a database that is *not* in WAL mode while another connection holds a
        //     transaction is refused with SQLITE_BUSY immediately, and the timeout does not turn
        //     that into a wait (`PRAGMA busy_timeout` reads back 5000 either way), so refusing to
        //     retry it here is a measured limit, not an oversight; see CHANGELOG 10-20(续21).
        try SQLiteStore.exec(
            sql: "PRAGMA busy_timeout=\(SQLiteStore.walBusyTimeoutMilliseconds);", db: ptr)
        try SQLiteStore.exec(sql: "PRAGMA journal_mode=WAL;", db: ptr)
        try SQLiteStore.exec(sql: "PRAGMA foreign_keys=ON;", db: ptr)
        let checkpoint = try SQLiteStore.walCheckpointTruncate(db: ptr)
        lastOpenWALCheckpoint = checkpoint
        if checkpoint.busy {
            // Not fatal: SQLite auto-checkpoints on later writes. Stated, not swallowed. A WAL
            // that never truncates is a growing file nobody reported.
            logger.warning(
                """
                wal_checkpoint(TRUNCATE) skipped at open: another connection held the WAL for \
                \(checkpoint.statementMs)ms of a \(SQLiteStore.walBusyTimeoutMilliseconds)ms budget \
                (log=\(checkpoint.logPages) checkpointed=\(checkpoint.checkpointedPages) db=\(dbPath))
                """
            )
        }
        try SQLiteStore.exec(sql: "PRAGMA page_size=4096;", db: ptr)

        connection = conn
        try ensureSchema(db: ptr)
        opened = true
    }

    /// Close the database connection.
    func close() {
        connection = nil
    }

    /// Execute a SQL statement (DML/DDL).
    func execute(sql: String, parameters: [AnyHashable]? = nil) async throws {
        guard let conn = connection else { throw SQLiteError.notConnected }
        try Self.exec(sql: sql, parameters: parameters, db: conn.pointer)
    }

    /// Copy a session's messages and rebuild the destination metadata in one transaction.
    func copyTranscript(
        from sourceSessionID: Int64, to destinationSessionID: Int64, updatedAt: Int64
    ) async throws {
        guard let conn = connection else { throw SQLiteError.notConnected }
        let db = conn.pointer
        try Self.exec(sql: "BEGIN IMMEDIATE", db: db)
        do {
            try Self.exec(
                sql: """
                    INSERT INTO messages (
                        session_id, role, content, created_at, token_count,
                        tool_calls, reasoning, truncated, interrupted, embed_vector
                    )
                    SELECT ?, role, content, created_at, token_count,
                           tool_calls, reasoning, truncated, interrupted, embed_vector
                    FROM messages
                    WHERE session_id = ?
                    ORDER BY id
                    """,
                parameters: [destinationSessionID, sourceSessionID], db: db)
            try Self.exec(
                sql: """
                    UPDATE sessions
                    SET message_count = (
                            SELECT COUNT(*) FROM messages WHERE session_id = ?
                        ),
                        token_count = (
                            SELECT COALESCE(SUM(token_count), 0)
                            FROM messages WHERE session_id = ?
                        ),
                        summary = (SELECT summary FROM sessions WHERE id = ?),
                        updated_at = ?
                    WHERE id = ?
                    """,
                parameters: [
                    destinationSessionID, destinationSessionID, sourceSessionID, updatedAt,
                    destinationSessionID,
                ], db: db)
            try Self.exec(sql: "COMMIT", db: db)
        } catch {
            do {
                try Self.exec(sql: "ROLLBACK", db: db)
            } catch {
                logger.warning("Failed to roll back transcript copy: \(error.localizedDescription)")
            }
            throw error
        }
    }

    /// Execute a parameterized query returning a single SQLite-safe value (Sendable across actors).
    func scalarQuery(sql: String, parameters: [AnyHashable]? = nil) async throws -> SendableValue? {
        guard let conn = connection else { throw SQLiteError.notConnected }
        let raw = try Self.scalarQ(sql: sql, parameters: parameters, db: conn.pointer)
        return Self.wrap(raw)
    }

    /// Execute a parameterized query returning multiple rows (Sendable across actors).
    func query(_ sql: String, parameters: [AnyHashable]? = nil) async throws -> [[String:
        SendableValue]]
    {
        guard let conn = connection else { throw SQLiteError.notConnected }
        let raw = try Self.query(sql: sql, parameters: parameters, db: conn.pointer)
        return Self.wrapRows(raw)
    }

    // MARK: - Helpers

    /// Wrap raw column values in a Sendable container for cross-actor safety.
    @inline(__always)
    private static func wrap(_ value: Any?) -> SendableValue? {
        guard let v = value else { return nil }
        switch v {
        case let x as Int64: return .integer(x)
        case let x as Int: return .integer(Int64(x))
        case let x as UInt64: return .integer(Int64(truncatingIfNeeded: x))
        case let x as Double: return .float(x)
        case let x as Float: return .float(Double(x))
        case let x as String: return .text(x)
        case let x as Data: return .blob(x)
        case is NSNull: return .null
        default: return .null
        }
    }

    /// Wrap rows: [[String: Any]] -> [[String: SendableValue]] for safe cross-actor return.
    private static func wrapRows(_ rows: [[String: Any]]) -> [[String: SendableValue]] {
        rows.map { row in
            row.mapValues { Self.wrap($0) ?? .null }
        }
    }

    /// Check if sqlite3 result code indicates an error
    private static func isErr(_ code: CInt) -> Bool {
        code != SQLITE_OK && code != SQLITE_ROW && code != SQLITE_DONE
    }

    /// Get error message string from database handle
    private static func errMsg(_ db: OpaquePointer) -> String {
        if let msgPtr = _errmsg(db) { return String(cString: msgPtr) }
        return "sqlite3 error (no message)"
    }

    /// Prepare a statement with optional parameter binding
    private static func prepare(sql: String, params: [AnyHashable]? = nil, db: OpaquePointer) throws
        -> OpaquePointer?
    {
        var stmt: OpaquePointer?
        let code =
            (sql as NSString).utf8String.map { _prepare_v2(db, $0, -1, &stmt, nil) } ?? SQLITE_OK

        guard !isErr(code) else {
            throw SQLiteError.queryFailed(detail: errMsg(db))
        }

        guard let s = stmt else { return nil }

        do {
            let expected = Int(_parameter_count(s))
            if let params {
                guard params.count == expected else {
                    throw SQLiteError.queryFailed(
                        detail:
                            "parameter count mismatch: expected \(expected), got \(params.count)")
                }
                for (i, val) in params.enumerated() {
                    let bindCode = bind(val, to: s, at: CInt(i + 1))
                    guard bindCode == SQLITE_OK else {
                        throw SQLiteError.queryFailed(detail: errMsg(db))
                    }
                }
            } else if expected != 0 {
                throw SQLiteError.queryFailed(
                    detail: "parameter count mismatch: expected \(expected), got 0")
            }
            return s
        } catch {
            _ = _finalize(s)
            throw error
        }
    }

    private static func bindText(_ text: String, to stmt: OpaquePointer, at idx: CInt) -> CInt {
        guard let utf = (text as NSString).utf8String else { return SQLITE_ERROR }
        guard let count = CInt(exactly: text.utf8.count) else { return SQLITE_TOOBIG }
        return _bind_text(stmt, idx, utf, count, SQLITE_TRANSIENT)
    }

    private static func bindBlob(_ blob: Data, to stmt: OpaquePointer, at idx: CInt) -> CInt {
        guard let count = CInt(exactly: blob.count) else { return SQLITE_TOOBIG }
        // A non-null pointer with length zero is an empty BLOB, not SQL NULL.
        let storage = blob.isEmpty ? Data(repeating: 0, count: 1) : blob
        return storage.withUnsafeBytes { rawPtr in
            _bind_blob(stmt, idx, rawPtr.baseAddress, count, SQLITE_TRANSIENT)
        }
    }

    /// Bind a Swift value to a sqlite3 parameter position
    private static func bind(_ value: AnyHashable, to stmt: OpaquePointer, at idx: CInt) -> CInt {
        if let intVal = value as? Int64 {
            return _bind_int64(stmt, idx, intVal)
        } else if let doubleVal = value as? Double {
            return _bind_double(stmt, idx, doubleVal)
        } else if let textVal = value as? String {
            return bindText(textVal, to: stmt, at: idx)
        } else if let blobVal = value as? Data {
            return bindBlob(blobVal, to: stmt, at: idx)
        } else {
            let fallingStr = String(describing: value)
            return bindText(fallingStr, to: stmt, at: idx)
        }
    }

    /// Extract a column value from a row by type
    private static func colVal(stmt: OpaquePointer, col: CInt, type: CInt, db: OpaquePointer) throws
        -> Any?
    {
        switch type {
        case SQLITE_INTEGER:
            return _column_int64(stmt, col)
        case SQLITE_FLOAT:
            return _column_double(stmt, col)
        case SQLITE_TEXT:
            let len = Int(_column_bytes(stmt, col))
            if len == 0 { return "" }
            guard let txt = _column_text(stmt, col) else {
                throw SQLiteError.queryFailed(
                    detail: "SQLite text pointer missing (\(len) bytes): \(errMsg(db))")
            }
            let bytes = UnsafeRawPointer(txt).assumingMemoryBound(to: UInt8.self)
            return String(
                decoding: UnsafeBufferPointer(start: bytes, count: len), as: UTF8.self)
        case SQLITE_BLOB:
            let len = Int(_column_bytes(stmt, col))
            if len == 0 { return Data() }
            guard let blob = _column_blob(stmt, col) else {
                throw SQLiteError.queryFailed(
                    detail: "SQLite blob pointer missing (\(len) bytes): \(errMsg(db))")
            }
            return Data(bytes: blob, count: len)
        case SQLITE_NULL:
            return nil
        default:
            return nil
        }
    }

    /// How long an open-time statement waits for another connection before giving up.
    static let walBusyTimeoutMilliseconds = 5000

    /// `PRAGMA wal_checkpoint(TRUNCATE)` with its three result columns read.
    ///
    /// Contention here is a *value*, not an error code (busy is column 0 of the returned row), so
    /// this bypasses ``exec``, which would call a refused truncation a success.
    private static func walCheckpointTruncate(db: OpaquePointer) throws -> WALCheckpoint {
        guard let stmt = try prepare(sql: "PRAGMA wal_checkpoint(TRUNCATE);", db: db) else {
            return WALCheckpoint(busy: false, logPages: 0, checkpointedPages: 0, statementMs: 0)
        }
        defer { _ = _finalize(stmt) }
        let started = DispatchTime.now()
        let stepped = _step(stmt)
        let statementMs =
            Int(
                (started.uptimeNanoseconds.distance(to: DispatchTime.now().uptimeNanoseconds))
                    / 1_000_000)
        guard stepped == SQLITE_ROW else {
            throw SQLiteError.queryFailed(detail: errMsg(db))
        }
        return WALCheckpoint(
            busy: _column_int64(stmt, 0) != 0,
            logPages: Int(_column_int64(stmt, 1)),
            checkpointedPages: Int(_column_int64(stmt, 2)),
            statementMs: statementMs)
    }

    /// Execute DML/DDL
    private static func exec(sql: String, parameters: [AnyHashable]? = nil, db: OpaquePointer)
        throws
    {
        guard let stmt = try prepare(sql: sql, params: parameters, db: db) else { return }
        defer { _ = _finalize(stmt) }
        while true {
            let result = _step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw SQLiteError.executionFailed(detail: errMsg(db))
            }
        }
    }

    /// Fetch single scalar value
    private static func scalarQ(sql: String, parameters: [AnyHashable]? = nil, db: OpaquePointer)
        throws -> Any?
    {
        guard let stmt = try prepare(sql: sql, params: parameters, db: db) else { return nil }
        defer { _ = _finalize(stmt) }
        let stepped = _step(stmt)
        guard stepped == SQLITE_ROW || stepped == SQLITE_DONE else {
            throw SQLiteError.queryFailed(detail: errMsg(db))
        }
        guard stepped == SQLITE_ROW else { return nil }
        let type = _column_type(stmt, 0)
        return try colVal(stmt: stmt, col: 0, type: type, db: db)
    }

    /// Fetch multiple rows
    private static func query(sql: String, parameters: [AnyHashable]? = nil, db: OpaquePointer)
        throws -> [[String: Any]]
    {
        guard let stmt = try prepare(sql: sql, params: parameters, db: db) else { return [] }
        defer { _ = _finalize(stmt) }

        let colCount = Int(_column_count(stmt))
        var results: [[String: Any]] = []

        while true {
            let stepped = _step(stmt)
            if stepped == SQLITE_DONE { break }
            guard stepped == SQLITE_ROW else {
                throw SQLiteError.queryFailed(detail: errMsg(db))
            }
            var row: [String: Any] = [:]
            for i in 0 ..< colCount {
                let ci = CInt(i)
                guard let namePtr = _column_name(stmt, ci) else { continue }
                let name = String(cString: namePtr)
                let type = _column_type(stmt, ci)
                if let val = try colVal(stmt: stmt, col: ci, type: type, db: db) {
                    row[name] = val
                }
            }
            results.append(row)
        }

        return results
    }

    // MARK: - Schema

    private func ensureSchema(db: OpaquePointer) throws {
        try Self.exec(
            sql: """
                CREATE TABLE IF NOT EXISTS sessions (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    model_id TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    message_count INTEGER DEFAULT 0,
                    token_count INTEGER DEFAULT 0,
                    summary TEXT,
                    ttl_days INTEGER DEFAULT 180
                );
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TABLE IF NOT EXISTS messages (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    role TEXT NOT NULL CHECK(role IN ('user', 'assistant', 'system', 'tool')),
                    content TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    token_count INTEGER DEFAULT 0,
                    tool_calls TEXT,
                    reasoning TEXT,
                    truncated INTEGER NOT NULL DEFAULT 0,
                    interrupted INTEGER NOT NULL DEFAULT 0,
                    embed_vector BLOB
                );
                """, db: db)

        try Self.exec(
            sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
                    session_id UNINDEXED,
                    content,
                    content='messages',
                    content_rowid='id'
                );
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
                    INSERT INTO messages_fts(rowid, session_id, content)
                    VALUES (new.id, new.session_id, new.content);
                END;
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
                    INSERT INTO messages_fts(messages_fts, rowid, session_id, content)
                    VALUES ('delete', old.id, old.session_id, old.content);
                END;
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE ON messages BEGIN
                    INSERT INTO messages_fts(messages_fts, rowid, session_id, content)
                    VALUES ('delete', old.id, old.session_id, old.content);
                    INSERT INTO messages_fts(rowid, session_id, content)
                    VALUES (new.id, new.session_id, new.content);
                END;
                """, db: db)

        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_messages_session_id ON messages(session_id);",
            db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_messages_created_at ON messages(created_at);",
            db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_sessions_model_id ON sessions(model_id);", db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_sessions_updated_at ON sessions(updated_at);",
            db: db)

        // Session worktree binding (codex new_worktree parity): a session's
        // worktree directory persists across restarts. `CREATE TABLE IF NOT
        // EXISTS` leaves the column absent in pre-existing DBs, so add it when
        // missing. Note: the system libsqlite3 on this platform rejects
        // `ADD COLUMN IF NOT EXISTS` (syntax error), so probe `table_info`
        // first and issue a plain `ADD COLUMN` conditionally.
        let sessionsCols = try Self.query(
            sql: "PRAGMA table_info(sessions);", parameters: nil, db: db)
        let hasWorkspaceDir =
            sessionsCols.contains { ($0["name"] as? String) == "workspace_directory" }
        if !hasWorkspaceDir {
            try Self.exec(
                sql: "ALTER TABLE sessions ADD COLUMN workspace_directory TEXT;", db: db)
        }
        // Project container (Bionic IA parity, CHANGELOG 4c1b4ad):
        // "A project keeps related sessions and files together." A project
        // owns a name, an opt-in coding folder (`Allow coding` toggle) and
        // many sessions; sessions inherit the folder as workspace_directory
        // (verified chain into ExecTools.effectiveCwd / FileTools.resolve).
        // Same probe-then-ADD pattern (system libsqlite3 rejects
        // `ADD COLUMN IF NOT EXISTS`).
        let hasProjectId =
            sessionsCols.contains { ($0["name"] as? String) == "project_id" }
        if !hasProjectId {
            try Self.exec(
                sql: "ALTER TABLE sessions ADD COLUMN project_id INTEGER;", db: db)
        }
        try Self.exec(
            sql: "CREATE TABLE IF NOT EXISTS projects (\n"
                + "    id INTEGER PRIMARY KEY AUTOINCREMENT,\n"
                + "    name TEXT NOT NULL,\n"
                + "    folder_path TEXT,\n"
                + "    allow_coding INTEGER NOT NULL DEFAULT 0,\n"
                + "    created_at REAL NOT NULL,\n"
                + "    updated_at REAL NOT NULL\n"
                + ");",
            db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_sessions_project_id ON sessions(project_id);",
            db: db)

        // Conversation identity (CHANGELOG 10-21): the HTTP face gets a *client* key
        // (`session_id`. A UUID, a `PROBE-…` string), while `sessions.id` is a row id the
        // client can never obtain (`/sessions` is read-only, there is no POST). Without a
        // column to hold the client's key, every request had to create its own session row:
        // three turns on one conversation key made three sessions, so memory, FTS and the
        // GUI session list saw one snapshot per request instead of one conversation.
        // Same probe-then-ADD pattern as `workspace_directory`.
        let hasExternalKey =
            sessionsCols.contains { ($0["name"] as? String) == "external_key" }
        if !hasExternalKey {
            try Self.exec(
                sql: "ALTER TABLE sessions ADD COLUMN external_key TEXT;", db: db)
        }
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_sessions_external_key ON sessions(external_key);",
            db: db)

        // Reasoning trace persistence (codex #46711 parity): assistant messages
        // carry their reasoning/thinking text so a re-opened session shows the
        // SAME reasoning the live stream rendered instead of silently dropping
        // it. Same probe-then-ADD pattern as workspace_directory (the system
        // libsqlite3 on this platform rejects `ADD COLUMN IF NOT EXISTS`).
        let messagesCols = try Self.query(
            sql: "PRAGMA table_info(messages);", parameters: nil, db: db)
        let hasReasoning =
            messagesCols.contains { ($0["name"] as? String) == "reasoning" }
        if !hasReasoning {
            try Self.exec(
                sql: "ALTER TABLE messages ADD COLUMN reasoning TEXT;", db: db)
        }

        // Budget-truncation persistence. `.truncatedByBudget` is the user's only signal that
        // an answer was cut before finishing, and it lived only in the live transcript: reopen
        // the session and a cut answer read as a finished one. Probe-then-ADD, as above.
        let hasTruncated =
            messagesCols.contains { ($0["name"] as? String) == "truncated" }
        if !hasTruncated {
            try Self.exec(
                sql: "ALTER TABLE messages ADD COLUMN truncated INTEGER NOT NULL DEFAULT 0;",
                db: db)
        }

        // Cancelled-turn persistence. `ChatMessage.interrupted` is the live marker that
        // a turn ended before it finished, and `cleanMessages` filters those rows out of
        // the model's context; neither survived a re-open, so a cancelled turn read as
        // a completed one and its partial text re-entered the context. Probe-then-ADD,
        // as above; same shape as `truncated`.
        let hasInterrupted =
            messagesCols.contains { ($0["name"] as? String) == "interrupted" }
        if !hasInterrupted {
            try Self.exec(
                sql: "ALTER TABLE messages ADD COLUMN interrupted INTEGER NOT NULL DEFAULT 0;",
                db: db)
        }

        // Plan 任务态 checkpoint（Recover 片 1：update_plan 快照持久化，重启可恢复面板态）
        // 多行历史 = 可见的任务推进轨迹；消费面取最近一条（updated_at DESC）。
        try Self.exec(
            sql: """
                CREATE TABLE IF NOT EXISTS plans (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    items_json TEXT NOT NULL,
                    explanation TEXT,
                    updated_at INTEGER NOT NULL
                );
                """, db: db)
        try Self.exec(
            sql:
                "CREATE INDEX IF NOT EXISTS idx_plans_session_updated ON plans(session_id, updated_at);",
            db: db)

        // Verify 段 P0：工具调用审计 trace 持久化。
        // 内存环（AuditTrail）是快路径；audit_traces = 合规级耐久性（System
        // 页跨会话/跨重启读回）。全局合规面 → 不挂 session（独立于 sessions
        // 生命周期），retention 由 `AuditTrail.persistEntry` 按 retentionDays 清除。
        try Self.exec(
            sql: """
                CREATE TABLE IF NOT EXISTS audit_traces (
                    id TEXT PRIMARY KEY,
                    timestamp_ms INTEGER NOT NULL,
                    caller TEXT NOT NULL,
                    tool_name TEXT NOT NULL,
                    toolset TEXT NOT NULL,
                    arguments_json TEXT NOT NULL,
                    status TEXT NOT NULL,
                    result_summary TEXT NOT NULL,
                    duration_ms REAL NOT NULL,
                    trace_id TEXT NOT NULL
                );
                """, db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_audit_traces_ts ON audit_traces(timestamp_ms);",
            db: db)

        // Structured memory events. Six-element knowledge model (方案 B 单层)
        // 时间(timestamp), 地点(context), 人物(entities), 起因(cause), 经过(process), 结果(result)
        // SET NULL on session delete. Events survive session TTL as permanent memory
        // memory_type drives retention: transient=purge, pattern/fact/preference=long-lived
        try Self.exec(
            sql: """
                CREATE TABLE IF NOT EXISTS memory_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id INTEGER REFERENCES sessions(id) ON DELETE SET NULL,
                    timestamp INTEGER NOT NULL,
                    context TEXT NOT NULL,
                    entities TEXT,
                    cause TEXT,
                    process TEXT,
                    result TEXT,
                    resolution TEXT DEFAULT 'unresolved' CHECK(resolution IN ('resolved', 'workaround', 'unresolved')),
                    memory_type TEXT DEFAULT 'transient' CHECK(memory_type IN ('transient', 'pattern', 'fact', 'preference')),
                    dedup_key TEXT NOT NULL DEFAULT '',
                    confidence REAL DEFAULT 0.8 CHECK(confidence >= 0.0 AND confidence <= 1.0),
                    tags TEXT
                );
                """, db: db)

        try Self.exec(
            sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS memory_events_fts USING fts5(
                    session_id UNINDEXED,
                    cause,
                    process,
                    result,
                    content='memory_events',
                    content_rowid='id'
                );
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS memory_events_ai AFTER INSERT ON memory_events BEGIN
                    INSERT INTO memory_events_fts(rowid, session_id, cause, process, result)
                    VALUES (new.id, new.session_id, new.cause, new.process, new.result);
                END;
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS memory_events_ad AFTER DELETE ON memory_events BEGIN
                    INSERT INTO memory_events_fts(memory_events_fts, rowid, session_id, cause, process, result)
                    VALUES ('delete', old.id, old.session_id, old.cause, old.process, old.result);
                END;
                """, db: db)

        try Self.exec(
            sql: """
                CREATE TRIGGER IF NOT EXISTS memory_events_au AFTER UPDATE ON memory_events BEGIN
                    INSERT INTO memory_events_fts(memory_events_fts, rowid, session_id, cause, process, result)
                    VALUES ('delete', old.id, old.session_id, old.cause, old.process, old.result);
                    INSERT INTO memory_events_fts(rowid, session_id, cause, process, result)
                    VALUES (new.id, new.session_id, new.cause, new.process, new.result);
                END;
                """, db: db)

        try Self.exec(
            sql:
                "CREATE INDEX IF NOT EXISTS idx_memory_events_session ON memory_events(session_id);",
            db: db)
        try Self.exec(
            sql:
                "CREATE INDEX IF NOT EXISTS idx_memory_events_timestamp ON memory_events(timestamp);",
            db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_memory_events_context ON memory_events(context);",
            db: db)
        try Self.exec(
            sql: "CREATE INDEX IF NOT EXISTS idx_memory_events_type ON memory_events(memory_type);",
            db: db)
        try Self.exec(
            sql:
                "CREATE INDEX IF NOT EXISTS idx_memory_events_confidence ON memory_events(confidence);",
            db: db)
        try Self.exec(
            sql:
                "CREATE UNIQUE INDEX IF NOT EXISTS idx_memory_events_dedup ON memory_events(dedup_key);",
            db: db)
    }
}

/// Type-safe enum representing SQLite column values.
///
/// Replaces the previous ``@unchecked Sendable`` wrapper because every stored
/// case member (`Int64`, `Double`, `String`, `Data`) is itself `Sendable`,
/// allowing the Swift compiler to verify cross-actor safety automatically.
///
/// The set of cases mirrors SQLite's five column types:
/// - ``integer`` → SQLITE_INTEGER
/// - ``float``   → SQLITE_FLOAT
/// - ``text``   → SQLITE_TEXT
/// - ``blob``      → SQLITE_BLOB
/// - ``null``      → SQLITE_NULL
///
/// Consumers switch on the enum (or use the convenience `as*` computed
/// properties) to extract the strongly-typed value, no `as?` runtime casts needed.
public enum SendableValue: Sendable {
    case integer(Int64)
    case float(Double)
    case text(String)
    case blob(Data)
    case null

    // MARK: - Failable init for backward compatibility with `wrap()` / `wrapRows()`

    /// Construct from any `SQLite` scalar (`Int64`, `Double`, `String`, `Data`, `nil`).
    /// - Note: Prefer type-switching the query result directly rather than
    ///   routing through this raw-value initializer.
    @_disfavoredOverload
    init(rawValue value: Any) {
        switch value {
        case let v as Int64:
            self = .integer(v)
        case let v as Int:
            self = .integer(Int64(v))
        case let v as UInt64:
            self = .integer(Int64(truncatingIfNeeded: v))
        case let v as Double:
            self = .float(v)
        case let v as Float:
            self = .float(Double(v))
        case let v as String:
            self = .text(v)
        case let v as Data:
            self = .blob(v)
        case is NSNull:
            self = .null
        default:
            // Defensive fallback. SQLite never produces this path, but
            // we must handle the non-exhaustive switch for type-safety.
            self = .null
        }
    }

    // MARK: - Convenience casting (preserves backward compatibility)

    /// Extract as ``Int64`` if this is the ``integer`` case.
    var asInt64: Int64? {
        if case .integer(let v) = self { return v }
        return nil
    }

    /// Extract as ``Double`` if this is the ``float`` case.
    var asDouble: Double? {
        if case .float(let v) = self { return v }
        return nil
    }

    /// Extract as ``String`` if this is the ``text`` case.
    var asString: String? {
        if case .text(let v) = self { return v }
        return nil
    }

    /// Extract as ``Data`` if this is the ``blob`` case.
    var asData: Data? {
        if case .blob(let v) = self { return v }
        return nil
    }

    /// Legacy accessor for backward compatibility with ``rawValue`` casts used in
    /// ``SessionModel`` (`messageCount`, `tokenCount`, `ttlDays`).
    ///
    /// - Note: Prefer switching on ``SendableValue`` cases or using the
    ///   convenience ``asInt64``, ``asDouble``, ``asString``, ``asData`` properties.
    var rawValue: Any {
        switch self {
        case .integer(let v): v
        case .float(let v): v
        case .text(let v): v
        case .blob(let v): v
        case .null: NSNull()
        }
    }
}

// MARK: - SQLite Error Type

enum SQLiteError: Error {
    case notConnected
    case connectionFailed(detail: String)
    case queryFailed(detail: String)
    case executionFailed(detail: String)
    case schemaMigrationFailed(detail: String)
}

extension SQLiteError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notConnected: "SQLite database not connected"
        case .connectionFailed(let detail): "Connection failed: \(detail)"
        case .queryFailed(let detail): "Query failed: \(detail)"
        case .executionFailed(let detail): "Execution failed: \(detail)"
        case .schemaMigrationFailed(let detail): "Schema migration failed: \(detail)"
        }
    }
}
