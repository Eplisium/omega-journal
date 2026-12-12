import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Version history must count words like the entry row does, read its
/// history once per autosave, export in one query, and never prune from a
/// read that failed (data #12).
@MainActor
@Suite("Revision history consistency", .serialized)
struct RevisionHistoryConsistencyTests {
    private func stampedBody(_ rest: String) -> String {
        EntryStampCodec.join(stamp: EntryStamp(location: "Harbor Street Market Square"), rest: rest)
    }

    @Test("new revisions store the entry's word count, excluding the place stamp")
    func snapshotUsesEntryWordCount() {
        let (root, _, db) = DataHardeningEnv.tempDB("rev-words")
        defer { try? FileManager.default.removeItem(at: root) }
        var entry = JournalEntry.new()
        entry.title = "Stamped"
        entry.body = stampedBody("one two three")
        #expect(JournalEntry.countWords(entry.body) == 3)
        #expect(MarkdownLogic.wordCount(entry.body) != 3)   // the stamp would be counted
        db.saveEntry(entry)
        #expect(db.snapshotRevision(of: entry, isAuto: false) != .skip)
        #expect(db.revisions(entryId: entry.id).first?.wordCount == 3)

        // Coalesced burst (replaceLatest) uses the same count.
        entry.body = stampedBody("one two three four")
        let t0 = Date()
        db.snapshotRevision(of: entry, isAuto: true, now: t0)
        entry.body = stampedBody("one two three four five")
        db.snapshotRevision(of: entry, isAuto: true, now: t0.addingTimeInterval(1))
        #expect(db.revisions(entryId: entry.id).first?.wordCount == 5)
    }

    @Test("imported revisions use the entry's word count")
    func importUsesEntryWordCount() {
        let (root, _, db) = DataHardeningEnv.tempDB("rev-import")
        defer { try? FileManager.default.removeItem(at: root) }
        var entry = JournalEntry.new()
        entry.body = "x"
        db.saveEntry(entry)
        #expect(db.importRevision(entryId: entry.id, title: "Old", body: stampedBody("alpha beta"),
                                  createdAt: Date(timeIntervalSince1970: 1_000), isAuto: false))
        #expect(db.revisions(entryId: entry.id).first?.wordCount == 2)
    }

    @Test("revisionsWithBodies matches the per-row path and counts unopenable versions")
    func batchedBodiesMatchPerRowReads() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("rev-batch")
        defer { try? FileManager.default.removeItem(at: root) }
        var entry = JournalEntry.new()
        entry.body = "seed"
        db.saveEntry(entry)
        for (i, body) in ["first", "second", "third"].enumerated() {
            db.importRevision(entryId: entry.id, title: "T\(i)", body: body,
                              createdAt: Date(timeIntervalSince1970: Double(1_000 + i)), isAuto: false)
        }
        let perRow = db.revisions(entryId: entry.id).compactMap { r in
            db.revisionBody(id: r.id).map { ExportManager.JSONRevision(createdAt: r.createdAt, title: r.title, body: $0, isAuto: r.isAuto) }
        }
        let counted = db.exportRevisionsCounted(for: entry)
        #expect(counted.failed == 0)
        #expect(counted.revisions == perRow)
        #expect(counted.revisions.map(\.body) == ["third", "second", "first"])
        #expect(db.exportRevisions(for: entry) == perRow)

        let damaged = try #require(db.revisions(entryId: entry.id).dropFirst().first)
        #expect(db.exec("UPDATE entry_revisions SET body_enc = X'00' WHERE id = '\(damaged.id)';"))
        let after = db.exportRevisionsCounted(for: entry)
        #expect(after.failed == 1)
        #expect(after.revisions.map(\.body) == ["third", "first"])
    }

    @Test("a history that can't be read is never pruned or snapshotted")
    func failedReadNeverPrunes() {
        let (root, _, db) = DataHardeningEnv.tempDB("rev-failed-read")
        defer { try? FileManager.default.removeItem(at: root) }
        var entry = JournalEntry.new()
        entry.body = "kept"
        db.saveEntry(entry)
        // Far older than every retention bucket: a prune from a good read deletes some.
        for i in 0..<40 {
            db.importRevision(entryId: entry.id, title: "", body: "v\(i)",
                              createdAt: Date(timeIntervalSince1970: Double(1_000 + i * 60)), isAuto: true)
        }
        let stored = db.revisions(entryId: entry.id).count
        #expect(stored == 40)

        // The table still exists but the metadata SELECT can't prepare.
        #expect(db.exec("ALTER TABLE entry_revisions RENAME COLUMN word_count TO word_count_hidden;"))
        let failures = db.readFailureCount
        #expect(db.revisionsChecked(entryId: entry.id) == nil)
        #expect(db.readFailureCount > failures)
        db.pruneRevisions(entryId: entry.id)
        #expect(db.snapshotRevision(of: entry, isAuto: false) == .skip)
        #expect(db.exec("ALTER TABLE entry_revisions RENAME COLUMN word_count_hidden TO word_count;"))

        #expect(db.revisions(entryId: entry.id).count == stored)
    }
}
