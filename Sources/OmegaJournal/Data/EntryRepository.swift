import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - Entry repository
//
// The entry operations that need nothing but the connection: scope clauses,
// metadata-only writes (pin, favorite, mood, archive, hide, trash/restore),
// bulk metadata operations (one transaction each) and the count/goal
// aggregates. Fetching and saving entries stays on `DatabaseManager` for
// now: it is bound to the decrypted-body cache, the unreadable-entry set and
// the key-error state. `DatabaseManager` forwards its historical method
// names here (DatabaseManager+Entries, +EntryFlags).

struct EntryRepository: ConnectionBacked {
    let connection: DatabaseConnection
    typealias EntryScope = DatabaseManager.EntryScope

    func scopeClause(_ scope: EntryScope, journalId: String? = nil) -> String {
        let base: String
        switch scope {
        case .active: base = "e.deleted_at IS NULL AND e.is_archived = 0"
        case .archived: base = "e.deleted_at IS NULL AND e.is_archived = 1"
        case .trashed: base = "e.deleted_at IS NOT NULL"
        case .all: base = "e.deleted_at IS NULL"
        case .hidden: base = "e.deleted_at IS NULL AND e.is_hidden = 1"
        }
        return base + journalClause(journalId)
    }

    @discardableResult
    func setPinned(id: String, pinned: Bool, updatedAt: Date = Date()) -> Bool {
        setEntryFlag("is_pinned", value: pinned ? 1 : 0, id: id, updatedAt: updatedAt, context: "Pin failed")
    }

    @discardableResult
    func setFavorite(id: String, favorite: Bool, updatedAt: Date = Date()) -> Bool {
        setEntryFlag("is_favorite", value: favorite ? 1 : 0, id: id, updatedAt: updatedAt, context: "Favorite failed")
    }

    @discardableResult
    func setMood(id: String, mood: Mood, updatedAt: Date = Date()) -> Bool {
        setEntryFlag("mood", value: Int32(mood.rawValue), id: id, updatedAt: updatedAt, context: "Mood change failed")
    }

    /// `column` is one of the fixed names above, never user input.
    private func setEntryFlag(_ column: String, value: Int32, id: String, updatedAt: Date, context: String) -> Bool {
        execChecked("UPDATE entries SET \(column) = ?, updated_at = ? WHERE id = ?;", context: context) { stmt in
            sqlite3_bind_int(stmt, 1, value)
            sqlite3_bind_double(stmt, 2, updatedAt.timeIntervalSince1970)
            bindText(stmt, index: 3, value: id)
        }
    }

    /// Moves an entry to the trash. Recoverable for `trashRetentionDays`.
    @discardableResult
    func trashEntry(id: String) -> Bool {
        execChecked("UPDATE entries SET deleted_at = ? WHERE id = ?;", context: "Move to trash failed") { stmt in
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            bindText(stmt, index: 2, value: id)
        }
    }

    /// Pulls an entry back out of the trash.
    @discardableResult
    func restoreEntry(id: String) -> Bool {
        execChecked("UPDATE entries SET deleted_at = NULL WHERE id = ?;", context: "Restore failed") { stmt in
            bindText(stmt, index: 1, value: id)
        }
    }

    @discardableResult
    func setArchived(id: String, archived: Bool) -> Bool {
        execChecked("UPDATE entries SET is_archived = ? WHERE id = ?;", context: "Archive failed") { stmt in
            sqlite3_bind_int(stmt, 1, archived ? 1 : 0)
            bindText(stmt, index: 2, value: id)
        }
    }

    @discardableResult
    func setHidden(id: String, hidden: Bool) -> Bool {
        execChecked("UPDATE entries SET is_hidden = ? WHERE id = ?;", context: "Hide failed") { stmt in
            sqlite3_bind_int(stmt, 1, hidden ? 1 : 0)
            bindText(stmt, index: 2, value: id)
        }
    }

    // MARK: - Bulk operations (one transaction each)

    /// Sets/clears the favorite flag on many entries atomically. Metadata
    /// only — bodies are never re-read or re-encrypted. Returns how many rows
    /// changed, or nil (nothing applied) if any statement failed.
    func bulkSetFavorite(ids: [String], favorite: Bool) -> Int? {
        beginTransaction()
        var changed = 0
        for id in ids {
            let ok = execChecked("UPDATE entries SET is_favorite = ? WHERE id = ? AND is_favorite != ?;", context: "Bulk favorite failed") { stmt in
                sqlite3_bind_int(stmt, 1, favorite ? 1 : 0)
                bindText(stmt, index: 2, value: id)
                sqlite3_bind_int(stmt, 3, favorite ? 1 : 0)
            }
            if ok { changed += connection.changes }
        }
        return endTransaction() ? changed : nil
    }

    /// Adds a tag (case-insensitive de-dupe) to many entries atomically,
    /// keeping the text column, junction table and FTS in step. Bodies are not
    /// touched. Returns the number of entries changed, or nil on failure.
    func bulkAddTag(ids: [String], tag: String) -> Int? {
        let trimmed = tag.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return 0 }
        let tagStore = TagRepository(connection: connection)
        beginTransaction()
        var changed = 0
        for id in ids {
            let titleRead = trackingReads {
                scalarText("SELECT title FROM entries WHERE id = ?;", context: "bulkAddTag", bind: { self.bindText($0, index: 1, value: id) })
            }
            guard !titleRead.failed else { flagTransactionFailure(); continue }
            guard let title = titleRead.value else { continue }
            // A failed tag read must not look like "no tags": rewriting from []
            // would drop the entry's other tags.
            guard case .success(var tags) = tagStore.fetchTagsForEntryChecked(id) else { flagTransactionFailure(); continue }
            if tags.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { continue }
            tags.append(trimmed)
            let joined = tags.joined(separator: ",")
            execChecked("UPDATE entries SET tags = ?, updated_at = ? WHERE id = ?;", context: "Bulk tag failed") { s in
                bindText(s, index: 1, value: joined)
                sqlite3_bind_double(s, 2, Date().timeIntervalSince1970)
                bindText(s, index: 3, value: id)
            }
            tagStore.syncTagsForEntry(id, tags: tags)
            let probe = JournalEntry(id: id, title: title, body: "", mood: .neutral, tags: tags,
                                 createdAt: Date(), updatedAt: Date(), isPinned: false, isFavorite: false,
                                 isArchived: false, deletedAt: nil, isHidden: false, attachments: [])
            SearchIndex(connection: connection).updateFTS(probe)
            changed += 1
        }
        return endTransaction() ? changed : nil
    }

    /// Moves many entries to the trash atomically.
    @discardableResult
    func bulkTrash(ids: [String]) -> Bool {
        beginTransaction()
        let now = Date().timeIntervalSince1970
        for id in ids {
            execChecked("UPDATE entries SET deleted_at = ? WHERE id = ?;", context: "Bulk trash failed") { stmt in
                sqlite3_bind_double(stmt, 1, now)
                bindText(stmt, index: 2, value: id)
            }
        }
        return endTransaction()
    }

    func entryCount(scope: EntryScope = .active, journalId: String? = nil) -> Int {
        let sql = "SELECT COUNT(*) FROM entries e WHERE \(scopeClause(scope, journalId: journalId));"
        guard let stmt = prepareRead(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        bindJournalFilter(stmt, journalId)
        if sqlite3_step(stmt) == SQLITE_ROW { return Int(sqlite3_column_int(stmt, 0)) }
        return 0
    }

    /// WHERE clause shared by the goal aggregates: live, unarchived entries
    /// dated in `[since, until)`; hidden entries only while unlocked (locked
    /// hidden entries never contribute word counts).
    private func goalWindowClause(includeHidden: Bool) -> String {
        "deleted_at IS NULL AND is_archived = 0 AND created_at >= ? AND created_at < ?"
            + (includeHidden ? "" : " AND is_hidden = 0")
    }

    /// Entry count since a timestamp — used by goal tracking. Ends at `until`
    /// (default: end of today) and skips hidden entries unless
    /// `includeHidden`. Callers pass the lock state explicitly: the data
    /// layer never reads the biometric session itself.
    func entryCount(since: Date, until: Date? = nil, includeHidden: Bool) -> Int {
        goalAggregate("SELECT COUNT(*) FROM entries WHERE \(goalWindowClause(includeHidden: includeHidden));",
                      since: since, until: until ?? DatabaseManager.endOfToday())
    }

    /// Sum of word counts since a timestamp — used by goal tracking and the
    /// editor goal ring. Reads the stored `word_count` column so no body text
    /// is loaded. Same window and hidden-entry rule as `entryCount(since:)`.
    func wordCountSum(since: Date, until: Date? = nil, includeHidden: Bool) -> Int {
        goalAggregate("SELECT COALESCE(SUM(word_count), 0) FROM entries WHERE \(goalWindowClause(includeHidden: includeHidden));",
                      since: since, until: until ?? DatabaseManager.endOfToday())
    }

    private func goalAggregate(_ sql: String, since: Date, until: Date) -> Int {
        guard let stmt = prepareRead(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, until.timeIntervalSince1970)
        if sqlite3_step(stmt) == SQLITE_ROW { return Int(sqlite3_column_int64(stmt, 0)) }
        return 0
    }
}
