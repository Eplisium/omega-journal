import Foundation
import SQLite3

// MARK: - Connection-backed types
//
// `DatabaseManager` and every repository conform: the SQL helpers they call
// (`query`, `execChecked`, `withCachedStatement`, `beginTransaction`, …)
// forward to the one shared `DatabaseConnection`, so code reads the same
// whether it lives on the facade or in a repository, and two repositories
// inside one transaction really share it.

protocol ConnectionBacked {
    var connection: DatabaseConnection { get }
}

extension ConnectionBacked {
    // MARK: Failure reporting

    func reportError(_ message: String) { connection.reportError(message) }
    func report(_ failure: DataFailure, detail: String? = nil) { connection.report(failure, detail: detail) }
    var lastSQLiteCause: SQLiteCause { connection.lastSQLiteCause }
    var lastSQLiteDetail: String { connection.lastSQLiteDetail }

    // MARK: Reads

    var readFailureCount: Int { connection.readFailureCount }
    func noteReadFailure(_ context: String) { connection.noteReadFailure(context) }
    func trackingReads<T>(_ body: () -> T) -> (value: T, failed: Bool) { connection.trackingReads(body) }
    func prepareRead(_ sql: String, context: String = #function) -> OpaquePointer? {
        connection.prepareRead(sql, context: context)
    }
    func forEachRow(_ stmt: OpaquePointer?, context: String = #function, _ body: () -> Void) {
        connection.forEachRow(stmt, context: context, body)
    }
    func query<T>(_ sql: String, context: String = #function, recordFailure: Bool = true,
                  bind: (OpaquePointer?) -> Void = { _ in }, row: (SQLRow) -> T?) -> [T]? {
        connection.query(sql, context: context, recordFailure: recordFailure, bind: bind, row: row)
    }
    func collectRows<T>(_ stmt: OpaquePointer?, context: String = #function, row: (SQLRow) -> T?) -> [T]? {
        connection.collectRows(stmt, context: context, row: row)
    }
    func queryFirst<T>(_ sql: String, context: String = #function, recordFailure: Bool = true,
                       bind: (OpaquePointer?) -> Void = { _ in }, row: (SQLRow) -> T?) -> T? {
        connection.queryFirst(sql, context: context, recordFailure: recordFailure, bind: bind, row: row)
    }
    func scalarInt(_ sql: String, context: String = #function, recordFailure: Bool = true,
                   bind: (OpaquePointer?) -> Void = { _ in }) -> Int64? {
        connection.scalarInt(sql, context: context, recordFailure: recordFailure, bind: bind)
    }
    func scalarText(_ sql: String, context: String = #function, recordFailure: Bool = true,
                    bind: (OpaquePointer?) -> Void = { _ in }) -> String? {
        connection.scalarText(sql, context: context, recordFailure: recordFailure, bind: bind)
    }
    func tableExists(_ name: String) -> Bool { connection.tableExists(name) }
    func columnNames(_ table: String) -> [String] { connection.columnNames(table) }
    func columnExists(_ table: String, _ column: String) -> Bool { connection.columnExists(table, column) }

    // MARK: Statements

    @discardableResult
    func exec(_ sql: String) -> Bool { connection.exec(sql) }
    func prepare(_ sql: String) throws -> OpaquePointer? { try connection.prepare(sql) }
    func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) { connection.bindText(stmt, index: index, value: value) }
    func bindBlob(_ stmt: OpaquePointer?, index: Int32, value: Data) { connection.bindBlob(stmt, index: index, value: value) }
    func blobAt(_ stmt: OpaquePointer?, index: Int32) -> Data? { connection.blobAt(stmt, index: index) }
    @discardableResult
    func execChecked(_ sql: String, context: String, bind: (OpaquePointer?) -> Void) -> Bool {
        connection.execChecked(sql, context: context, bind: bind)
    }
    func execParameterized(_ sql: String, _ values: String...) { connection.execParameterized(sql, values) }
    func withCachedStatement<T>(_ sql: String, _ body: (OpaquePointer) -> T) -> T? {
        connection.withCachedStatement(sql, body)
    }
    func withCachedRead<T>(_ sql: String, context: String = #function, _ body: (OpaquePointer) -> T) -> T? {
        connection.withCachedRead(sql, context: context, body)
    }
    func execParameterizedCached(_ sql: String, _ values: String...) { connection.execParameterizedCached(sql, values) }
    @discardableResult
    func execCheckedCached(_ sql: String, context: String, bind: (OpaquePointer?) -> Void) -> Bool {
        connection.execCheckedCached(sql, context: context, bind: bind)
    }
    func finalizeCachedStatements(keepInUse: Bool = false) { connection.finalizeCachedStatements(keepInUse: keepInUse) }

    // MARK: Transactions

    var transactionFailed: Bool { connection.transactionFailed }
    func flagTransactionFailure() { connection.flagTransactionFailure() }
    func beginTransaction() { connection.beginTransaction() }
    @discardableResult
    func endTransaction() -> Bool { connection.endTransaction() }
    func inTransaction(_ body: () -> Void) -> Bool { connection.inTransaction(body) }
    /// Defers deleting `path` until the outermost transaction commits.
    func removeFileAfterCommit(_ path: String) { connection.pendingFileRemovals.append(path) }

    // MARK: Notebook filter

    /// `AND e.journal_id = :journal_id` for a journal-scoped fetch. The id is
    /// BOUND (`bindJournalFilter`), never spliced into the SQL: imported
    /// notebooks keep their exported ids verbatim (`travel.2025`, `o'brien`),
    /// and a bound value matches them exactly whatever they contain.
    /// Shared with `tagsWithCounts`, so every journal-scoped query agrees.
    func journalClause(_ journalId: String?) -> String {
        guard let journalId, !journalId.isEmpty else { return "" }
        // A NUL would cut the bound C string short; such an id can't match any row.
        guard !journalId.unicodeScalars.contains("\0") else { return " AND 0" }
        return " AND e.journal_id = \(DatabaseManager.journalParameter)"
    }

    /// Binds the notebook id for a statement built with `journalClause`/
    /// `scopeClause` (a no-op when the statement has no journal filter).
    func bindJournalFilter(_ stmt: OpaquePointer?, _ journalId: String?) {
        guard let journalId, !journalId.isEmpty else { return }
        let index = sqlite3_bind_parameter_index(stmt, DatabaseManager.journalParameter)
        guard index > 0 else { return }
        bindText(stmt, index: index, value: journalId)
    }
}
