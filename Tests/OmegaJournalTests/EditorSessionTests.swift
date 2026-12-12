import AppKit
import Foundation
import Observation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// `EditorSession` (EditorSession steps 2–4): one explicit close path, the
/// blank-draft rules, and `createEntry(opensEditor:)`.
@Suite("Editor session", .serialized, .lockState)
@MainActor
struct EditorSessionTests {
    struct InjectedFailure: Error, LocalizedError {
        var errorDescription: String? { "disk I/O error" }
    }

    static func makeVM() throws -> (JournalViewModel, URL) { try EditorKeystrokeAndDraftTests.makeVM() }
    static func tearDown(_ vm: JournalViewModel, _ root: URL) { EditorKeystrokeAndDraftTests.tearDown(vm, root) }

    // MARK: Step 2 — one close path

    @Test("open marks the session's draft; opening another entry drops it but keeps Zen")
    func openAndSwitch() throws {
        let (db, root) = try SaveQueueTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = EditorSession(db: db, saveQueue: SaveQueue(db: db))
        session.open("a", asNewDraft: true)
        session.autoContextDraft = ("a", "stamp")
        session.isZenMode = true
        #expect(session.newDraftId == "a" && session.isOpen)
        session.open("b")
        #expect(session.editingEntryId == "b")
        #expect(session.newDraftId == nil && session.autoContextDraft == nil)
        #expect(session.isZenMode, "switching entries is not a close")
    }

    @Test("close leaves Zen, drops draft markers and settles the indicator (failed stays failed)")
    func closeSettles() throws {
        let (db, root) = try SaveQueueTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        let session = EditorSession(db: db, saveQueue: queue)
        session.open("a", asNewDraft: true)
        session.isZenMode = true
        session.saveState = .pending
        session.close(.libraryChange)
        #expect(!session.isOpen && !session.isZenMode)
        #expect(session.newDraftId == nil)
        #expect(session.saveState == .idle)

        queue.writerOverride = { _ in throw InjectedFailure() }
        queue.attempt(SaveQueueTests.entry("unsaved"))
        session.open("b")
        session.saveState = .pending
        session.close(.leftScope)
        #expect(session.saveState.isFailed, "a failed save stays visible after the editor closes")
    }

    @Test("closing a closed session touches Zen and the indicator only for Done")
    func closeWhenClosed() throws {
        let (db, root) = try SaveQueueTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = EditorSession(db: db, saveQueue: SaveQueue(db: db))
        session.isZenMode = true
        session.saveState = .saved
        session.close(.leftScope)
        #expect(session.isZenMode && session.saveState == .saved)
        session.close(.done)
        #expect(!session.isZenMode && session.saveState == .idle)
    }

    /// Every VM path that ends an edit session.
    enum ClosePath: String, CaseIterable, Sendable {
        case stopEditing, trash, hide, bulkTrash, deleteForever, leftScope, assignNil
    }

    @Test("every close path leaves Zen and settles the save indicator", arguments: ClosePath.allCases)
    func everyClosePath(_ path: ClosePath) throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let e = vm.createEntry(title: "Close \(path.rawValue)", body: "body text")
        vm.isZenMode = true
        var edited = try #require(vm.editingEntry)
        edited.body = "body text, edited"
        vm.autoSave(edited)
        #expect(vm.saveState == .pending)
        switch path {
        case .stopEditing: vm.stopEditing()
        case .trash: vm.deleteEntry(e)
        case .hide: vm.applyHidden(e, hidden: true)
        case .bulkTrash:
            vm.bulkSelection = [e.id]
            vm.bulkMoveToTrash()
        case .deleteForever:
            vm.flushPendingSave()
            vm.deleteForever(e)
        case .leftScope:
            // The entry moves to another notebook while that notebook is shown.
            vm.flushPendingSave()
            vm.activeJournalId = "some-other-notebook"
            vm.reload()
            vm.activeJournalId = nil
        case .assignNil: vm.editingEntryId = nil
        }
        #expect(vm.editingEntryId == nil)
        #expect(!vm.isZenMode)
        #expect(!vm.saveState.isPending)
        if path != .assignNil {
            // The edit was persisted before the editor closed.
            #expect(vm.db.fetchEntry(id: e.id).map { $0.body == "body text, edited" } ?? (path == .deleteForever))
        }
        vm.flushPendingSave()
    }

    @Test("stopEditing still persists the pending autosave before closing")
    func stopEditingOwnsPendingSave() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        vm.autosaveDelay = .seconds(60)
        let e = vm.createEntry(title: "Pending", body: "one")
        var edited = try #require(vm.editingEntry)
        edited.body = "one two"
        vm.autoSave(edited)
        #expect(vm.pendingSave != nil)
        vm.stopEditing()
        #expect(vm.pendingSave == nil)
        #expect(vm.db.fetchEntry(id: e.id)?.body == "one two")
        #expect(vm.saveState == .idle)
    }

    // MARK: Step 3 — draft rules

    @Test("draft rules: blank or auto-context-only drafts are discardable; content, unsaved text or a failed delete keep them")
    func draftRules() throws {
        let (db, root) = try SaveQueueTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        let session = EditorSession(db: db, saveQueue: queue)
        var draft = JournalEntry.new()
        #expect(db.saveEntry(draft))
        session.open(draft.id, asNewDraft: EditorSession.isBlank(draft))
        #expect(session.isUntouchedNewDraft(draft))

        // Automatic context only: still untouched.
        draft.body = "<!-- omega: place=Home -->"
        session.noteAutomaticContext(onDraft: draft.id, body: draft.body)
        session.noteContent(of: draft)
        #expect(session.newDraftId == draft.id && session.isUntouchedNewDraft(draft))
        session.noteAutomaticContext(onDraft: "other", body: "x")
        #expect(session.autoContextDraft?.id == draft.id, "context on another entry is ignored")

        // A failed delete discards nothing and keeps the marker.
        #expect(!session.discardUntouchedDraft(draft) { _ in false })
        #expect(session.newDraftId == draft.id)

        // An unsaved snapshot blocks the discard.
        queue.writerOverride = { _ in throw InjectedFailure() }
        queue.attempt(draft)
        #expect(!session.isUntouchedNewDraft(draft))
        queue.writerOverride = nil
        queue.attempt(draft)
        #expect(session.isUntouchedNewDraft(draft))

        // The hard delete runs through the closure, then the marker goes.
        var deleted: [String] = []
        #expect(session.discardUntouchedDraft(draft) { deleted.append($0.id); return true })
        #expect(deleted == [draft.id] && session.newDraftId == nil && session.autoContextDraft == nil)

        // Typed content makes a draft permanent for the rest of the session.
        var typed = JournalEntry.new()
        session.open(typed.id, asNewDraft: true)
        typed.body = "real words"
        session.noteContent(of: typed)
        typed.body = ""
        #expect(session.newDraftId == nil && !session.isUntouchedNewDraft(typed))
    }

    @Test("Done on an untouched draft deletes it for good; an emptied existing entry goes to Trash")
    func doneDiscardsOnlyTheDraft() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let draft = vm.createEntry()
        #expect(vm.newDraftId == draft.id)
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: draft.id) == nil && vm.entry(id: draft.id) == nil)

        let kept = vm.createEntry(title: "Kept", body: "x")
        #expect(vm.newDraftId == nil)
        var emptied = try #require(vm.editingEntry)
        emptied.title = ""
        emptied.body = ""
        vm.autoSave(emptied)
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: kept.id)?.isTrashed == true)
    }

    // MARK: Step 4 — createEntry(opensEditor:)

    @Test("createEntry(opensEditor: false) stores the entry and leaves the editor, its draft and the selection alone")
    func createWithoutEditor() throws {
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let draft = vm.createEntry()
        vm.isZenMode = true
        let quiet = vm.createEntry(body: "background", opensEditor: false)
        #expect(vm.db.fetchEntry(id: quiet.id)?.body == "background")
        #expect(vm.entry(id: quiet.id) != nil)
        #expect(vm.editingEntryId == draft.id && vm.newDraftId == draft.id)
        #expect(vm.selectedEntryId == draft.id && vm.isZenMode)
        #expect(vm.db.fetchEntry(id: draft.id) != nil, "the untouched draft was not discarded")
    }

    @Test("draining quick captures keeps the open editor, its blank draft, its auto context and Zen")
    func quickCaptureDrainKeepsEditor() throws {
        QuickCaptureInbox.removeAll()
        defer { QuickCaptureInbox.removeAll() }
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        let draft = vm.createEntry()
        vm.noteAutomaticContext(onDraft: draft.id, body: "<!-- omega: place=Home -->")
        vm.isZenMode = true
        QuickCaptureInbox.submit(QuickCaptureItem(body: "captured from the menu bar", mood: .good, tags: []))
        let created = vm.drainQuickCaptureInbox()
        #expect(created.count == 1)
        #expect(vm.editingEntryId == draft.id && vm.newDraftId == draft.id && vm.isZenMode)
        #expect(vm.autoContextDraft?.id == draft.id)
        #expect(vm.selectedEntryId == draft.id)
        // Done still discards the untouched draft afterwards.
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: draft.id) == nil)
        #expect(vm.db.fetchEntry(id: created[0].id)?.mood == .good)
    }

    @Test("draining with no editor open selects the last capture and opens nothing")
    func quickCaptureDrainWithoutEditor() throws {
        QuickCaptureInbox.removeAll()
        defer { QuickCaptureInbox.removeAll() }
        let (vm, root) = try Self.makeVM()
        defer { Self.tearDown(vm, root) }
        QuickCaptureInbox.submit(QuickCaptureItem(body: "one", mood: .neutral, tags: []))
        QuickCaptureInbox.submit(QuickCaptureItem(body: "two", mood: .neutral, tags: []))
        let created = vm.drainQuickCaptureInbox()
        #expect(created.count == 2)
        #expect(vm.editingEntryId == nil && vm.selectedEntryId == created.last?.id)
    }
}

extension SaveStatus {
    var isPending: Bool { self == .pending }
}
