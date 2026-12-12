import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Checked read variants (data #5): "missing" and "failed" are different
/// answers, and trackingReads replaces hand-diffing readFailureCount.
@MainActor
@Suite("Checked reads", .serialized)
struct CheckedReadTests {
    @Test("fetchEntryChecked tells a missing entry from a failed read")
    func fetchEntryChecked() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("checked-entry")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.title = "Here"
        db.saveEntry(e)
        #expect(try db.fetchEntryChecked(id: e.id).get()?.title == "Here")
        #expect(try db.fetchEntryChecked(id: "missing").get() == nil)
        db.sabotageTableForTesting("entries")
        let failed = db.fetchEntryChecked(id: e.id)
        db.restoreTableForTesting("entries")
        #expect(throws: ReadFailure.self) { try failed.get() }
    }

    @Test("fetchTagsForEntryChecked tells no tags from a failed read")
    func fetchTagsChecked() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("checked-tags")
        defer { try? FileManager.default.removeItem(at: root) }
        var tagged = JournalEntry.new()
        tagged.tags = ["b", "a"]
        db.saveEntry(tagged)
        let plain = JournalEntry.new()
        db.saveEntry(plain)
        #expect(try db.fetchTagsForEntryChecked(tagged.id).get() == ["a", "b"])
        #expect(try db.fetchTagsForEntryChecked(plain.id).get() == [])
        db.sabotageTableForTesting("entry_tags")
        let failed = db.fetchTagsForEntryChecked(tagged.id)
        db.restoreTableForTesting("entry_tags")
        #expect(throws: ReadFailure.self) { try failed.get() }
    }

    @Test("trackingReads reports failures only from reads inside the closure")
    func trackingReadsScopes() {
        let (root, _, db) = DataHardeningEnv.tempDB("checked-tracking")
        defer { try? FileManager.default.removeItem(at: root) }
        let ok = db.trackingReads { db.allTagNames() }
        #expect(!ok.failed)
        db.noteReadFailure("outside")
        let bad = db.trackingReads { db.query("SELECT x FROM nowhere;") { $0.text(0) } }
        #expect(bad.failed && bad.value == nil)
        #expect(!db.trackingReads { 1 }.failed)
    }

    @Test("spotlight candidates are nil on a failed read, never an empty list")
    func spotlightCandidatesChecked() {
        let (root, _, db) = DataHardeningEnv.tempDB("checked-spotlight")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.title = "Indexed"
        db.saveEntry(e)
        #expect(db.spotlightCandidates()?.map(\.id) == [e.id])
        db.sabotageTableForTesting("entries")
        #expect(db.spotlightCandidates() == nil)
        db.restoreTableForTesting("entries")
    }
}
