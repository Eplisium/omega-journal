import Foundation
import SQLite3

// MARK: - Prepared-statement cache
//
// Hot paths (saving an entry, its tags and search-index row; reading one
// entry, its tags and attachments) used to compile the same SQL on every
// call. They now check a prepared statement out of this cache instead.
//
// Rules:
// - Checkout resets the statement and clears its bindings; check-in (the end
//   of `withCachedStatement`) resets it again, so a cached statement is never
//   left mid-step holding a read snapshot or a lock.
// - A statement already checked out (re-entrant use of the same SQL) is not
//   shared: the nested caller gets a one-off statement that is finalized.
// - Every cached statement is finalized before the connection closes
//   (`closeConnection()`); `sqlite3_close` refuses to close a connection with
//   live statements.
// - SQLite re-prepares a cached statement by itself after a schema change.

extension DatabaseManager {
    /// Upper bound on cached statements (only constant hot-path SQL is cached).
    static let statementCacheLimit = 64

    /// Runs `body` with a prepared statement for `sql`: cached when possible,
    /// reset and unbound before and after. Returns nil if it couldn't be
    /// prepared (the caller reports that as it did for `prepare`).
    func withCachedStatement<T>(_ sql: String, _ body: (OpaquePointer) -> T) -> T? {
        if statementsInUse.contains(sql) {
            // Re-entrant: never reset a statement another caller is stepping.
            guard let stmt = (try? prepare(sql)) ?? nil else { return nil }
            defer { sqlite3_finalize(stmt) }
            return body(stmt)
        }
        guard let stmt = checkOutStatement(sql) else { return nil }
        statementsInUse.insert(sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            statementsInUse.remove(sql)
        }
        return body(stmt)
    }

    private func checkOutStatement(_ sql: String) -> OpaquePointer? {
        if let cached = statementCache[sql] {
            sqlite3_reset(cached)
            sqlite3_clear_bindings(cached)
            statementCacheHits += 1
            return cached
        }
        guard db != nil else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil) == SQLITE_OK,
              let stmt else {
            sqlite3_finalize(stmt)
            return nil
        }
        if statementCache.count >= Self.statementCacheLimit { finalizeCachedStatements(keepInUse: true) }
        statementCache[sql] = stmt
        return stmt
    }

    /// Finalizes every cached statement (before closing or reopening the
    /// connection). `keepInUse` spares statements a caller is stepping.
    func finalizeCachedStatements(keepInUse: Bool = false) {
        for (sql, stmt) in statementCache where !(keepInUse && statementsInUse.contains(sql)) {
            sqlite3_finalize(stmt)
            statementCache[sql] = nil
        }
    }

    /// Closes the connection after finalizing cached statements. Returns
    /// whether it really closed: `sqlite3_close` refuses (SQLITE_BUSY) while a
    /// statement or backup is still alive, and then the connection — and its
    /// -wal/-shm files — stay in use, so callers must not touch those files.
    /// `requireCheckpoint` first copies the whole WAL into the database file
    /// and fails (leaving the connection open) when another reader blocks it.
    @discardableResult
    func closeConnection(requireCheckpoint: Bool = false) -> Bool {
        finalizeCachedStatements()
        schemaFacts.removeAll()
        guard let handle = db else { return true }
        // A read-only (query_only) journal must still be restorable.
        if requireCheckpoint { _ = sqlite3_exec(handle, "PRAGMA query_only=OFF;", nil, nil, nil) }
        var logFrames: Int32 = 0
        var checkpointed: Int32 = 0
        let rc = sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointed)
        if requireCheckpoint && rc != SQLITE_OK {
            if isReadOnly { _ = sqlite3_exec(handle, "PRAGMA query_only=ON;", nil, nil, nil) }
            OmegaLog.database.error("Close refused: WAL checkpoint incomplete (\(rc, privacy: .public))")
            return false
        }
        let closed = sqlite3_close(handle)
        guard closed == SQLITE_OK else {
            if isReadOnly { _ = sqlite3_exec(handle, "PRAGMA query_only=ON;", nil, nil, nil) }
            OmegaLog.database.error("sqlite3_close failed (\(closed, privacy: .public)); connection left open")
            return false
        }
        db = nil
        return true
    }

    /// `withCachedStatement` for a read path: a statement that can't be
    /// prepared is recorded as a read failure (see `noteReadFailure`).
    func withCachedRead<T>(_ sql: String, context: String = #function, _ body: (OpaquePointer) -> T) -> T? {
        let result = withCachedStatement(sql, body)
        if result == nil { noteReadFailure(context) }
        return result
    }

    /// `execParameterized` through the statement cache (hot writes).
    func execParameterizedCached(_ sql: String, _ values: String...) {
        let ok = withCachedStatement(sql) { stmt -> Bool in
            for (i, v) in values.enumerated() { bindText(stmt, index: Int32(i + 1), value: v) }
            return sqlite3_step(stmt) == SQLITE_DONE
        }
        if ok != true { flagTransactionFailure() }
    }

    /// `execChecked` through the statement cache (hot writes).
    @discardableResult
    func execCheckedCached(_ sql: String, context: String, bind: (OpaquePointer?) -> Void) -> Bool {
        // nil = done; otherwise why and SQLite's message, read before the reset.
        let outcome = withCachedStatement(sql) { stmt -> (cause: SQLiteCause, detail: String)? in
            bind(stmt)
            return sqlite3_step(stmt) == SQLITE_DONE ? nil : (lastSQLiteCause, lastSQLiteDetail)
        }
        switch outcome {
        case nil:
            report(.prepare(context: context))
            flagTransactionFailure()
            return false
        case let failure??:
            report(.write(context: context, cause: failure.cause), detail: failure.detail)
            flagTransactionFailure()
            return false
        case .some(nil):
            return true
        }
    }
}
