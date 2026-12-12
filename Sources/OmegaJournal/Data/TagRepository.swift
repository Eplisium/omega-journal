import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - Tag repository
//
// Tags in both stores (the `tags`/`entry_tags` junction tables, the sidebar's
// source of truth, and the legacy `entries.tags` text column), kept in step:
// reconciliation, per-entry sync, counts, rename, delete. Holds only the
// shared connection; `DatabaseManager` forwards its historical method names
// here (DatabaseManager+Tags).

struct TagRepository: ConnectionBacked {
    let connection: DatabaseConnection

    // MARK: - Tag storage reconciliation

    /// Heals drift between the two tag storage systems: the legacy
    /// `entries.tags` comma-separated text column and the normalized
    /// `tags`/`entry_tags` junction tables (the sidebar's source of truth).
    ///
    /// The junction backfill in migrateToV2 and several historical write paths
    /// used `execParameterized`, which swallows SQL failures silently — so an
    /// entry could carry tags in its text column with no junction rows, making
    /// the sidebar count them as 0 until the entry was next edited (every
    /// saveEntry re-syncs both stores). This runs at every launch and takes the
    /// UNION of both stores per entry so neither side can lose tags, rewrites
    /// the text column from the junction table, and prunes orphaned tag rows.
    /// Idempotent by construction — a second run is a no-op. Internal (not
    /// private) so tests can drive reconciliation directly after simulating
    /// historical drift patterns.
    func reconcileTagStorage() {
        beginTransaction()
        defer { endTransaction() }
        // 1. Ensure every entry's tags exist as junction rows, from BOTH stores.
        func parse(_ raw: String, separator: Character) -> [String] {
            raw.split(separator: separator, omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        // A read that fails part-way reconciles nothing (never a partial set).
        guard let entryRows = query("""
            SELECT e.id, IFNULL(e.tags, ''),
                   IFNULL((SELECT GROUP_CONCAT(t.name, '\u{1F}')
                           FROM entry_tags et JOIN tags t ON t.id = et.tag_id
                           WHERE et.entry_id = e.id), '')
            FROM entries e;
            """, context: "reconcileTagStorage", row: { row in
                // The text column is comma-separated; the junction concat uses an
                // unlikely control character so tag names may contain commas.
                (id: row.text(0), legacy: parse(row.text(1), separator: ","), junction: parse(row.text(2), separator: "\u{1F}"))
            }) else { return }

        var changedCount = 0
        for row in entryRows {
            let merged = Array(Set(row.legacy).union(row.junction)).sorted()
            // Only touch rows where at least one store disagrees with the union
            // (covers text-column-only AND junction-only drift).
            guard merged != row.junction.sorted() || merged != row.legacy.sorted() else { continue }

            // Union of both stores must exist as tag rows…
            for tag in merged {
                execParameterized("INSERT OR IGNORE INTO tags (name) VALUES (?);", tag)
            }
            // …and the junction table must carry the full merged set.
            execParameterized("DELETE FROM entry_tags WHERE entry_id = ?;", row.id)
            for tag in merged {
                execParameterized(
                    "INSERT OR IGNORE INTO entry_tags (entry_id, tag_id) SELECT ?, id FROM tags WHERE name = ?;",
                    row.id, tag
                )
            }
            // The text column is rewritten to mirror the junction table exactly.
            execParameterized("UPDATE entries SET tags = ? WHERE id = ?;",
                              merged.joined(separator: ","), row.id)
            changedCount += 1
        }

        // 2. Prune tag rows with no links at all (incl. ones left behind when a
        //    junction write failed silently in the past).
        exec("DELETE FROM tags WHERE id NOT IN (SELECT DISTINCT tag_id FROM entry_tags);")

        if changedCount > 0 {
            rebuildFTS()
            OmegaLog.organization.notice("Reconciled tag storage for \(changedCount, privacy: .public) entries")
        }
    }

    // MARK: - Tags (junction table)

    func syncTagsForEntry(_ entryId: String, tags: [String]) {
        // Remove old associations
        execParameterizedCached("DELETE FROM entry_tags WHERE entry_id = ?;", entryId)

        // Add new associations
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            execParameterizedCached("INSERT OR IGNORE INTO tags (name) VALUES (?);", trimmed)
            execParameterizedCached(
                "INSERT OR IGNORE INTO entry_tags (entry_id, tag_id) SELECT ?, id FROM tags WHERE name = ?;",
                entryId, trimmed
            )
        }
    }

    func fetchTagsForEntry(_ entryId: String) -> [String]? {
        let sql = """
            SELECT t.name FROM tags t
            INNER JOIN entry_tags et ON t.id = et.tag_id
            WHERE et.entry_id = ?
            ORDER BY t.name;
        """
        let tags = withCachedRead(sql, context: "fetchTagsForEntry") { stmt -> [String] in
            bindText(stmt, index: 1, value: entryId)
            var tags: [String] = []
            forEachRow(stmt, context: "fetchTagsForEntry") {
                tags.append(SQLRow(stmt: stmt).text(0))
            }
            return tags
        }
        guard let tags, !tags.isEmpty else { return nil }
        return tags
    }

    /// One query for every entry's tags, grouped by entry id — avoids N+1 when
    /// listing entries. Mirrors `allAttachmentsByEntry()`.
    func allTagsByEntry() -> [String: [String]] {
        let sql = """
            SELECT et.entry_id, t.name
            FROM entry_tags et
            INNER JOIN tags t ON t.id = et.tag_id
            ORDER BY t.name;
        """
        guard let stmt = prepareRead(sql) else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [String]] = [:]
        forEachRow(stmt, context: "allTagsByEntry") {
            let entryId = SQLRow(stmt: stmt).text(0)
            let name = SQLRow(stmt: stmt).text(1)
            map[entryId, default: []].append(name)
        }
        return map
    }

    /// `includeHidden` is required: counting hidden entries' tags must be a
    /// decision at every call site (the sidebar passes the lock state).
    func tagsWithCounts(includeHidden: Bool, journalId: String? = nil) -> [(tag: String, count: Int)] {
        // Count only active (non-trashed, non-archived) entries so the sidebar
        // tag list matches what the entry list actually shows. Archived entries
        // are excluded because they don't appear in `vm.entries` (scope .active).
        // Hidden entries are excluded while the biometric session is locked —
        // the sidebar shouldn't advertise the tags used on private entries.
        let hiddenClause = (includeHidden ? "" : " AND e.is_hidden = 0") + journalClause(journalId)
        let sql = """
            SELECT t.name, COUNT(et.entry_id) as cnt
            FROM tags t
            INNER JOIN entry_tags et ON t.id = et.tag_id
            INNER JOIN entries e ON et.entry_id = e.id
            WHERE e.deleted_at IS NULL AND e.is_archived = 0\(hiddenClause)
            GROUP BY t.id
            ORDER BY cnt DESC, t.name;
            """
        guard let stmt = prepareRead(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindJournalFilter(stmt, journalId)
        var results: [(String, Int)] = []
        forEachRow(stmt, context: "tagsWithCounts") {
            results.append((
                SQLRow(stmt: stmt).text(0),
                Int(sqlite3_column_int(stmt, 1))
            ))
        }
        return results
    }

    /// `reindex: false` leaves the search-index rebuild to the caller (a tree
    /// rename rebuilds once after all its tags instead of once per tag).
    /// One transaction; returns false (everything rolled back) when any step
    /// failed or `oldName` has no tag row. When nested, true only means
    /// "accepted into the outer transaction".
    @discardableResult
    func renameTag(from oldName: String, to newName: String, reindex: Bool = true) -> Bool {
        // Renaming a tag to its own name must be a no-op: the merge path below
        // deletes the old tag row, which for a self-rename is the ONLY row — it
        // would sever every junction link and destroy the tag.
        guard oldName != newName else { return true }
        beginTransaction()
        let ok = applyTagRename(from: oldName, to: newName, reindex: reindex)
        // Every early return rolls back, including the stray INSERT of `newName`.
        if !ok { flagTransactionFailure() }
        return endTransaction() && ok
    }

    private func applyTagRename(from oldName: String, to newName: String, reindex: Bool) -> Bool {
        // Ensure the new tag row exists (parameterized — no string interpolation).
        guard execChecked("INSERT OR IGNORE INTO tags (name) VALUES (?);", context: "Tag rename failed", bind: {
                  self.bindText($0, index: 1, value: newName)
              }),
              let oldTagId = tagRowId(oldName), let newTagId = tagRowId(newName)
        else { return false }

        // Re-point the junction table (link de-duplicated), then drop the old tag.
        guard execChecked("UPDATE OR IGNORE entry_tags SET tag_id = ? WHERE tag_id = ?;", context: "Tag rename failed", bind: {
                  sqlite3_bind_int64($0, 1, newTagId); sqlite3_bind_int64($0, 2, oldTagId)
              }),
              execChecked("DELETE FROM entry_tags WHERE tag_id = ?;", context: "Tag rename failed", bind: {
                  sqlite3_bind_int64($0, 1, oldTagId)
              }),
              execChecked("DELETE FROM tags WHERE id = ?;", context: "Tag rename failed", bind: {
                  sqlite3_bind_int64($0, 1, oldTagId)
              }),
              let affectedIds = entryIds(withTagRowId: newTagId)
        else { return false }

        // Fix the legacy `entries.tags` text column per entry from the junction
        // rows (never by SQL REPLACE(), which would turn "smart" into
        // "smartwork" for art→artwork, and never by decrypting the body).
        for eid in affectedIds {
            // The entry carries `newName` now, so "no tags" here is a failed read.
            guard let tags = fetchTagsForEntry(eid) else { return false }
            let rewritten = tags.map { $0 == oldName ? newName : $0 }
            guard writeTagTextColumn(eid, rewritten, context: "Tag rename failed") else { return false }
        }

        // Rebuild FTS to reflect the renamed tag.
        return reindex ? rebuildFTS() : true
    }

    /// Deletes one tag from every entry (junction rows, tag row, text column and
    /// search index) in one transaction. Returns false (rolled back) on any
    /// failure; deleting a tag that has no row is a successful no-op.
    @discardableResult
    func deleteTag(_ name: String) -> Bool {
        beginTransaction()
        let ok = applyTagDelete(name)
        if !ok { flagTransactionFailure() }
        return endTransaction() && ok
    }

    func applyTagDelete(_ name: String) -> Bool {
        let lookup = trackingReads { tagRowId(name) }
        guard !lookup.failed else { return false }
        guard let tagId = lookup.value else { return true }

        // Collect affected entries before severing the junction rows, so their
        // `entries.tags` text column can be rewritten afterwards.
        guard let affectedIds = entryIds(withTagRowId: tagId),
              execChecked("DELETE FROM entry_tags WHERE tag_id = ?;", context: "Tag delete failed", bind: {
                  sqlite3_bind_int64($0, 1, tagId)
              }),
              execChecked("DELETE FROM tags WHERE id = ?;", context: "Tag delete failed", bind: {
                  sqlite3_bind_int64($0, 1, tagId)
              })
        else { return false }

        for eid in affectedIds {
            // Remaining tags from the junction (no body decryption); an entry
            // may legitimately have none left.
            guard case .success(let left) = fetchTagsForEntryChecked(eid) else { return false }
            let remaining = left.filter { $0 != name }
            guard writeTagTextColumn(eid, remaining, context: "Tag delete failed"),
                  let title = entryTitle(eid)
            else { return false }
            SearchIndex(connection: connection).updateFTS(Self.ftsProbe(id: eid, title: title, tags: remaining))
        }
        return !transactionFailed
    }

    // MARK: Tag mutation helpers

    /// `tags.id` for `name`; nil when there is no such row or the read failed
    /// (a failure is also counted in `readFailureCount`).
    private func tagRowId(_ name: String) -> Int64? {
        scalarInt("SELECT id FROM tags WHERE name = ?;", context: "tagRowId", bind: { self.bindText($0, index: 1, value: name) })
    }

    /// Entry ids linked to a tag row, fully read (and the statement finalized)
    /// before the caller writes; nil when the read failed.
    private func entryIds(withTagRowId tagId: Int64) -> [String]? {
        query("SELECT entry_id FROM entry_tags WHERE tag_id = ?;", context: "entryIds(withTagRowId:)",
              bind: { sqlite3_bind_int64($0, 1, tagId) }, row: { $0.optionalText(0) })
    }

    /// The (plaintext) title for the search index; nil when missing or unreadable.
    private func entryTitle(_ id: String) -> String? {
        scalarText("SELECT title FROM entries WHERE id = ?;", context: "entryTitle", bind: { self.bindText($0, index: 1, value: id) })
    }

    private func writeTagTextColumn(_ id: String, _ tags: [String], context: String) -> Bool {
        execChecked("UPDATE entries SET tags = ? WHERE id = ?;", context: context) { stmt in
            bindText(stmt, index: 1, value: tags.joined(separator: ","))
            bindText(stmt, index: 2, value: id)
        }
    }

    /// The fields `updateFTS` reads (id, title, tags); the body is never needed.
    static func ftsProbe(id: String, title: String, tags: [String]) -> JournalEntry {
        JournalEntry(id: id, title: title, body: "", mood: .neutral, tags: tags,
                     createdAt: Date(), updatedAt: Date(), isPinned: false, isFavorite: false,
                     isArchived: false, deletedAt: nil, isHidden: false, attachments: [])
    }

    /// Rebuilds the FTS index inside a transaction — the delete+insert pair
    /// must never be observed half-applied. Since V8 bodies are ciphertext, so
    /// the index only carries title and tags.
    @discardableResult
    func rebuildFTS() -> Bool {
        SearchIndex(connection: connection).reindexFTS()
    }

    /// `.success([])` only when the entry provably has no junction tags.
    func fetchTagsForEntryChecked(_ entryId: String) -> Result<[String], ReadFailure> {
        let read = trackingReads { fetchTagsForEntry(entryId) }
        return read.failed ? .failure(ReadFailure(context: "fetchTagsForEntry")) : .success(read.value ?? [])
    }
}
