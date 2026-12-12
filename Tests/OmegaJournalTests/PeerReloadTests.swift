import AppKit
import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// Notebook-wide changes, drag-and-drop and imports made in one window must
// reach the other windows on the same journal (R1 shell patches applied by
// the data track). Before, only the writing window re-read its lists.

@Suite("Peer windows see notebook, drop and import changes", .serialized)
@MainActor
struct PeerReloadTests {
    init() {
        TestSharedEnvironment.pin()
        _ = NSApplication.shared
    }

    @Test("creating, renaming and deleting a notebook reloads the other window")
    func notebookChangesReachPeers() throws {
        let f = CrossWindowConsistencyTests.makeFixture(registered: true)
        defer { f.tearDown() }
        let created = try #require(f.a.createJournal(name: "Peer notebook", colorHex: TagColors.palette[1]))
        #expect(f.b.journals.contains { $0.id == created.id })

        f.a.updateJournal(created, name: "Renamed peer notebook", colorHex: TagColors.palette[2])
        #expect(f.b.journals.first { $0.id == created.id }?.name == "Renamed peer notebook")

        f.a.moveToJournal(ids: [f.entryId], journalId: created.id)
        #expect(f.b.entry(id: f.entryId)?.journalId == created.id)

        let renamed = try #require(f.a.journal(id: created.id))
        f.a.deleteJournal(renamed)
        #expect(!f.b.journals.contains { $0.id == created.id })
        #expect(f.b.entry(id: f.entryId)?.journalId == JournalDefaults.defaultJournalId)
    }

    @Test("dropping entries on Archive or on a tag updates the other window")
    func dropsReachPeers() throws {
        let f = CrossWindowConsistencyTests.makeFixture(registered: true)
        defer { f.tearDown() }
        f.a.dropEntries(ids: [f.entryId], onTag: "dropped")
        #expect(f.b.entry(id: f.entryId)?.tags.contains("dropped") == true)

        f.a.dropEntriesOnArchive(ids: [f.entryId])
        #expect(f.b.entries.contains { $0.id == f.entryId } == false)
        #expect(f.b.archivedEntries.contains { $0.id == f.entryId })
        // Edit ▸ Undo is still registered in the window that made the change.
        #expect(f.a.libraryUndoManager.canUndo)
        #expect(f.a.libraryUndoManager.undoActionName == "Archive")
    }

    @Test("an import that adds entries reloads the other window")
    func importReachesPeers() throws {
        let f = CrossWindowConsistencyTests.makeFixture(registered: true)
        defer { f.tearDown() }
        let file = f.root.appendingPathComponent("peer-import.md")
        try "# Imported for peers\n\nBody from a file.".write(to: file, atomically: true, encoding: .utf8)
        let report = f.a.importMarkdownFiles([file], toast: false)
        #expect(report.added == 1)
        #expect(f.b.entries.contains { $0.title == "Imported for peers" })
    }

    @Test("restoring a backup reloads the other window")
    func restoreReachesPeers() throws {
        let f = CrossWindowConsistencyTests.makeFixture(registered: true)
        defer { f.tearDown() }
        // Stand-in for a restored file: rows the windows have not read yet.
        var restored = JournalEntry.new()
        restored.title = "Arrived with a restore"
        #expect(f.db.saveEntry(restored))
        #expect(!f.b.entries.contains { $0.id == restored.id })
        f.a.reloadAfterRestore()
        #expect(f.b.entries.contains { $0.id == restored.id })
    }
}
