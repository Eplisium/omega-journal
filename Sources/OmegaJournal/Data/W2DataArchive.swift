import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - Complete archive (format v7)
//
// A JSON/.ojenc export used to carry entries only. v7 adds an `archive`
// section with everything else a journal is made of: notebooks, templates,
// check-in metrics and values, habits and their log, tag colours and the
// non-secret settings (smart folders, saved searches, goals, theme, review
// schedule…). Tag hierarchy is part of the tag names themselves, so it
// travels with the entries. Older files simply have no section.
//
// Rows are stored generically (column → value) so the format follows the
// schema; import inserts only the columns this build knows and never
// overwrites local rows (INSERT OR IGNORE), which makes it idempotent.

nonisolated enum W2DataArchiveValue: Codable, Equatable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    private enum BlobKey: String, CodingKey { case base64 }

    init(from decoder: Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: BlobKey.self),
           let b64 = try? keyed.decode(String.self, forKey: .base64), let data = Data(base64Encoded: b64) {
            self = .blob(data)
            return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .real(d) }
        else { self = .text(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .blob(let data):
            var keyed = encoder.container(keyedBy: BlobKey.self)
            try keyed.encode(data.base64EncodedString(), forKey: .base64)
        case .null:
            var c = encoder.singleValueContainer(); try c.encodeNil()
        case .int(let i):
            var c = encoder.singleValueContainer(); try c.encode(i)
        case .real(let d):
            var c = encoder.singleValueContainer(); try c.encode(d)
        case .text(let s):
            var c = encoder.singleValueContainer(); try c.encode(s)
        }
    }
}

nonisolated struct W2DataArchive: Codable, Equatable {
    /// Table name → rows (column → value), in `DatabaseManager.archiveTables` order.
    var tables: [String: [[String: W2DataArchiveValue]]] = [:]
    /// Tag name → colour hex.
    var tagColors: [String: String] = [:]
    /// Portable (non-secret, non-device) settings.
    var settings: [String: String] = [:]

    var rowCount: Int { tables.values.reduce(0) { $0 + $1.count } }
}

/// What restoring an archive section did.
nonisolated struct W2DataArchiveRestoreReport: Equatable {
    var inserted = 0
    var alreadyPresent = 0
    var failed = 0
    var settingsAdded = 0
    var tagColorsApplied = 0
}

extension DatabaseManager {
    /// Tables carried by the archive section, parents before children.
    static let archiveTables = ["journals", "templates", "metrics", "entry_metrics", "habits", "habit_log"]

    /// Settings that must not travel: device paths/bookmarks, backup
    /// bookkeeping, this database file's own upgrade bookkeeping, and anything
    /// sealed with this Mac's key or quoting entry text (recent searches).
    static let nonPortableSettingKeys: Set<String> = [
        backupFolderKey, backupFolderBookmarkKey, "lastBackupDate", RecentSearches.settingKey,
        migrationCleanupKey,
    ]

    static func isPortableSetting(key: String, value: String) -> Bool {
        if nonPortableSettingKeys.contains(key) || value.hasPrefix(encryptedSettingPrefix) { return false }
        let lowered = key.lowercased()
        return !["bookmark", "password", "secret", "token", "passphrase"].contains { lowered.contains($0) }
    }

    /// Everything except entries, read for a full export.
    func archiveSnapshot() -> W2DataArchive {
        var archive = W2DataArchive()
        for table in Self.archiveTables where tableExists(table) {
            guard let stmt = prepareRead("SELECT * FROM \(table);", context: "archiveSnapshot") else { continue }
            defer { sqlite3_finalize(stmt) }
            var rows: [[String: W2DataArchiveValue]] = []
            let columns = Int(sqlite3_column_count(stmt))
            forEachRow(stmt, context: "archiveSnapshot") {
                var row: [String: W2DataArchiveValue] = [:]
                for i in 0..<columns {
                    let name = String(cString: sqlite3_column_name(stmt, Int32(i)))
                    row[name] = Self.archiveValue(stmt, Int32(i))
                }
                rows.append(row)
            }
            archive.tables[table] = rows
        }
        archive.tagColors = tagColors()
        if let stmt = prepareRead("SELECT key, value FROM settings;", context: "archiveSnapshot") {
            defer { sqlite3_finalize(stmt) }
            forEachRow(stmt, context: "archiveSnapshot") {
                guard let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) else { return }
                let key = String(cString: k), value = String(cString: v)
                if Self.isPortableSetting(key: key, value: value) { archive.settings[key] = value }
            }
        }
        return archive
    }

    static func archiveValue(_ stmt: OpaquePointer?, _ i: Int32) -> W2DataArchiveValue {
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(stmt, i))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(stmt, i))
        case SQLITE_TEXT: return .text(sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "")
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(stmt, i))
            guard let bytes = sqlite3_column_blob(stmt, i), count > 0 else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default: return .null
        }
    }

    func bindArchiveValue(_ stmt: OpaquePointer?, _ index: Int32, _ value: W2DataArchiveValue) {
        switch value {
        case .null: sqlite3_bind_null(stmt, index)
        case .int(let i): sqlite3_bind_int64(stmt, index, i)
        case .real(let d): sqlite3_bind_double(stmt, index, d)
        case .text(let s): bindText(stmt, index: index, value: s)
        case .blob(let d): bindBlob(stmt, index: index, value: d)
        }
    }

    /// Column names of `table` (empty when it doesn't exist).
    func columnNames(_ table: String) -> [String] {
        guard let stmt = try? prepare("PRAGMA table_info(\(table));") else { return [] }
        defer { sqlite3_finalize(stmt) }
        var names: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) { names.append(String(cString: c)) }
        }
        return names
    }

    /// Inserts the archive's table rows and settings that are not already
    /// here. Never overwrites a local row or setting, so importing the same
    /// file twice changes nothing the second time. A row this journal can't
    /// take (e.g. a check-in value for a metric it lacks) is counted as
    /// failed — it does not abort the import. Run inside the import's
    /// transaction, before the entries (their notebooks must exist first).
    func restoreArchiveTables(_ archive: W2DataArchive) -> W2DataArchiveRestoreReport {
        var report = W2DataArchiveRestoreReport()
        for table in Self.archiveTables {
            guard let rows = archive.tables[table], !rows.isEmpty else { continue }
            let local = Set(columnNames(table))
            guard !local.isEmpty else { report.failed += rows.count; continue }
            for row in rows {
                let cols = row.keys.filter { local.contains($0) }.sorted()
                guard !cols.isEmpty else { report.failed += 1; continue }
                let quoted = cols.map { "\"\($0)\"" }.joined(separator: ", ")
                let marks = Array(repeating: "?", count: cols.count).joined(separator: ", ")
                guard let stmt = try? prepare("INSERT OR IGNORE INTO \(table) (\(quoted)) VALUES (\(marks));") else {
                    report.failed += 1; continue
                }
                for (i, c) in cols.enumerated() { bindArchiveValue(stmt, Int32(i + 1), row[c] ?? .null) }
                if sqlite3_step(stmt) == SQLITE_DONE {
                    if sqlite3_changes(db) > 0 { report.inserted += 1 } else { report.alreadyPresent += 1 }
                } else {
                    report.failed += 1
                }
                sqlite3_finalize(stmt)
            }
        }
        for (key, value) in archive.settings.sorted(by: { $0.key < $1.key })
        where Self.isPortableSetting(key: key, value: value) {
            let added = withCachedStatement("INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?);") { stmt -> Bool in
                bindText(stmt, index: 1, value: key)
                bindText(stmt, index: 2, value: value)
                return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0
            }
            if added == true { report.settingsAdded += 1 }
        }
        return report
    }

    /// Applies archived tag colours to tags that have none yet. Run after the
    /// entries are saved (a tag has a row only once an entry uses it).
    func restoreArchiveTagColors(_ archive: W2DataArchive) -> Int {
        guard !archive.tagColors.isEmpty, columnExists("tags", "color") else { return 0 }
        let current = tagColors()
        var applied = 0
        for (name, hex) in archive.tagColors.sorted(by: { $0.key < $1.key }) where current[name] == nil {
            guard TagColors.normalizedHex(hex) != nil else { continue }
            let landed = execCheckedCached("UPDATE tags SET color = ? WHERE name = ? AND (color IS NULL OR color = '');",
                                           context: "Restore tag color failed") { stmt in
                bindText(stmt, index: 1, value: TagColors.normalizedHex(hex) ?? hex)
                bindText(stmt, index: 2, value: name)
            }
            if landed && sqlite3_changes(db) > 0 { applied += 1 }
        }
        return applied
    }
}
