import Foundation
import SQLite3

// MARK: - The `entries` column table
//
// One table drives the SELECT column list, both upserts and the row binds,
// so a column can't be added to one of them and forgotten in another.
// `rawValue` is the column's position in `DatabaseManager.entryColumns`
// (the index `rowFields` reads it at).

nonisolated enum EntryColumn: Int32, CaseIterable {
    case id, title, bodyEnc, mood, tags, createdAt, updatedAt, isPinned, isFavorite
    case deletedAt, isArchived, wordCount, isHidden, body, journalId

    /// How an upsert writes the column.
    enum UpsertRole {
        /// Inserted, never changed by the ON CONFLICT update (identity, creation date).
        case insertOnly
        /// Inserted and updated by both upserts.
        case always
        /// Inserted, but only updated when the body is replaced (it describes the body).
        case bodyOnly
        /// Never bound: the legacy plaintext `body` column, read only as a
        /// fallback for rows the V8 encryption migration hasn't converted.
        case notWritten
    }

    var sqlName: String {
        switch self {
        case .id: return "id"
        case .title: return "title"
        case .bodyEnc: return "body_enc"
        case .mood: return "mood"
        case .tags: return "tags"
        case .createdAt: return "created_at"
        case .updatedAt: return "updated_at"
        case .isPinned: return "is_pinned"
        case .isFavorite: return "is_favorite"
        case .deletedAt: return "deleted_at"
        case .isArchived: return "is_archived"
        case .wordCount: return "word_count"
        case .isHidden: return "is_hidden"
        case .body: return "body"
        case .journalId: return "journal_id"
        }
    }

    var upsertRole: UpsertRole {
        switch self {
        case .id, .createdAt: return .insertOnly
        case .bodyEnc, .wordCount: return .bodyOnly
        case .body: return .notWritten
        case .title, .mood, .tags, .updatedAt, .isPinned, .isFavorite, .deletedAt, .isArchived, .isHidden, .journalId:
            return .always
        }
    }

    /// The ON CONFLICT update starts a new line after this column (layout only).
    var endsUpdateLine: Bool {
        switch self {
        case .mood, .updatedAt, .isFavorite, .deletedAt: return true
        default: return false
        }
    }

    /// Placeholder order of the upsert (archive flag before the trash date,
    /// unlike the SELECT order). Every written column appears exactly once.
    static let upsertOrder: [EntryColumn] = [
        .id, .title, .bodyEnc, .mood, .tags, .createdAt, .updatedAt, .isPinned, .isFavorite,
        .isArchived, .deletedAt, .wordCount, .isHidden, .journalId,
    ]

    /// 1-based placeholder of this column in both upserts (nil for `body`).
    var bindIndex: Int32? {
        Self.upsertOrder.firstIndex(of: self).map { Int32($0 + 1) }
    }

    /// `e.id, e.title, …` in `rawValue` order.
    static let selectList: String = allCases.map { "e.\($0.sqlName)" }.joined(separator: ", ")

    /// The `entries` upsert. `preserveBody` keeps the stored ciphertext and
    /// word count (a row whose body can't be decrypted must never be
    /// overwritten with the empty text it loaded as).
    static func upsertSQL(preserveBody: Bool) -> String {
        let columns = upsertOrder.map(\.sqlName).joined(separator: ", ")
        let marks = Array(repeating: "?", count: upsertOrder.count).joined(separator: ", ")
        var lines: [[String]] = [[]]
        for column in upsertOrder {
            switch column.upsertRole {
            case .insertOnly, .notWritten: continue
            case .bodyOnly where preserveBody: continue
            case .bodyOnly, .always: break
            }
            // Replacing the body also clears the legacy plaintext column.
            if column == .bodyEnc { lines[lines.count - 1].append("\(EntryColumn.body.sqlName)=''") }
            lines[lines.count - 1].append("\(column.sqlName)=excluded.\(column.sqlName)")
            if column.endsUpdateLine { lines.append([]) }
        }
        let updates = lines.filter { !$0.isEmpty }.map { "    " + $0.joined(separator: ", ") }.joined(separator: ",\n")
        return "INSERT INTO entries (\(columns))\nVALUES (\(marks))\nON CONFLICT(id) DO UPDATE SET\n\(updates);"
    }

    static let upsertPreservingBodySQL = upsertSQL(preserveBody: true)
    static let upsertReplacingBodySQL = upsertSQL(preserveBody: false)
}

extension SQLRow {
    func text(_ column: EntryColumn) -> String { text(column.rawValue) }
    func optionalText(_ column: EntryColumn) -> String? { optionalText(column.rawValue) }
    func bool(_ column: EntryColumn) -> Bool { bool(column.rawValue) }
    func int32(_ column: EntryColumn) -> Int32 { int32(column.rawValue) }
    func double(_ column: EntryColumn) -> Double { double(column.rawValue) }
    func isNull(_ column: EntryColumn) -> Bool { isNull(column.rawValue) }
    func blob(_ column: EntryColumn) -> Data? { blob(column.rawValue) }
}
