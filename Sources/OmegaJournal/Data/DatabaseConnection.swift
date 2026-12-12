import Foundation
import SQLite3

// MARK: - Database connection
//
// The one SQLite connection a `DatabaseManager` and all of its repositories
// share, with everything tied to its lifetime:
// - the handle, opened by `open(path:)` and closed only by `closeConnection()`
//   (which finalizes every cached statement first: `sqlite3_close` refuses a
//   connection with live statements);
// - the prepared-statement cache (`withCachedStatement`);
// - the re-entrant transaction stack (`beginTransaction`/`endTransaction`,
//   rollback when any statement inside failed, file removals deferred until
//   the outermost COMMIT);
// - failure reporting (`reportError`/`report`, fixed wording, one toast per
//   transaction) and read tracking (`readFailureCount`, `trackingReads`).
//
// Repositories (`EntryRepository`, `TagRepository`, …) hold this object, not
// the manager, so two repositories used inside one transaction really share
// it: a failure in one rolls back the other's writes too. Main actor only,
// except `deinit`, which runs once nothing else can reach the connection.

final class DatabaseConnection {
    /// The SQLite handle; nil before `open` and after `closeConnection`.
    /// `nonisolated(unsafe)` only for `deinit`.
    nonisolated(unsafe) private(set) var handle: OpaquePointer?
    /// Prepared statements by SQL text. Main actor only, except `deinit`,
    /// which finalizes them before closing.
    nonisolated(unsafe) var statementCache: [String: OpaquePointer] = [:]
    /// SQL of cached statements currently checked out (re-entrancy guard).
    var statementsInUse: Set<String> = []
    /// Cache hits since open (tests).
    var statementCacheHits = 0
    /// Cached schema probes (see `SchemaFacts`).
    var schemaFacts = SchemaFacts()
    /// Bumped by every successful `open`: tells a reopened file (restore,
    /// import) from the one a memo was computed against.
    private(set) var openCount = 0

    /// True when writes are blocked (`PRAGMA query_only`): schema newer than
    /// the app, a failed migration, an unwritable file…
    var isReadOnly = false

    /// Upper bound on cached statements (only constant hot-path SQL is cached).
    static let statementCacheLimit = 64

    init() {}

    deinit {
        // sqlite3_close refuses while statements are alive.
        for stmt in statementCache.values { sqlite3_finalize(stmt) }
        sqlite3_close(handle)
    }

    // MARK: - Open

    /// Opens `path` on this connection. Nothing cached for a previous file
    /// (statements, schema probes) survives. Returns nil on success, else
    /// SQLite's message (private log only; the handle is kept, as SQLite
    /// allocates one even for a failed open).
    func open(path: String) -> String? {
        schemaFacts.removeAll()
        finalizeCachedStatements()
        if sqlite3_open(path, &handle) != SQLITE_OK {
            return String(cString: sqlite3_errmsg(handle))
        }
        openCount += 1
        return nil
    }

    // MARK: - Failure reporting

    /// Hook the app layer uses to surface write failures to the user. Called
    /// on the main actor with a human-readable message. Failures that occur
    /// before an app layer exists (migrations at first launch) are buffered
    /// and flushed to the first handler that is installed.
    var onError: ((String) -> Void)? {
        didSet {
            guard let onError, !pendingErrors.isEmpty else { return }
            let buffered = pendingErrors
            pendingErrors.removeAll()
            buffered.forEach(onError)
        }
    }
    var pendingErrors: [String] = []
    /// Messages already reported in the open transaction (see `reportError`).
    var reportedInTransaction: Set<String> = []
    /// Last error text reported (for the throwing save variant).
    var lastErrorMessage: String?

    /// Reports a failed write. Reporting never changes control flow — inside a
    /// transaction the failure is also flagged for rollback; outside one the
    /// swallow-and-continue behaviour that tests rely on is preserved.
    func reportError(_ message: String) {
        // Messages can quote file names or SQLite text: private in the log.
        OmegaLog.database.error("\(message, privacy: .private)")
        lastErrorMessage = message
        // One operation, one toast: inside a transaction the same failure
        // (e.g. every row of an import hitting the same full disk) is shown
        // once; the outermost endTransaction resets this.
        if transactionDepth > 0 {
            guard reportedInTransaction.insert(message).inserted else { return }
        }
        if let onError {
            onError(message)
        } else {
            // Keep only the most recent few; nothing is listening yet.
            pendingErrors.append(message)
            if pendingErrors.count > 5 { pendingErrors.removeFirst(pendingErrors.count - 5) }
        }
    }

    /// Why the last statement on this connection failed.
    var lastSQLiteCause: SQLiteCause {
        SQLiteCause(code: handle.map { sqlite3_errcode($0) } ?? SQLITE_MISUSE)
    }

    /// SQLite's own text for the last failure (private log only).
    var lastSQLiteDetail: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
    }

    /// Reports `failure` with its fixed wording; `detail` (SQLite / Foundation
    /// text) is logged privately and never shown.
    func report(_ failure: DataFailure, detail: String? = nil) {
        if let detail {
            OmegaLog.database.error("\(failure.message, privacy: .private) — \(detail, privacy: .private)")
        }
        reportError(failure.message)
    }

    // MARK: - Read failures

    /// Bumped on every failed read (a statement that would not prepare, or a
    /// step that ended in an error instead of running out of rows). A read
    /// that failed must never be mistaken for "no entries"; use
    /// `trackingReads` rather than diffing this by hand.
    var readFailureCount = 0

    /// Records a failed read: logged (SQLite text is private), counted, never
    /// shown raw to the user — the view model shows fixed wording instead.
    func noteReadFailure(_ context: String) {
        readFailureCount += 1
        let detail = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
        OmegaLog.database.error("Read failed (\(context, privacy: .public)): \(detail, privacy: .private)")
    }

    /// Runs `body` and says whether any read inside it failed.
    func trackingReads<T>(_ body: () -> T) -> (value: T, failed: Bool) {
        let before = readFailureCount
        let value = body()
        return (value, readFailureCount != before)
    }

    // MARK: - Statements

    /// Failures are reported and flag the open transaction for rollback, so callers
    /// only need the result when they branch on it.
    @discardableResult
    func exec(_ sql: String) -> Bool {
        if SchemaFacts.isSchemaChange(sql) { schemaFacts.removeAll() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            report(.statement(cause: lastSQLiteCause), detail: msg)
            flagTransactionFailure()
            return false
        }
        return true
    }

    func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(handle))
            throw SQLiteError.message("Prepare failed: \(msg)\nSQL: \(sql)")
        }
        return stmt
    }

    /// `prepare` for a read path: a failure is recorded with
    /// `noteReadFailure` instead of silently reading as empty.
    func prepareRead(_ sql: String, context: String = #function) -> OpaquePointer? {
        do {
            return try prepare(sql)
        } catch {
            noteReadFailure(context)
            return nil
        }
    }

    /// Steps `stmt` through every row, then records a failure if the
    /// statement stopped on an error rather than at the end of its rows.
    func forEachRow(_ stmt: OpaquePointer?, context: String = #function, _ body: () -> Void) {
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            body()
            rc = sqlite3_step(stmt)
        }
        if rc != SQLITE_DONE { noteReadFailure(context) }
    }

    func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    func bindBlob(_ stmt: OpaquePointer?, index: Int32, value: Data) {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bound = value.withUnsafeBytes { raw in sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count), SQLITE_TRANSIENT) }
        if bound != SQLITE_OK {
            report(.write(context: "Couldn't store encrypted data", cause: lastSQLiteCause), detail: lastSQLiteDetail)
        }
    }

    func blobAt(_ stmt: OpaquePointer?, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
    }

    /// Runs one UPDATE-style statement with bound parameters, checking the
    /// step result and reporting failures. Returns whether the write landed.
    @discardableResult
    func execChecked(_ sql: String, context: String, bind: (OpaquePointer?) -> Void) -> Bool {
        guard let stmt = try? prepare(sql) else {
            report(.prepare(context: context), detail: lastSQLiteDetail)
            flagTransactionFailure()
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        if sqlite3_step(stmt) != SQLITE_DONE {
            report(.write(context: context, cause: lastSQLiteCause), detail: lastSQLiteDetail)
            flagTransactionFailure()
            return false
        }
        return true
    }

    /// Runs a one-shot statement with the given text parameters bound left-to-right
    /// (1, 2, 3…). Failures do not throw or log; inside a transaction they flag it
    /// for rollback — used for internal mutations where the caller doesn't need
    /// the result. Tag-storage reconciliation tests use it to simulate historical
    /// write patterns.
    func execParameterized(_ sql: String, _ values: [String]) {
        guard let stmt = try? prepare(sql) else {
            flagTransactionFailure()
            return
        }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in values.enumerated() { bindText(stmt, index: Int32(i + 1), value: v) }
        if sqlite3_step(stmt) != SQLITE_DONE {
            flagTransactionFailure()
        }
    }

    /// Rows changed by the most recent INSERT/UPDATE/DELETE on this connection.
    var changes: Int { handle.map { Int(sqlite3_changes($0)) } ?? 0 }

    /// rowid of the most recent successful INSERT on this connection.
    var lastInsertRowid: Int64 { sqlite3_last_insert_rowid(handle) }

    /// Runs `sql` without reporting or flagging a failure (best-effort
    /// pragmas and maintenance). Returns the SQLite result code.
    @discardableResult
    func execQuietly(_ sql: String) -> Int32 {
        sqlite3_exec(handle, sql, nil, nil, nil)
    }

    // MARK: - Transactions

    /// Depth of the active transaction stack. The connection is
    /// single-threaded (every caller is on the main actor), so a plain counter
    /// is sufficient; re-entrancy lets composed mutations each request their
    /// own transaction and still behave correctly when nested inside a larger
    /// one (only the outermost begin/commit touches SQLite).
    var transactionDepth = 0
    /// Set when any statement fails inside the active transaction. The
    /// outermost unwind then rolls back instead of committing a partial write.
    /// Failures outside a transaction keep the historical swallow-and-continue
    /// behaviour (tests rely on simulating failed writes that way).
    var transactionFailed = false
    /// Files to delete once the OUTERMOST transaction has committed. Removing
    /// them inside the transaction would destroy data a rollback then restores
    /// rows for.
    var pendingFileRemovals: [String] = []

    func flagTransactionFailure() {
        if transactionDepth > 0 { transactionFailed = true }
    }

    func beginTransaction() {
        if transactionDepth == 0 {
            pendingFileRemovals.removeAll()
            if !exec("BEGIN IMMEDIATE TRANSACTION;") { transactionFailed = true }
        }
        transactionDepth += 1
    }

    /// Must be balanced with `beginTransaction` — wrap bodies in
    /// `defer { endTransaction() }` so early returns cannot strand an open
    /// transaction (an open one would buffer every later write uncommitted).
    /// Returns true when nothing failed: at the outermost level that means
    /// COMMIT succeeded; when nested it means no failure has been flagged yet.
    @discardableResult
    func endTransaction() -> Bool {
        guard transactionDepth > 0 else { return true }
        transactionDepth -= 1
        guard transactionDepth == 0 else { return !transactionFailed }
        var committed = false
        if transactionFailed {
            _ = sqlite3_exec(handle, "ROLLBACK;", nil, nil, nil)
        } else {
            committed = sqlite3_exec(handle, "COMMIT;", nil, nil, nil) == SQLITE_OK
            if !committed {
                report(.commit(cause: lastSQLiteCause), detail: lastSQLiteDetail)
                _ = sqlite3_exec(handle, "ROLLBACK;", nil, nil, nil)
            }
        }
        transactionFailed = false
        reportedInTransaction.removeAll()
        let files = pendingFileRemovals
        pendingFileRemovals.removeAll()
        if committed {
            for path in files { try? FileManager.default.removeItem(atPath: path) }
        }
        return committed
    }

    /// Runs `body` inside one transaction (re-entrant). Returns true only if
    /// nothing failed and COMMIT succeeded; on failure everything is rolled back.
    func inTransaction(_ body: () -> Void) -> Bool {
        beginTransaction()
        body()
        return endTransaction()
    }

    // MARK: - Prepared-statement cache
    //
    // Hot paths (saving an entry, its tags and search-index row; reading one
    // entry, its tags and attachments) check a prepared statement out of this
    // cache instead of compiling the same SQL on every call.
    // - Checkout resets the statement and clears its bindings; check-in (the
    //   end of `withCachedStatement`) resets it again, so a cached statement is
    //   never left mid-step holding a read snapshot or a lock.
    // - A statement already checked out (re-entrant use of the same SQL) is
    //   not shared: the nested caller gets a one-off statement that is finalized.
    // - Every cached statement is finalized before the connection closes
    //   (`closeConnection()`).
    // - SQLite re-prepares a cached statement by itself after a schema change.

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
        guard handle != nil else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil) == SQLITE_OK,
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
        guard let handle else { return true }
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
        self.handle = nil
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
    func execParameterizedCached(_ sql: String, _ values: [String]) {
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

    // MARK: - Write generation

    /// Identifies "everything this journal holds right now" without reading
    /// a table: the open file (`openCount`), rows this connection changed
    /// (`sqlite3_total_changes64`) and commits from other connections
    /// (`PRAGMA data_version`). Two equal values mean nothing was written in
    /// between; memos of full-table aggregates key on it.
    struct WriteGeneration: Equatable {
        let openCount: Int
        let changes: Int64
        let dataVersion: Int64
    }

    /// nil when the connection is closed or `data_version` can't be read.
    func writeGeneration() -> WriteGeneration? {
        guard let handle else { return nil }
        let version = withCachedStatement("PRAGMA data_version;") { stmt -> Int64? in
            sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
        } ?? nil
        guard let version else { return nil }
        return WriteGeneration(openCount: openCount, changes: sqlite3_total_changes64(handle), dataVersion: version)
    }

    // MARK: - Query helpers
    //
    // One place for the read loop every fetch used to hand-write: prepare (a
    // failure is a recorded read failure, never "no rows"), bind, step every
    // row, and treat a step that ends in an error as a failed read — so a list
    // cut short part-way is never returned as if it were complete. Column
    // access goes through `SQLRow`, whose text accessors are NULL-safe.

    /// Runs a read and maps every row. nil (recorded in `readFailureCount`
    /// unless `recordFailure` is false) when the statement can't be prepared
    /// or a step fails part-way — never a partial list. Rows the mapper
    /// returns nil for are skipped.
    func query<T>(_ sql: String, context: String = #function, recordFailure: Bool = true,
                  bind: (OpaquePointer?) -> Void = { _ in }, row: (SQLRow) -> T?) -> [T]? {
        let stmt: OpaquePointer?
        do {
            stmt = try prepare(sql)
        } catch {
            if recordFailure { noteReadFailure(context) }
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        let current = SQLRow(stmt: stmt)
        var out: [T] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let value = row(current) { out.append(value) }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            if recordFailure { noteReadFailure(context) }
            return nil
        }
        return out
    }

    /// Steps an already-prepared (e.g. cached) statement through every row.
    /// nil, recorded as a read failure, when a step fails part-way.
    func collectRows<T>(_ stmt: OpaquePointer?, context: String = #function, row: (SQLRow) -> T?) -> [T]? {
        let current = SQLRow(stmt: stmt)
        var out: [T] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let value = row(current) { out.append(value) }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            noteReadFailure(context)
            return nil
        }
        return out
    }

    /// First row of a read, or nil when there is none or the read failed (a
    /// failure is recorded; use `trackingReads` to tell them apart).
    func queryFirst<T>(_ sql: String, context: String = #function, recordFailure: Bool = true,
                       bind: (OpaquePointer?) -> Void = { _ in }, row: (SQLRow) -> T?) -> T? {
        let stmt: OpaquePointer?
        do {
            stmt = try prepare(sql)
        } catch {
            if recordFailure { noteReadFailure(context) }
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return row(SQLRow(stmt: stmt))
        case SQLITE_DONE: return nil
        default:
            if recordFailure { noteReadFailure(context) }
            return nil
        }
    }

    /// Integer in column 0 of the first row; nil when no row or the read failed.
    func scalarInt(_ sql: String, context: String = #function, recordFailure: Bool = true,
                   bind: (OpaquePointer?) -> Void = { _ in }) -> Int64? {
        queryFirst(sql, context: context, recordFailure: recordFailure, bind: bind) { $0.int64(0) }
    }

    /// Text in column 0 of the first row (NULL reads as ""); nil when no row or the read failed.
    func scalarText(_ sql: String, context: String = #function, recordFailure: Bool = true,
                    bind: (OpaquePointer?) -> Void = { _ in }) -> String? {
        queryFirst(sql, context: context, recordFailure: recordFailure, bind: bind) { $0.text(0) }
    }

    // MARK: Schema probes (cached)

    /// Whether a table exists. Only a "yes" is cached (schema changes made
    /// through another connection can add tables, never silently drop ones
    /// this connection relies on); a probe that can't run answers false.
    func tableExists(_ name: String) -> Bool {
        if schemaFacts.tables[name] == true { return true }
        let found = query("SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?;", context: "tableExists",
                          recordFailure: false, bind: { self.bindText($0, index: 1, value: name) }) { _ in true }
        let exists = found?.isEmpty == false
        if exists, handle != nil { schemaFacts.tables[name] = true }
        return exists
    }

    /// Column names of `table` in declaration order; [] when the table is
    /// missing or the probe can't run. Only a non-empty answer is cached.
    func columnNames(_ table: String) -> [String] {
        if let known = schemaFacts.columns[table] { return known }
        let names = query("PRAGMA table_info(\(table));", context: "columnNames", recordFailure: false, row: { $0.optionalText(1) }) ?? []
        if !names.isEmpty, handle != nil { schemaFacts.columns[table] = names }
        return names
    }

    func columnExists(_ table: String, _ column: String) -> Bool {
        columnNames(table).contains(column)
    }
}
