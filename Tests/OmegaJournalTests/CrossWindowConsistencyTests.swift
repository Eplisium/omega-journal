import AppKit
import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// Several windows on one journal each hold their own view model. A write in
// one window must never be undone by another window's stale copy, and the
// other windows must show the write without a relaunch.

@Suite("Cross-window consistency", .serialized)
@MainActor
struct CrossWindowConsistencyTests {
    init() {
        TestSharedEnvironment.pin()
        _ = NSApplication.shared
    }

    struct Fixture {
        let root: URL
        let db: DatabaseManager
        let a: JournalViewModel
        let b: JournalViewModel
        let registry: W2ShellWindowRegistry
        let entryId: String

        func tearDown() {
            registry.unregister(a)
            registry.unregister(b)
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Two windows (A and B) on one private journal holding one entry.
    /// With `registered`, both are live windows of one registry (peers).
    static func makeFixture(registered: Bool) -> Fixture {
        let (root, db) = DataSafetyTests.makeDB()
        let a = JournalViewModel(database: db)
        a.autosaveDelay = .milliseconds(10)
        let entry = a.createEntry(title: "XW entry", body: "original text", tags: ["xw"])
        a.stopEditing()
        let b = JournalViewModel(database: db)
        b.autosaveDelay = .milliseconds(10)
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        registry.keyWindow = { nil }
        registry.mainWindow = { nil }
        if registered {
            registry.register(a)
            registry.register(b)
        }
        return Fixture(root: root, db: db, a: a, b: b, registry: registry, entryId: entry.id)
    }

    /// Window A edits the body and lets the debounced autosave land.
    static func editAndAutosave(_ vm: JournalViewModel, id: String, body: String) async throws {
        let entry = try #require(vm.entry(id: id))
        vm.startEditing(entry)
        var edited = entry
        edited.body = body
        vm.autoSave(edited)
        let pending = TestWait.pendingAutosave(vm)
        #expect(await TestWait.settled(pending))
        #expect(vm.pendingSave == nil)
    }

    @Test("pin, favorite and mood from a stale window never overwrite text another window saved")
    func metadataWritesKeepNewerText() async throws {
        let f = Self.makeFixture(registered: false)
        defer { f.tearDown() }
        // B loaded the entry before A's edit and is not told about it.
        #expect(f.b.entry(id: f.entryId)?.body == "original text")
        try await Self.editAndAutosave(f.a, id: f.entryId, body: "newer text from window A")
        #expect(f.db.fetchEntry(id: f.entryId)?.body == "newer text from window A")
        #expect(f.b.entry(id: f.entryId)?.body == "original text")   // still stale

        let stale = try #require(f.b.entry(id: f.entryId))
        f.b.togglePin(stale)
        var stored = try #require(f.db.fetchEntry(id: f.entryId))
        #expect(stored.isPinned)
        #expect(stored.body == "newer text from window A")

        f.b.toggleFavorite(stale)
        stored = try #require(f.db.fetchEntry(id: f.entryId))
        #expect(stored.isFavorite)
        #expect(stored.body == "newer text from window A")

        #expect(f.b.setMood(.great, for: stale))
        stored = try #require(f.db.fetchEntry(id: f.entryId))
        #expect(stored.mood == .great)
        #expect(stored.body == "newer text from window A")
        #expect(stored.title == "XW entry")
        // B's own list now shows what storage holds (re-read, not its stale copy).
        #expect(f.b.entry(id: f.entryId)?.body == "newer text from window A")
    }

    @Test("metadata setters change one column and bump updated_at")
    func entryFlagSetters() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.title = "XW flags"
        e.body = "body stays"
        e.updatedAt = Date(timeIntervalSince1970: 1_000)
        #expect(db.saveEntry(e))
        let later = Date(timeIntervalSince1970: 2_000)
        #expect(db.setPinned(id: e.id, pinned: true, updatedAt: later))
        #expect(db.setFavorite(id: e.id, favorite: true, updatedAt: later))
        #expect(db.setMood(id: e.id, mood: .bad, updatedAt: later))
        let stored = try #require(db.fetchEntry(id: e.id))
        #expect(stored.isPinned && stored.isFavorite && stored.mood == .bad)
        #expect(stored.body == "body stays" && stored.title == "XW flags")
        #expect(stored.updatedAt.timeIntervalSince1970 == 2_000)
    }

    @Test("a peer window shows another window's autosave, pin and new entry")
    func peersShowWrites() async throws {
        let f = Self.makeFixture(registered: true)
        defer { f.tearDown() }
        #expect(f.registry.peers(of: f.a).map { ObjectIdentifier($0) } == [ObjectIdentifier(f.b)])

        try await Self.editAndAutosave(f.a, id: f.entryId, body: "typed in window A")
        #expect(f.b.entry(id: f.entryId)?.body == "typed in window A")

        let fromB = try #require(f.b.entry(id: f.entryId))
        f.b.togglePin(fromB)
        #expect(f.db.fetchEntry(id: f.entryId)?.body == "typed in window A")
        #expect(f.a.entry(id: f.entryId)?.isPinned == true)

        let created = f.a.createEntry(title: "XW created in A", body: "fresh")
        #expect(f.b.entries.contains { $0.id == created.id })
        // An untouched draft discarded in A disappears from B too.
        let draft = f.a.createEntry()
        #expect(f.b.entries.contains { $0.id == draft.id })
        f.a.stopEditing()
        #expect(f.db.fetchEntry(id: draft.id) == nil)
        #expect(!f.b.entries.contains { $0.id == draft.id })
    }

    @Test("trash, archive and their Undo in one window show up in the other")
    func libraryChangesReachPeers() throws {
        let f = Self.makeFixture(registered: true)
        defer { f.tearDown() }
        let entry = try #require(f.a.entry(id: f.entryId))
        f.a.deleteEntry(entry)
        #expect(!f.b.entries.contains { $0.id == f.entryId })
        #expect(f.b.trashedEntries.contains { $0.id == f.entryId })
        f.a.performUndo()   // the toast's Undo: A's own undo history
        #expect(f.b.entries.contains { $0.id == f.entryId })
        #expect(!f.b.trashedEntries.contains { $0.id == f.entryId })
        f.a.toggleArchive(try #require(f.a.entry(id: f.entryId)))
        #expect(f.b.archivedEntries.contains { $0.id == f.entryId })
        f.a.performUndo()
        #expect(f.b.entries.contains { $0.id == f.entryId })
        #expect(!f.a.libraryUndoManager.canUndo)
    }

    @Test("a tag rename reaches the other window's unsaved snapshot and lists")
    func tagRenameReachesPeers() async throws {
        let f = Self.makeFixture(registered: true)
        defer { f.tearDown() }
        // B holds a failed (unsaved) snapshot that still carries the old tag.
        let entry = try #require(f.b.entry(id: f.entryId))
        f.b.saveWriterOverride = { _ in throw SQLiteError.message("disk I/O error") }
        f.b.startEditing(entry)
        var edited = entry
        edited.body = "unsaved in B"
        f.b.autoSave(edited)
        f.b.flushPendingSave()
        #expect(f.b.unsavedSnapshots[f.entryId]?.tags == ["xw"])

        f.a.renameTagTree("xw", to: "crosswin")
        #expect(f.b.unsavedSnapshots[f.entryId]?.tags == ["crosswin"])
        #expect(await TestWait.until { f.b.allTags.contains { $0.tag == "crosswin" } })
        #expect(!f.b.allTags.contains { $0.tag == "xw" })
        // B's retry must not bring the old tag back.
        f.b.saveWriterOverride = nil
        #expect(f.b.retryFailedSaves())
        #expect(f.db.fetchEntry(id: f.entryId)?.tags == ["crosswin"])
        #expect(f.db.fetchEntry(id: f.entryId)?.body == "unsaved in B")
    }

    @Test("the editor font size is observed, stored under the same key and shared with other windows")
    func editorFontSizePreference() throws {
        let f = Self.makeFixture(registered: true)
        defer { f.tearDown() }
        #expect(f.a.editorFontSize == 15)
        let flag = FontChangeFlag()
        withObservationTracking { _ = f.b.editorFontSize } onChange: { flag.set() }
        f.a.editorFontSize = 18
        #expect(f.db.getSetting(SettingKey.editorFontSize) == "18")
        #expect(SettingKey.editorFontSize == "editorFontSize")
        #expect(f.b.editorFontSize == 18)
        #expect(flag.fired)
        #expect(JournalViewModel(database: f.db).editorFontSize == 18)
    }

    @Test("editing an entry another window is editing brings that window forward")
    func secondEditorBringsFirstForward() throws {
        let f = Self.makeFixture(registered: true)
        defer { f.tearDown() }
        let windowA = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled,
                               backing: .buffered, defer: true)
        f.registry.attach(window: windowA, to: f.a)
        var broughtForward: [NSWindow] = []
        f.registry.orderFront = { broughtForward.append($0) }

        let entry = try #require(f.a.entry(id: f.entryId))
        f.a.startEditing(entry)
        #expect(f.a.editingEntryId == f.entryId)
        let inB = try #require(f.b.entry(id: f.entryId))
        f.b.startEditing(inB)
        #expect(f.b.editingEntryId == nil)
        #expect(broughtForward.count == 1 && broughtForward.first === windowA)

        // A peer without a window (still appearing) can't be brought forward:
        // the editor opens here as before.
        f.registry.attach(window: nil, to: f.a)
        f.b.startEditing(inB)
        #expect(f.b.editingEntryId == f.entryId)
        #expect(broughtForward.count == 1)
        f.b.stopEditing()
        f.a.stopEditing()
    }
}

nonisolated private final class FontChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var fired: Bool { lock.withLock { value } }
}
