import Darwin
import Foundation
import Testing
@testable import OmegaJournal

@Suite("Archive and trash lifecycle", .serialized, .lockState)
@MainActor
struct ArchiveTrashLifecycleTests {
    /// Points the process-global env vars at a unique temp database. The
    /// DatabaseManager singleton binds to whichever path is set the first time
    /// it is constructed, so tests must clean up anything they create.
    private static func makeIsolatedDatabase() throws {
        TestSharedEnvironment.pin()
    }

    @MainActor
    @Test("pending autosave cannot resurrect a trashed entry")
    func pendingAutosaveCannotResurrectTrashedEntry() async throws {
        try Self.makeIsolatedDatabase()
        let vm = JournalViewModel()
        let entry = vm.createEntry(title: "Autosave race entry", body: "Typed just before trashing.")

        // Schedule the 700 ms debounced save, then trash the entry before it fires.
        vm.autoSave(entry)
        let debounce = TestWait.pendingAutosave(vm)
        vm.deleteEntry(entry)

        // Wait until the debounce fired or was cancelled; the stale write must not un-trash the row.
        #expect(await TestWait.settled(debounce))

        #expect(vm.db.fetchEntry(id: entry.id)?.isTrashed == true)
        #expect(vm.trashedEntries.contains { $0.id == entry.id })

        // Keep the shared singleton database empty for the other tests.
        vm.db.hardDeleteEntry(id: entry.id)
    }

    @MainActor
    @Test("export snapshot includes archived and trashed entries")
    func exportSnapshotIncludesArchivedAndTrashedEntries() throws {
        try Self.makeIsolatedDatabase()
        let vm = JournalViewModel()
        let active = vm.createEntry(title: "Export active", body: "x")
        let archived = vm.createEntry(title: "Export archived", body: "x")
        vm.toggleArchive(archived)
        let trashed = vm.createEntry(title: "Export trashed", body: "x")
        vm.deleteEntry(trashed)

        let exportedIDs = Set(vm.db.fetchAllEntriesForExport().map(\.id))
        #expect(exportedIDs.contains(active.id))
        #expect(exportedIDs.contains(archived.id))
        #expect(exportedIDs.contains(trashed.id))

        // Keep the shared singleton database empty for the other tests.
        for id in [active.id, archived.id, trashed.id] { vm.db.hardDeleteEntry(id: id) }
    }

    @MainActor
    @Test("bulk storage operations keep every collection synchronized")
    func bulkStorageOperationsKeepCollectionsSynchronized() throws {
        // Asserts on empty collections, so it needs a journal nobody else writes to:
        // a private database, not the run-wide shared one other suites fill in parallel.
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("omega-journal-lifecycle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = DatabaseManager(databasePath: root.appendingPathComponent("journal.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("attachments", isDirectory: true).path)
        let vm = JournalViewModel(database: db)
        #expect(vm.entries.isEmpty)

        let first = vm.createEntry(title: "First lifecycle entry", body: "A testable journal entry.")
        let second = vm.createEntry(title: "Second lifecycle entry", body: "Another testable journal entry.")
        let ids: Set<String> = [first.id, second.id]

        vm.bulkSelection = ids
        vm.bulkArchive()
        #expect(vm.entries.isEmpty)
        #expect(Set(vm.archivedEntries.map(\.id)) == ids)
        #expect(vm.bulkSelection.isEmpty)
        #expect(!vm.isBulkSelecting)

        // Archived entries used to be absent from the active-only bulk lookup.
        vm.bulkSelection = [first.id]
        vm.bulkFavorite()
        #expect(vm.archivedEntries.first(where: { $0.id == first.id })?.isFavorite == true)

        // Single-entry mutations must update storage collections too, not only
        // the active-library array.
        let favoritedArchiveEntry = try #require(vm.archivedEntries.first(where: { $0.id == first.id }))
        vm.toggleFavorite(favoritedArchiveEntry)
        #expect(vm.archivedEntries.first(where: { $0.id == first.id })?.isFavorite == false)

        let archivedSecond = try #require(vm.archivedEntries.first(where: { $0.id == second.id }))
        vm.setMood(.great, for: archivedSecond)
        #expect(vm.archivedEntries.first(where: { $0.id == second.id })?.mood == .great)

        // Archived entries must be resolvable by the reader/editor, and an
        // autosave must update the Archive card immediately and on disk.
        let editableArchiveEntry = try #require(vm.archivedEntries.first(where: { $0.id == first.id }))
        vm.select(editableArchiveEntry)
        #expect(vm.selectedEntry?.id == first.id)
        vm.startEditing(editableArchiveEntry)
        #expect(vm.editingEntry?.id == first.id)
        var renamedArchiveEntry = try #require(vm.editingEntry)
        renamedArchiveEntry.title = "Renamed lifecycle entry"
        vm.autoSave(renamedArchiveEntry)
        // W2 editor: the keystroke path only queues the draft; readers by id
        // see it at once, the Archive card is patched when the save lands.
        #expect(vm.entry(id: first.id)?.title == "Renamed lifecycle entry")
        vm.flushPendingSave()
        #expect(vm.archivedEntries.first(where: { $0.id == first.id })?.title == "Renamed lifecycle entry")
        #expect(vm.db.fetchEntry(id: first.id)?.title == "Renamed lifecycle entry")
        vm.stopEditing()

        // Storage collections should search their own records while preserving
        // the active-library FTS search isolation.
        vm.searchText = "Renamed lifecycle"
        vm.refreshQuery()
        #expect(vm.entriesMatchingCurrentSearch(in: vm.archivedEntries).map(\.id) == [first.id])

        // Locked hidden entries never match their body text in a storage search.
        BiometricAuth.shared.lock()
        let hiddenArchiveEntry = try #require(vm.archivedEntries.first(where: { $0.id == second.id }))
        vm.toggleHidden(hiddenArchiveEntry)
        vm.searchText = "Another testable"
        vm.refreshQuery()
        #expect(vm.entriesMatchingCurrentSearch(in: vm.hiddenEntries).isEmpty)

        // A filtered-away row must not remain eligible for a bulk operation.
        vm.bulkSelection = ids
        vm.retainBulkSelection(in: [first.id])
        #expect(vm.bulkSelection == [first.id])
        vm.searchText = ""
        vm.refreshQuery()

        vm.bulkSelection = ids
        vm.bulkMoveToTrash()
        #expect(vm.archivedEntries.isEmpty)
        #expect(Set(vm.trashedEntries.map(\.id)) == ids)
        #expect(vm.bulkSelection.isEmpty)

        // Restore preserves the prior archive state rather than silently moving
        // an archived entry into the active library.
        vm.bulkSelection = ids
        vm.bulkRestoreFromTrash()
        #expect(vm.trashedEntries.isEmpty)
        #expect(Set(vm.archivedEntries.map(\.id)) == ids)

        vm.bulkSelection = ids
        vm.bulkUnarchive()
        #expect(vm.archivedEntries.isEmpty)
        #expect(Set(vm.entries.map(\.id)) == ids)

        vm.bulkSelection = ids
        vm.bulkMoveToTrash()
        vm.bulkSelection = ids
        vm.bulkDeleteForever()
        #expect(vm.entries.isEmpty)
        #expect(vm.archivedEntries.isEmpty)
        #expect(vm.trashedEntries.isEmpty)
        #expect(vm.hiddenEntries.isEmpty)
        #expect(vm.db.fetchEntry(id: first.id) == nil)
        #expect(vm.db.fetchEntry(id: second.id) == nil)
    }
}
