import Foundation
import CryptoKit
import SQLite3
import OmegaJournalCore

// MARK: - Revision repository
//
// Version history (`entry_revisions`): snapshots per `RevisionPolicy`,
// retention pruning, sealed bodies opened on demand. Holds the shared
// connection plus the two pieces of entry state it must respect, handed in
// by `DatabaseManager` (which forwards its historical method names here,
// RevisionStore.swift): where key failures are reported, and which entries
// couldn't be decrypted (never snapshot those — the stored text is unknown).

struct RevisionRepository: ConnectionBacked {
    let connection: DatabaseConnection
    /// Reports a Keychain/key failure once (DatabaseManager.noteKeyError).
    let noteKeyError: (JournalCrypto.KeyError) -> Void
    /// Entries whose body couldn't be opened on the last read.
    let isEntryUnreadable: (String) -> Bool

    /// Newest first. Metadata only — bodies are decrypted on demand via `revisionBody(id:)`.
    func revisions(entryId: String) -> [EntryRevision] {
        revisionsChecked(entryId: entryId) ?? []
    }

    /// `revisions(entryId:)`, but nil when the read failed or stopped part-way
    /// (also counted in `readFailureCount`): a partial list must never be
    /// mistaken for the whole history, e.g. when deciding what to prune.
    func revisionsChecked(entryId: String) -> [EntryRevision]? {
        guard tableExists("entry_revisions") else { return [] }
        guard let stmt = prepareRead("SELECT id, entry_id, created_at, title, word_count, is_auto FROM entry_revisions WHERE entry_id = ? ORDER BY created_at DESC;",
                                     context: "revisions")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: entryId)
        return collectRows(stmt, context: "revisions") { Self.revisionRow($0.stmt) }
    }

    /// Columns 0-5 of a revision row (id, entry_id, created_at, title, word_count, is_auto).
    private static func revisionRow(_ stmt: OpaquePointer?) -> EntryRevision {
        EntryRevision(
            id: sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "",
            entryId: sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "",
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            title: sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "",
            wordCount: Int(sqlite3_column_int(stmt, 4)),
            isAuto: sqlite3_column_int(stmt, 5) != 0)
    }

    /// Every revision of an entry with its decrypted body, newest first, in
    /// ONE query with the key loaded once (exports). `failed` counts stored
    /// versions whose text couldn't be opened; nil when the read failed.
    func revisionsWithBodies(entryId: String) -> (revisions: [(revision: EntryRevision, body: String)], failed: Int)? {
        guard tableExists("entry_revisions") else { return ([], 0) }
        guard let stmt = prepareRead("SELECT id, entry_id, created_at, title, word_count, is_auto, body_enc FROM entry_revisions WHERE entry_id = ? ORDER BY created_at DESC;",
                                     context: "revisionsWithBodies")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: entryId)
        guard let rows = collectRows(stmt, context: "revisionsWithBodies", row: { (Self.revisionRow($0.stmt), $0.blob(6)) })
        else { return nil }
        guard !rows.isEmpty else { return ([], 0) }
        let key: SymmetricKey
        do {
            key = try JournalCrypto.key()
        } catch {
            if let keyError = error as? JournalCrypto.KeyError { noteKeyError(keyError) }
            return ([], rows.count)
        }
        var opened: [(revision: EntryRevision, body: String)] = []
        for (revision, sealed) in rows {
            if let sealed, let text = try? JournalCrypto.decryptString(sealed, using: key) {
                opened.append((revision, text))
            }
        }
        return (opened, rows.count - opened.count)
    }

    func revisionCount(entryId: String) -> Int {
        guard let stmt = prepareRead("SELECT COUNT(*) FROM entry_revisions WHERE entry_id = ?;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: entryId)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    /// Decrypted body of a revision; nil if missing or undecryptable.
    func revisionBody(id: String) -> String? {
        guard let stmt = prepareRead("SELECT body_enc FROM entry_revisions WHERE id = ?;") else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW, let sealed = blobAt(stmt, index: 0) else { return nil }
        do { return try JournalCrypto.decryptString(sealed) } catch {
            if let keyError = error as? JournalCrypto.KeyError { noteKeyError(keyError) }
            return nil
        }
    }

    /// Takes a snapshot of `entry` following `RevisionPolicy` (skip unchanged / coalesce bursts),
    /// then prunes per the retention schedule. Returns what happened.
    @discardableResult
    func snapshotRevision(of entry: JournalEntry, isAuto: Bool = true, now: Date = Date()) -> RevisionDecision {
        guard tableExists("entry_revisions"), !connection.isReadOnly, !isEntryUnreadable(entry.id) else { return .skip }
        // A history that couldn't be read completely is never pruned or coalesced.
        guard let existing = revisionsChecked(entryId: entry.id) else { return .skip }
        let latest = existing.first
        let latestText = latest.flatMap { revisionBody(id: $0.id) }
        // A title-only change is still a change worth keeping.
        let combinedNew = entry.title + "\u{1}" + entry.body
        let combinedOld = latest.flatMap { l in latestText.map { l.title + "\u{1}" + $0 } }
        var decision = RevisionPolicy.decide(latest: latest?.stamp, latestText: combinedOld,
                                             newText: combinedNew, now: now, isAuto: isAuto)
        if entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { decision = .skip }
        guard decision != .skip else { return .skip }
        guard let sealed = try? JournalCrypto.encryptString(entry.body) else { return .skip }
        // Same count the entry row stores (location/weather stamp excluded).
        let words = JournalEntry.countWords(entry.body)

        let ok = inTransaction {
            var stamps = existing.map(\.stamp)
            if decision == .replaceLatest, let latest {
                execChecked("UPDATE entry_revisions SET created_at = ?, title = ?, body_enc = ?, word_count = ? WHERE id = ?;",
                            context: "Updating revision failed") { stmt in
                    sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
                    bindText(stmt, index: 2, value: entry.title)
                    bindBlob(stmt, index: 3, value: sealed)
                    sqlite3_bind_int(stmt, 4, Int32(words))
                    bindText(stmt, index: 5, value: latest.id)
                }
                stamps[0] = RevisionStamp(id: latest.id, createdAt: now, isAuto: latest.isAuto)
            } else {
                let id = UUID().uuidString
                insertRevisionRow(id: id, entryId: entry.id, title: entry.title, sealedBody: sealed,
                                  wordCount: words, isAuto: isAuto, createdAt: now)
                stamps.insert(RevisionStamp(id: id, createdAt: now, isAuto: isAuto), at: 0)
            }
            // The list just read plus this write: no second metadata read.
            pruneRevisions(stamps, now: now)
        }
        return ok ? decision : .skip
    }

    @discardableResult
    func insertRevisionRow(id: String = UUID().uuidString, entryId: String, title: String, sealedBody: Data, wordCount: Int,
                           isAuto: Bool, createdAt: Date) -> Bool {
        execChecked("INSERT INTO entry_revisions (id, entry_id, created_at, title, body_enc, word_count, is_auto) VALUES (?, ?, ?, ?, ?, ?, ?);",
                    context: "Saving revision failed") { stmt in
            bindText(stmt, index: 1, value: id)
            bindText(stmt, index: 2, value: entryId)
            sqlite3_bind_double(stmt, 3, createdAt.timeIntervalSince1970)
            bindText(stmt, index: 4, value: title)
            bindBlob(stmt, index: 5, value: sealedBody)
            sqlite3_bind_int(stmt, 6, Int32(wordCount))
            sqlite3_bind_int(stmt, 7, isAuto ? 1 : 0)
        }
    }

    /// Imports a revision with its original timestamp (JSON import). Body is sealed here.
    @discardableResult
    func importRevision(entryId: String, title: String, body: String, createdAt: Date, isAuto: Bool) -> Bool {
        guard tableExists("entry_revisions"), let sealed = try? JournalCrypto.encryptString(body) else { return false }
        return insertRevisionRow(entryId: entryId, title: title, sealedBody: sealed,
                                 wordCount: JournalEntry.countWords(body), isAuto: isAuto, createdAt: createdAt)
    }

    /// Prunes per the retention schedule. Nothing is pruned when the history
    /// couldn't be read completely.
    func pruneRevisions(entryId: String, now: Date = Date()) {
        guard let stored = revisionsChecked(entryId: entryId) else { return }
        pruneRevisions(stored.map(\.stamp), now: now)
    }

    /// Prunes from an already-read, complete history (newest first).
    private func pruneRevisions(_ stamps: [RevisionStamp], now: Date) {
        for id in RevisionPolicy.idsToPrune(stamps, now: now) {
            execChecked("DELETE FROM entry_revisions WHERE id = ?;", context: "Pruning revision failed") { stmt in
                bindText(stmt, index: 1, value: id)
            }
        }
    }
}
