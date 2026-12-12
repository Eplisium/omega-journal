import Foundation
import Testing
import SQLite3
import OmegaJournalCore
@testable import OmegaJournal

/// The `EntryColumn` table (data #1) must generate exactly the SQL the
/// hand-written strings had, and every column must round-trip.
@MainActor
@Suite("Entry column table")
struct EntryColumnTableTests {
    // Captured verbatim from DatabaseManager+Entries.swift at 28ec265.
    static let selectBefore =
        "e.id, e.title, e.body_enc, e.mood, e.tags, e.created_at, e.updated_at, e.is_pinned, e.is_favorite, e.deleted_at, e.is_archived, e.word_count, e.is_hidden, e.body, e.journal_id"
    static let preserveBefore = "INSERT INTO entries (id, title, body_enc, mood, tags, created_at, updated_at, is_pinned, is_favorite, is_archived, deleted_at, word_count, is_hidden, journal_id)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\nON CONFLICT(id) DO UPDATE SET\n    title=excluded.title, mood=excluded.mood,\n    tags=excluded.tags, updated_at=excluded.updated_at,\n    is_pinned=excluded.is_pinned, is_favorite=excluded.is_favorite,\n    is_archived=excluded.is_archived, deleted_at=excluded.deleted_at,\n    is_hidden=excluded.is_hidden, journal_id=excluded.journal_id;"
    static let replaceBefore = "INSERT INTO entries (id, title, body_enc, mood, tags, created_at, updated_at, is_pinned, is_favorite, is_archived, deleted_at, word_count, is_hidden, journal_id)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\nON CONFLICT(id) DO UPDATE SET\n    title=excluded.title, body='', body_enc=excluded.body_enc, mood=excluded.mood,\n    tags=excluded.tags, updated_at=excluded.updated_at,\n    is_pinned=excluded.is_pinned, is_favorite=excluded.is_favorite,\n    is_archived=excluded.is_archived, deleted_at=excluded.deleted_at,\n    word_count=excluded.word_count, is_hidden=excluded.is_hidden, journal_id=excluded.journal_id;"

    @Test("generated SQL is byte-identical to the hand-written strings")
    func generatedSQLIsByteIdentical() {
        #expect(DatabaseManager.entryColumns == Self.selectBefore)
        #expect(EntryColumn.upsertPreservingBodySQL == Self.preserveBefore)
        #expect(EntryColumn.upsertReplacingBodySQL == Self.replaceBefore)
        #expect(Array(EntryColumn.upsertPreservingBodySQL.utf8) == Array(Self.preserveBefore.utf8))
        #expect(Array(EntryColumn.upsertReplacingBodySQL.utf8) == Array(Self.replaceBefore.utf8))
    }

    @Test("positions and bind indexes are consistent")
    func positionsAndBinds() {
        #expect(EntryColumn.allCases.map(\.rawValue) == Array(0..<15))
        #expect(EntryColumn.upsertOrder.count == 14)
        #expect(Set(EntryColumn.upsertOrder).count == 14)
        #expect(EntryColumn.body.bindIndex == nil)
        #expect(EntryColumn.upsertOrder.enumerated().allSatisfy { $0.element.bindIndex == Int32($0.offset + 1) })
        #expect(Set(EntryColumn.allCases.filter { $0.upsertRole != .notWritten }) == Set(EntryColumn.upsertOrder))
    }

    @Test("every column round-trips through save and fetch")
    func everyColumnRoundTrips() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("entry-columns")
        defer { try? FileManager.default.removeItem(at: root) }
        let notebook = try #require(db.createJournal(name: "Columns"))
        var e = JournalEntry.new()
        e.title = "Column title"
        e.body = "four little body words"
        e.mood = .great
        e.tags = ["alpha", "beta"]
        e.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        e.updatedAt = Date(timeIntervalSince1970: 1_700_000_500)
        e.isPinned = true
        e.isFavorite = true
        e.isArchived = true
        e.deletedAt = Date(timeIntervalSince1970: 1_700_000_900)
        e.isHidden = true
        e.journalId = notebook.id
        #expect(db.saveEntry(e))

        let back = try #require(db.fetchEntry(id: e.id))
        #expect(back.id == e.id)
        #expect(back.title == e.title)
        #expect(back.body == e.body)
        #expect(back.mood == .great)
        #expect(back.tags == ["alpha", "beta"])
        #expect(back.createdAt == e.createdAt)
        #expect(back.updatedAt == e.updatedAt)
        #expect(back.isPinned && back.isFavorite && back.isArchived && back.isHidden)
        #expect(back.deletedAt == e.deletedAt)
        #expect(back.journalId == notebook.id)

        // Stored representation, column by column.
        func stored(_ column: EntryColumn) -> String? {
            db.scalarText("SELECT CAST(\(column.sqlName) AS TEXT) FROM entries WHERE id = ?;",
                          bind: { db.bindText($0, index: 1, value: e.id) })
        }
        #expect(stored(.wordCount) == "4")
        #expect(stored(.tags) == "alpha,beta")
        #expect(stored(.body) == "")
        #expect(stored(.isArchived) == "1")
        #expect(db.rawBodyEncForTesting(id: e.id) != nil)

        // Clearing nullable / boolean columns round-trips too.
        var cleared = back
        cleared.deletedAt = nil
        cleared.isPinned = false
        cleared.isHidden = false
        #expect(db.saveEntry(cleared))
        let again = try #require(db.fetchEntry(id: e.id))
        #expect(again.deletedAt == nil && !again.isPinned && !again.isHidden && again.isFavorite)
    }

    @Test("rowFields ignores the stored word_count; the count comes from the body")
    func storedWordCountIsNotRead() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("entry-wordcount")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.body = "three words here"
        db.saveEntry(e)
        #expect(db.exec("UPDATE entries SET word_count = 999 WHERE id = '\(e.id)';"))
        db.clearBodyCache()
        #expect(try #require(db.fetchEntry(id: e.id)).wordCount == 3)
    }

    @Test("a legacy plaintext row (NULL body_enc) reads its body from the body column")
    func legacyBodyFallback() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("entry-legacy")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.body = "sealed"
        db.saveEntry(e)
        db.legacyPlaintextForTesting(id: e.id, body: "plain legacy text")
        db.clearBodyCache()
        #expect(try #require(db.fetchEntry(id: e.id)).body == "plain legacy text")
    }
}
