import Foundation
import SQLite3

public struct SQLiteError: Error, LocalizedError, Sendable {
    public let code: Int32
    public let message: String
    public var errorDescription: String? { "SQLite(\(code)): \(message)" }
}

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 轻量级、零外部依赖的系统 libsqlite3 线程安全封装（WAL + FTS5 + BLOB 向量 + 事务日志 Schema）。
public final class SQLiteDatabase: @unchecked Sendable {

    public enum BindValue: Sendable {
        case text(String)
        case int(Int64)
        case double(Double)
        case blob(Data)
        case null
    }

    public let databaseURL: URL
    private let queue = DispatchQueue(label: "com.gotoo.sqlite")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var db: OpaquePointer?
    private var transactionDepth: Int = 0
    private var savepointCounter: Int = 0
    private var topLevelTransactionCountStorage: Int = 0
    private let maxCachedStatements = 64
    private var statementCache: [String: OpaquePointer] = [:]
    private var queryExecutionCount: Int = 0

    internal var debugQueryCount: Int {
        withLock { queryExecutionCount }
    }

    internal func resetDebugQueryCount() {
        withLock { queryExecutionCount = 0 }
    }

    internal var topLevelTransactionCount: Int {
        withLock { topLevelTransactionCountStorage }
    }

    public static var defaultDatabaseURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return
            base
            .appendingPathComponent("Gotoo", isDirectory: true)
            .appendingPathComponent("Index", isDirectory: true)
            .appendingPathComponent("gotoo-ai.sqlite")
    }

    public init(url: URL = SQLiteDatabase.defaultDatabaseURL) throws {
        self.databaseURL = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "无法打开 SQLite 数据库"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteError(code: rc, message: msg)
        }
        self.db = opened
        queue.setSpecific(key: queueKey, value: true)
        sqlite3_busy_timeout(opened, 5000)

        try executeUnchecked("PRAGMA journal_mode = WAL;")
        try executeUnchecked("PRAGMA synchronous = NORMAL;")
        try executeUnchecked("PRAGMA foreign_keys = ON;")
        try executeUnchecked("PRAGMA temp_store = MEMORY;")
        try executeUnchecked("PRAGMA cache_size = -8192;")
        try migrateSchema()
    }

    deinit {
        withLock {
            for stmt in statementCache.values {
                sqlite3_finalize(stmt)
            }
            statementCache.removeAll()
            if let db {
                sqlite3_close_v2(db)
                self.db = nil
            }
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    private func migrateSchema() throws {
        let schemaSQL = """
            CREATE TABLE IF NOT EXISTS indexed_files (
                file_id         INTEGER PRIMARY KEY AUTOINCREMENT,
                path            TEXT NOT NULL UNIQUE,
                inode           INTEGER NOT NULL,
                parent_path     TEXT NOT NULL,
                file_name       TEXT NOT NULL,
                ext             TEXT NOT NULL,
                size_bytes      INTEGER NOT NULL,
                modified_at     REAL NOT NULL,
                content_hash    TEXT,
                kind            TEXT NOT NULL,
                ocr_text        TEXT,
                summary_brief   TEXT,
                indexed_at      REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_indexed_files_parent ON indexed_files(parent_path);
            CREATE INDEX IF NOT EXISTS idx_indexed_files_modified_at ON indexed_files(modified_at DESC);

            CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
                file_name,
                path_tokens,
                extracted_text,
                finder_comment,
                tokenize='unicode61 remove_diacritics 2'
            );

            CREATE TABLE IF NOT EXISTS file_embeddings (
                file_id         INTEGER NOT NULL REFERENCES indexed_files(file_id) ON DELETE CASCADE,
                chunk_index     INTEGER NOT NULL,
                model_id        TEXT NOT NULL,
                dim             INTEGER NOT NULL,
                vector_blob     BLOB NOT NULL,
                PRIMARY KEY (file_id, chunk_index, model_id)
            );

            CREATE INDEX IF NOT EXISTS idx_file_embeddings_model ON file_embeddings(model_id, file_id);

            CREATE TABLE IF NOT EXISTS visual_prints (
                file_id         INTEGER PRIMARY KEY REFERENCES indexed_files(file_id) ON DELETE CASCADE,
                revision        INTEGER NOT NULL,
                pixel_width     INTEGER NOT NULL,
                pixel_height    INTEGER NOT NULL,
                print_blob      BLOB NOT NULL
            );

            CREATE TABLE IF NOT EXISTS transactions (
                tx_id           TEXT PRIMARY KEY,
                origin          TEXT NOT NULL,
                title           TEXT NOT NULL,
                created_at      REAL NOT NULL,
                status          TEXT NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_transactions_created_at ON transactions(created_at DESC);

            CREATE TABLE IF NOT EXISTS transaction_ops (
                op_id           INTEGER PRIMARY KEY AUTOINCREMENT,
                tx_id           TEXT NOT NULL REFERENCES transactions(tx_id) ON DELETE CASCADE,
                seq             INTEGER NOT NULL,
                op_kind         TEXT NOT NULL,
                src_path        TEXT,
                dst_path        TEXT,
                trashed_path    TEXT,
                prev_metadata   TEXT,
                rolled_back     INTEGER NOT NULL DEFAULT 0
            );

            CREATE INDEX IF NOT EXISTS idx_tx_ops_tx ON transaction_ops(tx_id, seq);
            CREATE INDEX IF NOT EXISTS idx_tx_ops_trashed_path ON transaction_ops(trashed_path, op_id DESC) WHERE trashed_path IS NOT NULL;

            CREATE TABLE IF NOT EXISTS watch_rules (
                rule_id         TEXT PRIMARY KEY,
                name            TEXT NOT NULL,
                natural_prompt  TEXT NOT NULL,
                watch_dir       TEXT NOT NULL,
                compiled_ast    TEXT NOT NULL,
                execution_mode  TEXT NOT NULL,
                enabled         INTEGER NOT NULL DEFAULT 1,
                created_at      REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_watch_rules_created_at ON watch_rules(created_at DESC);

            CREATE TABLE IF NOT EXISTS pending_inbox_items (
                item_id         TEXT PRIMARY KEY,
                rule_id         TEXT NOT NULL,
                rule_name       TEXT NOT NULL,
                matched_path    TEXT NOT NULL UNIQUE,
                plan_json       TEXT NOT NULL,
                created_at      REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_pending_inbox_created_at ON pending_inbox_items(created_at DESC);

            CREATE TABLE IF NOT EXISTS auto_inbox_non_match_cache (
                rule_id             TEXT NOT NULL,
                file_path           TEXT NOT NULL,
                file_size           INTEGER NOT NULL,
                modified_at         REAL NOT NULL,
                keywords_signature  TEXT NOT NULL,
                evaluated_at        REAL NOT NULL,
                PRIMARY KEY (rule_id, file_path)
            );

            CREATE INDEX IF NOT EXISTS idx_auto_inbox_non_match_rule ON auto_inbox_non_match_cache(rule_id);
            """
        try executeBatch(schemaSQL)
        try ensureColumnExists(table: "transaction_ops", column: "rolled_back", definition: "INTEGER NOT NULL DEFAULT 0")
        try ensureColumnExists(table: "indexed_files", column: "ctime", definition: "REAL NOT NULL DEFAULT 0")
    }

    private func ensureColumnExists(table: String, column: String, definition: String) throws {
        let existing = try query("PRAGMA table_info(\(table));") { $0.text(1) ?? "" }
        if !existing.contains(column) {
            try executeBatch("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    public func executeBatch(_ sql: String) throws {
        try withLock {
            try executeUnchecked(sql)
        }
    }

    private func executeUnchecked(_ sql: String) throws {
        guard let db else { throw SQLiteError(code: SQLITE_MISUSE, message: "数据库已关闭") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try withLock {
            if transactionDepth == 0 {
                try executeUnchecked("BEGIN IMMEDIATE TRANSACTION;")
                topLevelTransactionCountStorage += 1
                transactionDepth = 1
                defer { transactionDepth = 0 }
                do {
                    let result = try body()
                    try executeUnchecked("COMMIT;")
                    return result
                } catch {
                    try? executeUnchecked("ROLLBACK;")
                    throw error
                }
            } else {
                savepointCounter += 1
                let sp = "sp_\(savepointCounter)"
                try executeUnchecked("SAVEPOINT \(sp);")
                transactionDepth += 1
                defer { transactionDepth -= 1 }
                do {
                    let result = try body()
                    try executeUnchecked("RELEASE SAVEPOINT \(sp);")
                    return result
                } catch {
                    try? executeUnchecked("ROLLBACK TO SAVEPOINT \(sp);")
                    try? executeUnchecked("RELEASE SAVEPOINT \(sp);")
                    throw error
                }
            }
        }
    }

    @discardableResult
    private func checkoutStatement(sql: String, db: OpaquePointer) throws -> OpaquePointer? {
        if let cached = statementCache.removeValue(forKey: sql) {
            return cached
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func checkinStatement(sql: String, stmt: OpaquePointer) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        if statementCache.count < maxCachedStatements,
            statementCache[sql] == nil,
            !sql.contains(" IN (")
        {
            statementCache[sql] = stmt
        } else {
            sqlite3_finalize(stmt)
        }
    }

    @discardableResult
    public func execute(_ sql: String, bindings: [BindValue] = []) throws -> Int64 {
        try withLock {
            guard let db else { throw SQLiteError(code: SQLITE_MISUSE, message: "数据库已关闭") }
            guard let s = try checkoutStatement(sql: sql, db: db) else {
                return 0
            }
            defer { checkinStatement(sql: sql, stmt: s) }
            try bindAll(bindings, to: s, db: db)
            while true {
                let step = sqlite3_step(s)
                if step == SQLITE_DONE {
                    break
                } else if step == SQLITE_ROW {
                    continue
                } else {
                    throw SQLiteError(code: step, message: String(cString: sqlite3_errmsg(db)))
                }
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    public func queryEach(
        _ sql: String,
        bindings: [BindValue] = [],
        onRow: (StatementRow) throws -> Void
    ) throws {
        try withLock {
            guard let db else { throw SQLiteError(code: SQLITE_MISUSE, message: "数据库已关闭") }
            queryExecutionCount += 1
            guard let s = try checkoutStatement(sql: sql, db: db) else {
                return
            }
            defer { checkinStatement(sql: sql, stmt: s) }
            try bindAll(bindings, to: s, db: db)

            let row = StatementRow(stmt: s)
            while true {
                let step = sqlite3_step(s)
                if step == SQLITE_ROW {
                    try onRow(row)
                } else if step == SQLITE_DONE {
                    break
                } else {
                    throw SQLiteError(code: step, message: String(cString: sqlite3_errmsg(db)))
                }
            }
        }
    }

    public func query<T>(
        _ sql: String,
        bindings: [BindValue] = [],
        mapRow: (StatementRow) throws -> T
    ) throws -> [T] {
        var results: [T] = []
        try queryEach(sql, bindings: bindings) { row in
            results.append(try mapRow(row))
        }
        return results
    }

    private func bindAll(_ bindings: [BindValue], to stmt: OpaquePointer, db: OpaquePointer) throws {
        for (idx, val) in bindings.enumerated() {
            let col = Int32(idx + 1)
            let rc: Int32
            switch val {
            case .text(let str):
                rc = str.withCString { cStr in
                    sqlite3_bind_text(stmt, col, cStr, -1, sqliteTransientDestructor)
                }
            case .int(let n):
                rc = sqlite3_bind_int64(stmt, col, n)
            case .double(let d):
                rc = sqlite3_bind_double(stmt, col, d)
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(stmt, col, 0)
                } else {
                    rc = data.withUnsafeBytes { raw in
                        sqlite3_bind_blob(stmt, col, raw.baseAddress, Int32(data.count), sqliteTransientDestructor)
                    }
                }
            case .null:
                rc = sqlite3_bind_null(stmt, col)
            }
            guard rc == SQLITE_OK else {
                throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    public struct StatementRow {
        fileprivate let stmt: OpaquePointer

        public func text(_ col: Int32) -> String? {
            guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
                let ptr = sqlite3_column_text(stmt, col)
            else { return nil }
            return String(cString: ptr)
        }

        public func int(_ col: Int32) -> Int64 {
            sqlite3_column_int64(stmt, col)
        }

        public func double(_ col: Int32) -> Double {
            sqlite3_column_double(stmt, col)
        }

        public func blob(_ col: Int32) -> Data? {
            guard sqlite3_column_type(stmt, col) != SQLITE_NULL else { return nil }
            let len = Int(sqlite3_column_bytes(stmt, col))
            guard len > 0, let ptr = sqlite3_column_blob(stmt, col) else { return Data() }
            return Data(bytes: ptr, count: len)
        }

        public func withBlobBytes<R>(_ col: Int32, _ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
            guard sqlite3_column_type(stmt, col) != SQLITE_NULL else {
                return try body(UnsafeRawBufferPointer(start: nil, count: 0))
            }
            let ptr = sqlite3_column_blob(stmt, col)
            let len = Int(sqlite3_column_bytes(stmt, col))
            guard len > 0, let ptr else {
                return try body(UnsafeRawBufferPointer(start: nil, count: 0))
            }
            return try body(UnsafeRawBufferPointer(start: ptr, count: len))
        }
    }
}
