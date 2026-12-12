import Foundation
import SQLite3

// MARK: - Row access and schema facts
//
// The query helpers themselves (`query`, `queryFirst`, `scalarInt`, …) live
// on `DatabaseConnection` and are reachable from every `ConnectionBacked`
// type. Column access goes through `SQLRow`, whose text accessors are
// NULL-safe (`String(cString: sqlite3_column_text(...))` traps on a NULL column).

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
