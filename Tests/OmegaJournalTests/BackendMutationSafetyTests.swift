import Foundation
import Testing
@testable import OmegaJournal

@Suite("Backend mutation safety", .serialized)
@MainActor
struct BackendMutationSafetyTests {

    @Test("failed immediate actions do not change the displayed entry", arguments: ["pin", "favorite", "mood"])
    func failedImmediateActions(_ action: String) throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        // Database errors reach the user through the window registry.
        let windows = W2ShellWindowRegistry(observeKeyWindows: false)
        windows.register(vm)
        let original = vm.createEntry(title: "Synthetic", body: "body")
        let before = try #require(db.fetchEntry(id: original.id))
        #expect(db.exec("CREATE TRIGGER reject_entry_update BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        switch action {
        case "pin": vm.togglePin(original)
        case "favorite": vm.toggleFavorite(original)
        default: vm.setMood(.good, for: original)
        }
        let visible = try #require(vm.entry(id: original.id))
        let stored = try #require(db.fetchEntry(id: original.id))
        #expect(visible == original)
        #expect(stored == before)
        #expect(vm.toast?.isError == true)
    }

    @Test("failed lifecycle actions do not report success", .lockState, arguments: ["trash", "restore", "archive", "hide", "delete"])
    func failedLifecycleActions(_ action: String) throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        // Database errors reach the user through the window registry.
        let windows = W2ShellWindowRegistry(observeKeyWindows: false)
        windows.register(vm)
        let entry = vm.createEntry(title: "Synthetic lifecycle", body: "body")
        if action == "restore" || action == "delete" { vm.deleteEntry(entry) }
        let current = try #require(vm.entry(id: entry.id))
        let before = try #require(db.fetchEntry(id: entry.id))
        #expect(db.exec("CREATE TRIGGER reject_entry_update BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        #expect(db.exec("CREATE TRIGGER reject_entry_delete BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        switch action {
        case "trash": vm.deleteEntry(current)
        case "restore": vm.restoreFromTrash(current)
        case "archive": vm.toggleArchive(current)
        case "hide": vm.toggleHidden(current)
        default: vm.deleteForever(current)
        }
        #expect(db.fetchEntry(id: entry.id) == before)
        #expect(vm.entry(id: entry.id) != nil)
        #expect(vm.toast?.isError == true)
    }

    enum InjectedError: Error { case failure }

    @Test("permanent deletion refuses to discard an unsaved draft")
    func deleteDoesNotDiscardFailedDraft() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let entry = vm.createEntry(title: "Synthetic", body: "old")
        vm.deleteEntry(entry)
        var draft = try #require(vm.entry(id: entry.id))
        draft.body = "unsaved text"
        vm.saveWriterOverride = { _ in throw InjectedError.failure }
        vm.autoSave(draft)
        vm.deleteForever(draft)
        #expect(db.fetchEntry(id: entry.id) != nil)
        #expect(vm.hasUnsavedChanges(entryId: entry.id))
        #expect(vm.entry(id: entry.id)?.body == "unsaved text")
    }

    @Test("a failed read cannot discard a retryable snapshot")
    func retryReadFailureRetainsSnapshot() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        var draft = vm.createEntry(title: "Synthetic", body: "before")
        draft.body = "unsaved"
        vm.saveWriterOverride = { _ in throw InjectedError.failure }
        vm.autoSave(draft)
        vm.flushPendingSave()
        #expect(vm.hasUnsavedChanges(entryId: draft.id))
        #expect(db.exec("CREATE TEMP VIEW entries AS SELECT id FROM main.entries;"))
        vm.retryUnsavedSnapshots()
        #expect(vm.hasUnsavedChanges(entryId: draft.id))
        #expect(db.exec("DROP VIEW temp.entries;"))
        vm.saveWriterOverride = nil
        #expect(vm.retryFailedSaves())
        #expect(db.fetchEntry(id: draft.id)?.body == "unsaved")
    }

    @Test("delete aborts when attachment enumeration fails")
    func deleteAbortsOnAttachmentReadFailure() {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let entry = vm.createEntry(title: "Synthetic", body: "body")
        #expect(db.exec("ALTER TABLE attachments RENAME TO attachments_unavailable;"))
        #expect(!db.hardDeleteEntry(id: entry.id))
        #expect(db.fetchEntry(id: entry.id) != nil)
        #expect(db.exec("ALTER TABLE attachments_unavailable RENAME TO attachments;"))
    }

    @Test("bulk archive rolls back if one entry fails")
    func bulkArchiveRollsBack() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let a = vm.createEntry(title: "a", body: "a")
        let b = vm.createEntry(title: "b", body: "b")
        vm.bulkSelection = [a.id, b.id]
        #expect(db.exec("CREATE TRIGGER reject_archive BEFORE UPDATE ON entries WHEN NEW.id = '\(b.id)' BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        vm.bulkArchive()
        #expect(db.fetchEntry(id: a.id)?.isArchived == false)
        #expect(db.fetchEntry(id: b.id)?.isArchived == false)
        #expect(vm.toast?.isError == true)
    }

    @Test("undo archive rolls back if a row fails")
    func undoArchiveRollsBack() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let a = vm.createEntry(title: "a", body: "a")
        let b = vm.createEntry(title: "b", body: "b")
        #expect(db.setArchived(id: a.id, archived: true))
        #expect(db.setArchived(id: b.id, archived: true))
        #expect(db.exec("CREATE TRIGGER reject_undo BEFORE UPDATE ON entries WHEN NEW.id = '\(b.id)' BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        vm.undoSetArchived(ids: [a.id, b.id], archived: false)
        #expect(db.fetchEntry(id: a.id)?.isArchived == true)
        #expect(db.fetchEntry(id: b.id)?.isArchived == true)
        #expect(vm.toast?.isError == true)
    }

    @Test("failed untouched draft deletion leaves the draft visible")
    func failedDraftDiscard() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        // Database errors reach the user through the window registry.
        let windows = W2ShellWindowRegistry(observeKeyWindows: false)
        windows.register(vm)
        let draft = vm.createEntry()
        #expect(db.exec("CREATE TRIGGER reject_draft_delete BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        #expect(!vm.discardUntouchedDraft())
        #expect(vm.entry(id: draft.id) != nil)
        #expect(db.fetchEntry(id: draft.id) != nil)
        #expect(vm.toast?.isError == true)
    }

    @Test("failed creation keeps its content for retry")
    func failedCreationIsRetryable() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        #expect(db.exec("CREATE TRIGGER reject_create BEFORE INSERT ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        let entry = vm.createEntry(title: "not lost", body: "draft text")
        #expect(db.fetchEntry(id: entry.id) == nil)
        #expect(vm.hasUnsavedChanges(entryId: entry.id))
        #expect(vm.entry(id: entry.id)?.body == "draft text")
        #expect(vm.toast?.isError == true)
        #expect(db.exec("DROP TRIGGER reject_create;"))
        #expect(vm.retryFailedSaves())
        #expect(db.fetchEntry(id: entry.id)?.body == "draft text")
    }

    @Test("failed shortcut-created mood check-in keeps its intent for retry")
    func failedShortcutMoodCreation() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        #expect(db.exec("CREATE TRIGGER reject_create BEFORE INSERT ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        var selection: SidebarItem? = .all
        AppCommandHandling.logMood(.good, vm: vm, selection: &selection)
        let entry = try #require(vm.entries.first)
        #expect(entry.mood == .good)
        #expect(vm.hasUnsavedChanges(entryId: entry.id))
        #expect(vm.toast?.isError == true)
        #expect(db.exec("DROP TRIGGER reject_create;"))
        #expect(vm.retryFailedSaves())
        #expect(db.fetchEntry(id: entry.id)?.mood == .good)
    }

    @Test("failed shortcut mood update reports failure")
    func failedShortcutMood() {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        // Database errors reach the user through the window registry.
        let windows = W2ShellWindowRegistry(observeKeyWindows: false)
        windows.register(vm)
        let entry = vm.createEntry(title: "Synthetic", body: "body")
        vm.stopEditing()
        #expect(db.exec("CREATE TRIGGER reject_mood BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        var selection: SidebarItem? = .all
        AppCommandHandling.logMood(.good, vm: vm, selection: &selection)
        #expect(db.fetchEntry(id: entry.id)?.mood == entry.mood)
        #expect(vm.toast?.isError == true)
    }

    @Test("failed shortcut append does not show success or change the entry")
    func failedShortcutAppend() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let entry = vm.createEntry(title: "Synthetic", body: "original")
        vm.stopEditing()
        #expect(db.exec("CREATE TRIGGER reject_entry_update BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;"))
        var selection: SidebarItem? = .all
        AppCommandHandling.appendToToday("addition", vm: vm, selection: &selection)
        #expect(db.fetchEntry(id: entry.id)?.body == "original")
        #expect(vm.entry(id: entry.id)?.body == "original\n\naddition")
        #expect(vm.hasUnsavedChanges(entryId: entry.id))
        #expect(vm.toast?.isError == true)
    }

    @Test("reader body edits keep newly saved title and tags")
    func readerBodyKeepsPendingMetadata() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let old = vm.createEntry(title: "old title", body: "old body")
        var draft = old
        draft.title = "new title"
        draft.tags = ["new-tag"]
        vm.autoSave(draft)
        vm.updateBody("reader body", for: old)
        let saved = try #require(db.fetchEntry(id: old.id))
        #expect(saved.title == "new title")
        #expect(saved.tags == ["new-tag"])
        #expect(saved.body == "reader body")
    }

    @Test("immediate actions preserve the pending body and tags", arguments: ["pin", "favorite", "mood"])
    func pendingChangesSurviveImmediateAction(_ action: String) throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let original = vm.createEntry(title: "Synthetic", body: "old")
        var edited = original
        edited.body = "new draft"
        edited.tags = ["new-tag"]
        vm.autoSave(edited)
        switch action {
        case "pin": vm.togglePin(original)
        case "favorite": vm.toggleFavorite(original)
        default: vm.setMood(.good, for: original)
        }
        let saved = try #require(db.fetchEntry(id: original.id))
        #expect(saved.body == "new draft")
        #expect(saved.tags == ["new-tag"])
        if action == "pin" { #expect(saved.isPinned) }
        if action == "favorite" { #expect(saved.isFavorite) }
        if action == "mood" { #expect(saved.mood == .good) }
    }
}
