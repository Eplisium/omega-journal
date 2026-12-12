import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// Writes that used to bypass the save-failure system: restoring a version
// (unchecked `saveEntry`, toast regardless) and the "create, then save again
// to set the mood" paths of Quick Capture and Siri/Shortcuts.

@Suite("Snapshot write path: restore and create with mood", .serialized)
@MainActor
struct SnapshotWritePathTests {
    init() { TestSharedEnvironment.pin() }

    static func makeVM() -> (URL, DatabaseManager, JournalViewModel) {
        let (root, db) = DataSafetyTests.makeDB()
        return (root, db, JournalViewModel(database: db))
    }

    @Test("a restore that can't be written is not announced and a stale unsaved snapshot can't undo it")
    func restoreFailureKeepsRestoredText() throws {
        let (root, db, vm) = Self.makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let created = vm.createEntry(title: "SWP entry", body: "version one")
        vm.stopEditing()
        vm.snapshotRevision(of: created)
        let rev = try #require(vm.revisions(for: created).first)
        let beforeEdit = try #require(vm.entry(id: created.id))
        vm.updateBody("version two", for: beforeEdit)
        #expect(db.fetchEntry(id: created.id)?.body == "version two")

        // A later edit failed to save and is waiting to be retried.
        vm.saveWriterOverride = { _ in throw SQLiteError.message("disk I/O error") }
        let current = try #require(vm.entry(id: created.id))
        vm.startEditing(current)
        var edited = current
        edited.body = "stale unsaved edit"
        vm.autoSave(edited)
        vm.flushPendingSave()
        #expect(vm.hasUnsavedChanges(entryId: created.id))
        vm.stopEditing()

        vm.toast = nil
        let toRestore = try #require(vm.entry(id: created.id))
        let restored = try #require(vm.restoreRevision(rev, for: toRestore))
        #expect(restored.body == "version one")
        // Still failing: no "Restored" toast, the restored text is what waits to be saved.
        #expect(vm.toast?.message.hasPrefix("Restored") != true)
        #expect(vm.saveState.isFailed)
        #expect(vm.unsavedSnapshots[created.id]?.body == "version one")
        #expect(vm.entry(id: created.id)?.body == "version one")

        // Storage works again: the retry writes the restored text, not the stale edit.
        vm.saveWriterOverride = nil
        #expect(vm.retryFailedSaves())
        #expect(db.fetchEntry(id: created.id)?.body == "version one")
        #expect(db.fetchEntry(id: created.id)?.title == "SWP entry")
    }

    @Test("a restore that is written is announced and clears an older unsaved snapshot")
    func restoreSuccessSupersedesSnapshot() throws {
        let (root, db, vm) = Self.makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let created = vm.createEntry(title: "SWP ok", body: "first")
        vm.stopEditing()
        vm.snapshotRevision(of: created)
        let rev = try #require(vm.revisions(for: created).first)
        let beforeEdit = try #require(vm.entry(id: created.id))
        vm.updateBody("second", for: beforeEdit)
        // An unsaved snapshot the next retry would still fail to write.
        var stale = try #require(vm.entry(id: created.id))
        stale.body = "stale"
        vm.unsavedSnapshots[created.id] = stale
        var writes = 0
        vm.saveWriterOverride = { entry in
            writes += 1
            // The retry of the stale snapshot fails; the restore itself succeeds.
            if entry.body == "stale" { throw SQLiteError.message("disk I/O error") }
            try db.saveEntryChecked(entry)
        }
        vm.toast = nil
        let toRestore = try #require(vm.entry(id: created.id))
        _ = try #require(vm.restoreRevision(rev, for: toRestore))
        #expect(writes >= 2)
        #expect(vm.unsavedSnapshots[created.id] == nil)
        #expect(!vm.saveState.isFailed)
        #expect(vm.toast?.message.hasPrefix("Restored") == true)
        #expect(db.fetchEntry(id: created.id)?.body == "first")
    }

    @Test("createEntry(mood:) stores the mood in its single write")
    func createWithMood() throws {
        let (root, db, vm) = Self.makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        var writes: [Mood] = []
        vm.saveWriterOverride = { entry in
            writes.append(entry.mood)
            try db.saveEntryChecked(entry)
        }
        let e = vm.createEntry(body: "SWP mood", mood: .great)
        #expect(e.mood == .great)
        #expect(writes == [.great])
        #expect(db.fetchEntry(id: e.id)?.mood == .great)
        // Not a blank draft: Done keeps it.
        vm.stopEditing()
        #expect(db.fetchEntry(id: e.id) != nil)
        #expect(vm.createEntry(body: "SWP default").mood == .neutral)
    }

    @Test("Siri/Shortcuts New Entry with a mood writes once and never past a failed save")
    func appCommandNewEntryWithMood() throws {
        let (root, db, vm) = Self.makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        // Storage refuses the write: the old second, unchecked saveEntry
        // stored the entry anyway, outside the save-failure system.
        vm.saveWriterOverride = { _ in throw SQLiteError.message("disk I/O error") }
        var selection: SidebarItem? = .today
        AppCommandHandling.perform(.newEntry(title: "SWP siri", body: "from Siri", mood: .good), vm: vm,
                                   selection: &selection)
        let created = try #require(vm.entries.first { $0.title == "SWP siri" })
        #expect(created.mood == .good)
        #expect(vm.hasUnsavedChanges(entryId: created.id))
        #expect(db.fetchEntry(id: created.id) == nil)
        vm.saveWriterOverride = nil
        #expect(vm.retryFailedSaves())
        #expect(db.fetchEntry(id: created.id)?.mood == .good)
        vm.stopEditing()
    }

    @Test("Log Mood with no entry today creates one check-in with that mood")
    func logMoodCreates() throws {
        let (root, db, vm) = Self.makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        var writes = 0
        vm.saveWriterOverride = { entry in
            writes += 1
            try db.saveEntryChecked(entry)
        }
        var selection: SidebarItem? = .today
        AppCommandHandling.logMood(.bad, vm: vm, selection: &selection)
        let created = try #require(vm.entries.first { $0.title == "Mood check-in" })
        #expect(writes == 1)
        #expect(db.fetchEntry(id: created.id)?.mood == .bad)
        #expect(vm.toast?.message == "Mood logged: Bad")
        vm.stopEditing()
    }
}
