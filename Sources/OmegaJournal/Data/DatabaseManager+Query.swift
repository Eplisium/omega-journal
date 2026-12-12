import Foundation
import SQLite3

// MARK: - Query helpers
//
// One place for the read loop every fetch used to hand-write: prepare (a
// failure is a recorded read failure, never "no rows"), bind, step every row,
// and treat a step that ends in an error as a failed read — so a list cut
// short part-way is never returned as if it were complete. Column access goes
// through `SQLRow`, whose text accessors are NULL-safe
// (`String(cString: sqlite3_column_text(...))` traps on a NULL column).

/// The current row of a stepping statement. Only valid inside the row closure.
struct SQLRow {
    let stmt: OpaquePointer?

    /// TEXT column; NULL reads as "".
    func text(_ column: Int32) -> String { optionalText(column) ?? "" }

    /// TEXT column; NULL reads as nil.
    func optionalText(_ column: Int32) -> String? {
        sqlite3_column_text(stmt, column).map { String(cString: $0) }
    }

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(stmt, column)) }
    func int32(_ column: Int32) -> Int32 { sqlite3_column_int(stmt, column) }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(stmt, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(stmt, column) }
    func bool(_ column: Int32) -> Bool { sqlite3_column_int(stmt, column) != 0 }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(stmt, column) == SQLITE_NULL }

    /// BLOB column; NULL reads as nil.
    func blob(_ column: Int32) -> Data? {
        guard !isNull(column), let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column)))
    }
}

/// Cached answers to schema probes (`tableExists`, `columnNames`). Cleared
/// whenever this manager runs DDL through `exec`, (re)opens or closes its
/// connection, so a probe never outlives the schema it described.
struct SchemaFacts {
    var tables: [String: Bool] = [:]
    var columns: [String: [String]] = [:]

    mutating func removeAll() {
        tables.removeAll()
        columns.removeAll()
    }

    /// True for statements that can change the schema (and so the cache).
    static func isSchemaChange(_ sql: String) -> Bool {
        let head = sql.drop { $0 == " " || $0 == "\n" || $0 == "\t" }.prefix(6).uppercased()
        return head.hasPrefix("CREATE") || head.hasPrefix("ALTER") || head.hasPrefix("DROP")
    }
}

extension DatabaseManager {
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
    /// failure is recorded; compare `readFailureCount` to tell them apart).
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
    /// this manager relies on); a probe that can't run answers false.
    func tableExists(_ name: String) -> Bool {
        if schemaFacts.tables[name] == true { return true }
        let found = query("SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?;", context: "tableExists",
                          recordFailure: false, bind: { self.bindText($0, index: 1, value: name) }) { _ in true }
        let exists = found?.isEmpty == false
        if exists, db != nil { schemaFacts.tables[name] = true }
        return exists
    }

    /// Column names of `table` in declaration order; [] when the table is
    /// missing or the probe can't run. Only a non-empty answer is cached.
    func columnNames(_ table: String) -> [String] {
        if let known = schemaFacts.columns[table] { return known }
        let names = query("PRAGMA table_info(\(table));", context: "columnNames", recordFailure: false, row: { $0.optionalText(1) }) ?? []
        if !names.isEmpty, db != nil { schemaFacts.columns[table] = names }
        return names
    }

    func columnExists(_ table: String, _ column: String) -> Bool {
        columnNames(table).contains(column)
    }
}
