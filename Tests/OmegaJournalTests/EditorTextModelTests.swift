import AppKit
import SwiftUI
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// `EditorTextModel` (editor #3): the body text lives in a view-owned model
/// the text view writes into, so typing no longer re-renders `EditorView`.
@MainActor
@Suite("Editor text model", .serialized, .lockState)
struct EditorTextModelTests {
    // MARK: Hosting helpers

    static func makeVM() -> (JournalViewModel, URL) {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oj-textmodel-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: dir.appendingPathComponent("db.sqlite3").path,
                                 attachmentsPath: dir.appendingPathComponent("att").path)
        return (JournalViewModel(database: db), dir)
    }

    static func cleanUp(_ vm: JournalViewModel, _ dir: URL) {
        vm.stopEditing()
        vm.flushPendingSave()
        vm.editorMode = .write
        try? FileManager.default.removeItem(at: dir)
    }

    static func settle(_ window: NSWindow, _ hosting: NSView, rounds: Int = 3) {
        for _ in 0..<rounds {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    static func host<V: View>(_ root: V, width: CGFloat = 1000) -> (NSWindow, NSView) {
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        settle(window, hosting)
        return (window, hosting)
    }

    static func bodyTextView(in view: NSView) -> NSTextView? {
        if let s = view as? NSScrollView, let t = s.documentView as? NSTextView,
           t.accessibilityLabel() == MarkdownTextEditor.bodyAccessibilityLabel { return t }
        for sub in view.subviews { if let t = bodyTextView(in: sub) { return t } }
        return nil
    }

    static func type(_ text: String, into tv: NSTextView, _ window: NSWindow, _ hosting: NSView) {
        for ch in text {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
            settle(window, hosting, rounds: 1)
        }
    }

    // MARK: Model

    @Test("typing bumps revision only; replace also bumps externalRevision; equal text is a no-op")
    func revisions() {
        let model = EditorTextModel(text: "one", stamp: EntryStamp(), words: 1, characters: 3, previewDelay: .seconds(60))
        model.userEdited("one two")
        #expect(model.revision == 1 && model.externalRevision == 0)
        #expect(model.wordCount == 2 && model.charCount == 7)
        model.userEdited("one two")
        #expect(model.revision == 1, "same text: nothing changed")
        model.replace("restored")
        #expect(model.revision == 2 && model.externalRevision == 1)
        #expect(model.text == "restored" && model.wordCount == 1)
        model.replace("restored")
        #expect(model.externalRevision == 1)
        model.cancelPendingWork()
    }

    @Test("isEmpty / hasText publish only on the empty edge")
    func emptyEdges() {
        let model = EditorTextModel(text: "", stamp: EntryStamp(), words: 0, characters: 0, previewDelay: .seconds(60))
        #expect(model.isEmpty && !model.hasText)
        model.userEdited("  ")
        #expect(!model.isEmpty && !model.hasText)
        let flag = SessionR1PatchTests.Flag()
        withObservationTracking { _ = model.isEmpty; _ = model.hasText } onChange: { flag.set() }
        model.userEdited("  a")
        #expect(model.hasText && flag.isSet)
        let quiet = SessionR1PatchTests.Flag()
        withObservationTracking { _ = model.isEmpty; _ = model.hasText } onChange: { quiet.set() }
        model.userEdited("  ab")
        #expect(!quiet.isSet, "a keystroke inside non-empty text changes neither flag")
        model.cancelPendingWork()
    }

    @Test("the text itself is not observed; the preview copy and long-entry counts follow on the debounce")
    func debounce() async {
        let model = EditorTextModel(text: "a", stamp: EntryStamp(), words: 1, characters: 1, previewDelay: .milliseconds(20))
        let textRead = SessionR1PatchTests.Flag()
        withObservationTracking { _ = model.text } onChange: { textRead.set() }
        model.userEdited("a b")
        #expect(!textRead.isSet)
        #expect(model.previewText == "a", "the preview waits for the debounce")
        #expect(await TestWait.until(timeout: .seconds(5)) { model.previewText == "a b" })

        let long = String(repeating: "word ", count: W2EditEditorSeed.liveCountLimit / 5 + 10)
        model.replace(long)
        #expect(model.wordCount == 2, "a long entry is not counted per keystroke")
        model.catchUpNow()
        #expect(model.wordCount == MarkdownLogic.wordCount(long))
        #expect(model.previewText == long)
    }

    @Test("stored body = text + stamp, split back by replace(storedBody:)")
    func storedBody() {
        let stamp = EntryStamp(location: "Lisbon", weather: "Sunny")
        let model = EditorTextModel(text: "hello", stamp: stamp, words: 1, characters: 5, previewDelay: .seconds(60))
        #expect(model.storedBody == EntryStampCodec.join(stamp: stamp, rest: "hello"))
        let other = EntryStampCodec.join(stamp: EntryStamp(location: "Porto"), rest: "restored text")
        model.replace(storedBody: other)
        #expect(model.text == "restored text" && model.stamp.location == "Porto")
        #expect(model.storedBody == other)
        model.cancelPendingWork()
    }

    // MARK: Hosted editor

    @Test("keystrokes don't re-evaluate EditorView.body; the footer still counts and autosave gets the same entry")
    func typingSkipsEditorBody() throws {
        let (vm, dir) = Self.makeVM()
        defer { Self.cleanUp(vm, dir) }
        vm.autosaveDelay = .seconds(60)
        let stamp = EntryStamp(location: "Home")
        let entry = vm.createEntry(title: "Typing", body: EntryStampCodec.join(stamp: stamp, rest: "Some words."),
                                   tags: ["t"], mood: .good)
        let (window, hosting) = Self.host(EditorView(vm: vm, entry: entry))
        defer { window.contentView = nil; window.close() }
        let tv = try #require(Self.bodyTextView(in: hosting))
        #expect(tv.string == "Some words.", "the stamp line stays out of the text view")
        window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        Self.settle(window, hosting)

        let editorBefore = EditorView.bodyEvaluations
        let chromeBefore = EditorChrome.evaluations
        Self.type(" more text", into: tv, window, hosting)
        let editorRenders = EditorView.bodyEvaluations - editorBefore
        #expect(editorRenders == 0, "EditorView.body ran \(editorRenders)× for 10 keystrokes")
        #expect(EditorChrome.evaluations == chromeBefore)

        // Autosave got exactly what persist() always built.
        let pending = try #require(vm.pendingSave)
        #expect(pending.id == entry.id)
        #expect(pending.body == EntryStampCodec.join(stamp: stamp, rest: "Some words. more text"))
        #expect(pending.title == "Typing" && pending.mood == .good && pending.tags == ["t"])
        vm.flushPendingSave()
        #expect(vm.db.fetchEntry(id: entry.id)?.body == pending.body)
        #expect(vm.saveState == .saved)
    }

    private struct ModelHost: View {
        let model: EditorTextModel
        let controller: MarkdownEditorController
        var body: some View {
            MarkdownTextEditor(text: .constant(""), font: .systemFont(ofSize: 14), controller: controller,
                               textModel: model, textModelRevision: model.externalRevision)
        }
    }

    @Test("an external replace lands in the text view through the undo-aware path; typing and undo write back")
    func replaceIsUndoable() throws {
        _ = NSApplication.shared
        let original = "![](omega-attachment://a.png)\nafter"
        let model = EditorTextModel(text: original, stamp: EntryStamp(), words: 2, characters: 33,
                                    previewDelay: .seconds(60))
        defer { model.cancelPendingWork() }
        let (window, hosting) = Self.host(ModelHost(model: model, controller: MarkdownEditorController()))
        defer { window.contentView = nil; window.close() }
        let tv = try #require(Self.bodyTextView(in: hosting))
        #expect(tv.string == original)
        window.makeFirstResponder(tv)
        let undo = try #require(tv.undoManager)
        undo.removeAllActions()

        // The image-resize path (preview pane) is a plain model.replace.
        let resized = try #require(ImageRefs.resizing(body: original, lineIndex: 0, width: 200))
        model.replace(resized)
        Self.settle(window, hosting)
        #expect(tv.string == resized)
        #expect(undo.canUndo, "an external write stays undoable")
        let revision = model.revision
        undo.undo()
        Self.settle(window, hosting)
        #expect(tv.string == original)
        // RED before the undo-notification sync: AppKit restores the storage
        // without textDidChange, so the model kept the resized text.
        #expect(model.text == original, "undo flows back into the model")
        #expect(model.revision == revision + 1)
        undo.redo()
        Self.settle(window, hosting)
        #expect(tv.string == resized && model.text == resized, "redo too")
        undo.undo()
        Self.settle(window, hosting)

        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText("!", replacementRange: tv.selectedRange())
        #expect(model.text == original + "!", "the coordinator writes typing straight into the model")
        #expect(model.externalRevision == 1, "typing is not an external write")
    }

    @Observable final class BindingBox { var text = "" }
    private struct BindingHost: View {
        @Bindable var box: BindingBox
        let controller: MarkdownEditorController
        var body: some View { MarkdownTextEditor(text: $box.text, font: .systemFont(ofSize: 14), controller: controller) }
    }

    @Test("undoing an external write reaches a Binding too")
    func bindingUndoWritesBack() throws {
        _ = NSApplication.shared
        let box = BindingBox()
        box.text = "original"
        let (window, hosting) = Self.host(BindingHost(box: box, controller: MarkdownEditorController()))
        defer { window.contentView = nil; window.close() }
        let tv = try #require(Self.bodyTextView(in: hosting))
        window.makeFirstResponder(tv)
        let undo = try #require(tv.undoManager)
        undo.removeAllActions()
        box.text = "replaced"
        Self.settle(window, hosting)
        #expect(tv.string == "replaced")
        undo.undo()
        Self.settle(window, hosting)
        #expect(tv.string == "original" && box.text == "original")
    }

    @Test("auto-context draft rule: the noted body is exactly what the editor autosaves, so Done still discards it")
    func autoContextDraftRule() throws {
        let (vm, dir) = Self.makeVM()
        defer { Self.cleanUp(vm, dir) }
        vm.autosaveDelay = .seconds(60)
        let draft = vm.createEntry()
        #expect(vm.newDraftId == draft.id)
        let seed = W2EditEditorSeed.seed(id: draft.id, body: draft.body)
        let model = EditorTextModel(seed: seed)
        defer { model.cancelPendingWork() }
        // What addAutomaticContextIfWanted does with a gathered snapshot.
        let withContext = EntryStampCodec.join(stamp: EntryStamp(location: "Home", weather: "Rain"), rest: "")
        let parts = EntryStampCodec.split(withContext)
        vm.noteAutomaticContext(onDraft: draft.id,
                                body: EntryStampCodec.join(stamp: parts.stamp ?? EntryStamp(), rest: parts.rest))
        model.replace(storedBody: withContext)
        // persist()
        var updated = draft
        updated.body = model.storedBody
        vm.autoSave(updated)
        #expect(vm.newDraftId == draft.id, "context alone is not user content")
        vm.stopEditing()
        #expect(vm.db.fetchEntry(id: draft.id) == nil, "Done discards a draft holding only automatic context")
    }

    @Test("onDisappear still flushes and snapshots a revision")
    func disappearSnapshotsRevision() throws {
        let (vm, dir) = Self.makeVM()
        defer { Self.cleanUp(vm, dir) }
        vm.autosaveDelay = .seconds(60)
        let entry = vm.createEntry(title: "Rev", body: "first")
        let (window, hosting) = Self.host(EditorView(vm: vm, entry: entry))
        let tv = try #require(Self.bodyTextView(in: hosting))
        window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        Self.type(" second", into: tv, window, hosting)
        let before = vm.db.revisionCount(entryId: entry.id)
        window.contentView = nil
        window.close()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        #expect(vm.pendingSave == nil, "the pending edit was flushed")
        #expect(vm.db.fetchEntry(id: entry.id)?.body == "first second")
        #expect(vm.db.revisionCount(entryId: entry.id) > before)
        #expect(vm.db.revisions(entryId: entry.id).contains { $0.wordCount == 2 })
    }

    private struct ZenPair: View {
        let vm: JournalViewModel
        let entry: JournalEntry
        let showSecond: Bool
        var body: some View {
            HStack {
                EditorView(vm: vm, entry: entry).id("detail")
                if showSecond { EditorView(vm: vm, entry: entry).id("zen") }
            }
        }
    }

    @Test("Zen's second editor on the same entry restores the first one's selection")
    func zenEditorsShareSelectionMemory() throws {
        let (vm, dir) = Self.makeVM()
        defer { Self.cleanUp(vm, dir) }
        let entry = vm.createEntry(title: "Zen", body: "The quick brown fox jumps.")
        let hosting = NSHostingView(rootView: ZenPair(vm: vm, entry: entry, showSecond: false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        Self.settle(window, hosting)
        let first = try #require(Self.bodyTextView(in: hosting))
        window.makeFirstResponder(first)
        first.setSelectedRange(NSRange(location: 4, length: 5))
        Self.settle(window, hosting)
        hosting.rootView = ZenPair(vm: vm, entry: entry, showSecond: true)
        Self.settle(window, hosting)
        var views: [NSTextView] = []
        func collect(_ v: NSView) {
            if let s = v as? NSScrollView, let t = s.documentView as? NSTextView,
               t.accessibilityLabel() == MarkdownTextEditor.bodyAccessibilityLabel { views.append(t) }
            v.subviews.forEach(collect)
        }
        collect(hosting)
        #expect(views.count == 2)
        let second = try #require(views.first { $0 !== first })
        #expect(second.selectedRange() == NSRange(location: 4, length: 5))
    }
}
