import AppKit
import Foundation
import Observation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// W2 editor track: keystroke / save-pause cost, blank-draft rule, library undo.
@Suite("W2 editor: keystrokes, save landing, drafts, undo", .serialized, .lockState)
@MainActor
struct W2EditEditorTests {
    static func makeVM() throws -> (JournalViewModel, URL) {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oj-w2edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("att", isDirectory: true).path)
        return (JournalViewModel(database: db), root)
    }

    static func tearDown(_ vm: JournalViewModel, _ root: URL) {
        vm.saveDebounce?.cancel()
        vm.searchText = ""
        try? FileManager.default.removeItem(at: root)
    }

    nonisolated final class Flag: @unchecked Sendable { var fired = 0 }

    /// Fires `flag` once if anything `read` touches changes.
    static func track(_ flag: Flag, _ read: () -> Void) {
        withObservationTracking(read) { flag.fired += 1 }
    }

    // MARK: 1. Keystroke cost

    @Test("50 keystrokes notify the lists and notebook counts at most once, when the save lands")
    func keystrokesDoNotWakeTheLists() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        _ = vm.createEntry(title: "Typing", body: "Start", tags: ["walk"])
        var draft = try #require(vm.editingEntry)
        let lists = Flag(), counts = Flag(), tags = Flag()
        for i in 0..<50 {
            Self.track(lists) { _ = vm.entries; _ = vm.archivedEntries; _ = vm.hiddenEntries }
            Self.track(counts) { _ = vm.journalCounts }
            Self.track(tags) { _ = vm.allTags }
            draft.body += i.isMultiple(of: 7) ? " " : "a"
            vm.autoSave(draft)
        }
        #expect(lists.fired == 0, "typing re-rendered the list \(lists.fired) times")
        #expect(counts.fired == 0)
        // Readers by id already see the queued draft.
        #expect(vm.editingEntry?.body == draft.body)
        #expect(vm.entry(id: draft.id)?.body == draft.body)

        let landing = Flag(), landingCounts = Flag(), landingTags = Flag()
        Self.track(landing) { _ = vm.entries }
        Self.track(landingCounts) { _ = vm.journalCounts }
        Self.track(landingTags) { _ = vm.allTags; _ = vm.tagTree }
        vm.landDebouncedSave()
        #expect(landing.fired <= 1)
        #expect(landingCounts.fired == 0, "a prose-only save re-published notebook counts")
        #expect(landingTags.fired == 0, "a prose-only save re-published tags")
        #expect(tags.fired == 0)
        #expect(vm.entries.first { $0.id == draft.id }?.body == draft.body)
        #expect(vm.db.fetchEntry(id: draft.id)?.body == draft.body)
    }

    @Test("a tag change still refreshes tag counts when the save lands")
    func tagEditRefreshesOrganization() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        _ = vm.createEntry(title: "Tags", body: "Body")
        var draft = try #require(vm.editingEntry)
        draft.tags = ["harbor"]
        vm.autoSave(draft)
        vm.landDebouncedSave()
        #expect(vm.allTags.contains { $0.tag == "harbor" && $0.count == 1 })
    }

    @Test("save impact: unchanged → none, text/title/mood → smart folders only, tags/scope/new → organization")
    func saveImpactClassifier() throws {
        var a = JournalEntry.new(); a.title = "T"; a.body = "one"
        var b = a; b.updatedAt = Date().addingTimeInterval(5)
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .none)
        // Smart-folder rules can match body text, so prose re-matches them
        // (published only on change) but never touches tags or notebooks.
        b = a; b.body = "two"
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .smartFolders)
        b = a; b.title = "New"
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .smartFolders)
        b = a; b.mood = .great
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .smartFolders)
        b = a; b.tags = ["x"]
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .organization)
        b = a; b.isHidden = true
        #expect(JournalViewModel.saveImpact(before: a, after: b) == .organization)
        #expect(JournalViewModel.saveImpact(before: nil, after: a) == .organization)
    }

    @Test("the widget fingerprint's storage stamp is computed once per write generation")
    func storageStampMemo() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        _ = vm.createEntry(title: "Stamp", body: "x")
        vm.flushPendingSave()
        let first = W2EditStorageStampMemo.stamp(for: vm.db)
        let computed = W2EditStorageStampMemo.computeCount
        for _ in 0..<20 { #expect(W2EditStorageStampMemo.stamp(for: vm.db) == first) }
        #expect(W2EditStorageStampMemo.computeCount == computed, "the full-table aggregate re-ran without a write")
        #expect(first == vm.db.widgetStorageStamp())

        var e = try #require(vm.entry(id: vm.editingEntryId))
        e.title = "Stamp 2"
        vm.db.saveEntry(e)
        let second = W2EditStorageStampMemo.stamp(for: vm.db)
        #expect(W2EditStorageStampMemo.computeCount == computed + 1)
        #expect(second == vm.db.widgetStorageStamp())
    }

    @Test("Spotlight sends only what changed after the first full rebuild")
    func spotlightIsIncremental() async throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let a = vm.createEntry(title: "Alpha", body: "a")
        let b = vm.createEntry(title: "Beta", body: "b")
        vm.stopEditing()
        let indexer = SpotlightIndexer()
        var diffs: [W2EditSpotlightDiff] = []
        indexer.applyOverride = { diffs.append($0) }
        indexer.enabledOverride = true

        await indexer.reindexNow(db: vm.db)
        #expect(diffs.count == 1 && diffs[0].fullRebuild)
        #expect(diffs[0].upserts == [a.id: "Alpha", b.id: "Beta"])

        await indexer.reindexNow(db: vm.db)
        #expect(diffs.count == 1, "an unchanged journal re-sent titles")

        var renamed = try #require(vm.db.fetchEntry(id: a.id)); renamed.title = "Alpha 2"
        vm.db.saveEntry(renamed)
        vm.deleteEntry(try #require(vm.entry(id: b.id)))
        await indexer.reindexNow(db: vm.db)
        #expect(diffs.count == 2)
        #expect(diffs[1] == W2EditSpotlightDiff(fullRebuild: false, upserts: [a.id: "Alpha 2"], deletions: [b.id]))
    }

    // MARK: 10. Blank draft with automatic context

    @Test("Done discards a new draft that holds only the automatic context")
    func autoContextOnlyDraftIsDiscarded() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let draft = vm.createEntry()
        let body = EntryStampCodec.join(stamp: EntryStamp(location: "Harbor Street"), rest: "")
        vm.noteAutomaticContext(onDraft: draft.id, body: body)
        var withContext = try #require(vm.editingEntry)
        withContext.body = body
        vm.autoSave(withContext)
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: draft.id) == nil)
        #expect(vm.entry(id: draft.id) == nil)
    }

    @Test("a draft with automatic context and any user text is kept")
    func autoContextPlusTextIsKept() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let draft = vm.createEntry()
        let body = EntryStampCodec.join(stamp: EntryStamp(location: "Harbor Street"), rest: "")
        vm.noteAutomaticContext(onDraft: draft.id, body: body)
        var e = try #require(vm.editingEntry)
        e.body = body
        vm.autoSave(e)
        e.body = EntryStampCodec.join(stamp: EntryStamp(location: "Harbor Street"), rest: "A walk.")
        vm.autoSave(e)
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: draft.id)?.isTrashed == false)

        // A title alone also counts as content.
        let titled = vm.createEntry()
        vm.noteAutomaticContext(onDraft: titled.id, body: body)
        var t = try #require(vm.editingEntry)
        t.body = body; t.title = "Morning"
        vm.autoSave(t)
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: titled.id) != nil)
    }

    @Test("auto-context rule (Core)")
    func autoContextRule() {
        let auto = "<!-- omega-stamp place=x -->"
        #expect(W2EditDraftRules.isAutoContextOnly(title: "", body: auto + "\n", tags: [], moodIsDefault: true,
                                                   hasAttachments: false, autoContextBody: auto))
        #expect(W2EditDraftRules.isAutoContextOnly(title: "", body: "  ", tags: [], moodIsDefault: true,
                                                   hasAttachments: false, autoContextBody: auto))
        #expect(!W2EditDraftRules.isAutoContextOnly(title: "", body: "hi\n" + auto, tags: [], moodIsDefault: true,
                                                    hasAttachments: false, autoContextBody: auto))
        #expect(!W2EditDraftRules.isAutoContextOnly(title: "", body: auto, tags: ["t"], moodIsDefault: true,
                                                    hasAttachments: false, autoContextBody: auto))
        #expect(!W2EditDraftRules.isAutoContextOnly(title: "", body: auto, tags: [], moodIsDefault: false,
                                                    hasAttachments: false, autoContextBody: auto))
        #expect(!W2EditDraftRules.isAutoContextOnly(title: "", body: auto, tags: [], moodIsDefault: true,
                                                    hasAttachments: true, autoContextBody: auto))
    }

    // MARK: 7. Undo

    @Test("⌘Z undoes Move to Trash and ⇧⌘Z redoes it")
    func undoTrash() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let e = vm.createEntry(title: "Undo me", body: "x")
        vm.stopEditing()
        let undo = vm.libraryUndoManager
        vm.deleteEntry(try #require(vm.entry(id: e.id)))
        #expect(vm.db.fetchEntry(id: e.id)?.isTrashed == true)
        #expect(undo.canUndo && undo.undoActionName == "Move to Trash")
        undo.undo()
        #expect(vm.db.fetchEntry(id: e.id)?.isTrashed == false)
        #expect(vm.entries.contains { $0.id == e.id })
        #expect(undo.canRedo)
        undo.redo()
        #expect(vm.db.fetchEntry(id: e.id)?.isTrashed == true)
        #expect(!vm.entries.contains { $0.id == e.id })
    }

    @Test("undo for archive, pin, favorite and mood")
    func undoFlags() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let e = vm.createEntry(title: "Flags", body: "x")
        vm.stopEditing()
        let undo = vm.libraryUndoManager

        vm.toggleArchive(try #require(vm.entry(id: e.id)))
        #expect(vm.db.fetchEntry(id: e.id)?.isArchived == true)
        undo.undo()
        #expect(vm.db.fetchEntry(id: e.id)?.isArchived == false)
        undo.redo()
        #expect(vm.db.fetchEntry(id: e.id)?.isArchived == true)
        undo.undo()

        vm.togglePin(try #require(vm.entry(id: e.id)))
        #expect(vm.entry(id: e.id)?.isPinned == true)
        undo.undo()
        #expect(vm.entry(id: e.id)?.isPinned == false)

        vm.toggleFavorite(try #require(vm.entry(id: e.id)))
        undo.undo()
        #expect(vm.entry(id: e.id)?.isFavorite == false)

        vm.setMood(.great, for: try #require(vm.entry(id: e.id)))
        undo.undo()
        #expect(vm.entry(id: e.id)?.mood == .neutral)
        #expect(vm.db.fetchEntry(id: e.id)?.mood == .neutral)
    }

    @Test("undo for bulk trash and bulk archive restores every selected entry")
    func undoBulk() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let a = vm.createEntry(title: "A", body: "a")
        let b = vm.createEntry(title: "B", body: "b")
        vm.stopEditing()
        let undo = vm.libraryUndoManager
        vm.bulkSelection = [a.id, b.id]
        vm.bulkMoveToTrash()
        #expect(vm.db.fetchEntry(id: a.id)?.isTrashed == true && vm.db.fetchEntry(id: b.id)?.isTrashed == true)
        undo.undo()
        #expect(vm.db.fetchEntry(id: a.id)?.isTrashed == false && vm.db.fetchEntry(id: b.id)?.isTrashed == false)

        vm.bulkSelection = [a.id, b.id]
        vm.bulkArchive()
        #expect(vm.db.fetchEntry(id: a.id)?.isArchived == true)
        undo.undo()
        #expect(vm.db.fetchEntry(id: a.id)?.isArchived == false && vm.db.fetchEntry(id: b.id)?.isArchived == false)
    }

    @Test("an undo after the toast already restored the entry does nothing surprising")
    func undoAfterToastUndo() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let e = vm.createEntry(title: "Twice", body: "x")
        vm.stopEditing()
        vm.deleteEntry(try #require(vm.entry(id: e.id)))
        vm.performUndo()   // the toast's Undo
        #expect(vm.db.fetchEntry(id: e.id)?.isTrashed == false)
        vm.libraryUndoManager.undo()   // ⌘Z: already restored → no-op
        #expect(vm.db.fetchEntry(id: e.id)?.isTrashed == false)
    }

    @Test("a window's undo manager replaces the view model's own")
    func attachWindowUndoManager() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let window = UndoManager()
        window.groupsByEvent = false
        vm.attachUndoManager(window)
        #expect(vm.libraryUndoManager === window)
        let e = vm.createEntry(title: "W", body: "x")
        vm.stopEditing()
        vm.togglePin(try #require(vm.entry(id: e.id)))
        #expect(window.canUndo)
        #expect(!vm.ownUndoManager.canUndo)
    }
}
