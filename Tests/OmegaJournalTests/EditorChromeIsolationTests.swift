import AppKit
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// EditorView's chrome is a separate, Equatable struct that never sees the
/// body: typing re-renders the editor, not the toolbar and its two hidden
/// measuring rows.
@MainActor
@Suite("Editor chrome isolation", .serialized)
struct EditorChromeIsolationTests {
    private func settle(_ window: NSWindow, _ hosting: NSView) {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let s = view as? NSScrollView, let t = s.documentView as? NSTextView { return t }
        for sub in view.subviews { if let t = textView(in: sub) { return t } }
        return nil
    }

    @Test("typing does not re-evaluate the chrome", arguments: [1100.0, 458.0])
    func typingSkipsChrome(width: Double) throws {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let vm = JournalViewModel()
        let entry = vm.createEntry(title: "Chrome", body: "Some words already here.")
        defer { vm.stopEditing(); vm.flushPendingSave(); vm.db.hardDeleteEntry(id: entry.id) }
        vm.editorMode = .write
        let hosting = NSHostingView(rootView: EditorView(vm: vm, entry: entry))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        settle(window, hosting)
        let tv = try #require(textView(in: hosting))
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        settle(window, hosting)

        let before = EditorChrome.evaluations
        let editorBefore = EditorView.bodyEvaluations
        for ch in " more text" {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
            settle(window, hosting)
        }
        #expect(tv.string.hasSuffix(" more text"))
        #expect(vm.entry(id: entry.id)?.body.hasSuffix(" more text") == true, "edits still reach the model")
        // The editor itself re-renders per keystroke (the old inline chrome ran with it every time)…
        #expect(EditorView.bodyEvaluations - editorBefore >= 10)
        // …the chrome does not.
        #expect(EditorChrome.evaluations == before, "chrome re-rendered \(EditorChrome.evaluations - before)× for 10 keystrokes")

        // A chrome input still re-renders it.
        vm.editorMode = .split
        settle(window, hosting)
        #expect(EditorChrome.evaluations > before)
        vm.editorMode = .write
    }

    @Test("hasText matches the old trimming check")
    func hasTextMatchesTrim() {
        for s in ["", " ", "\n\n\t", "\u{00A0}", "\u{2028}", "a", "  x  ", "\n😀", "\r\n", "\u{3000}"] {
            #expect(EditorView.hasText(s) == !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(s.debugDescription)")
        }
    }

    @Test("text size steps through the presets")
    func fontSizeSteps() {
        #expect(EditorView.steppedFontSize(15, by: 1) == 17)
        #expect(EditorView.steppedFontSize(16, by: -1) == 13 || EditorView.steppedFontSize(16, by: -1) == 15)
        #expect(EditorView.steppedFontSize(22, by: 1) == 22)
        #expect(EditorView.steppedFontSize(13, by: -1) == 13)
    }

    @Test("the editor palette is built once per theme and appearance")
    func paletteCachedByTheme() {
        let start = MarkdownEditorPalette.builds
        let a = MarkdownEditorPalette.cached(bodyText: .indigo, secondaryText: .mint, accent: .pink, colorScheme: .light)
        let b = MarkdownEditorPalette.cached(bodyText: .indigo, secondaryText: .mint, accent: .pink, colorScheme: .light)
        #expect(MarkdownEditorPalette.builds == start + 1)
        #expect(a == b)
        _ = MarkdownEditorPalette.cached(bodyText: .indigo, secondaryText: .mint, accent: .pink, colorScheme: .dark)
        #expect(MarkdownEditorPalette.builds == start + 2)
    }

    @Test("opening an entry without history keeps one manual baseline revision")
    func revisionBaselineOnce() {
        TestSharedEnvironment.pin()
        let vm = JournalViewModel()
        let entry = vm.createEntry(title: "Baseline", body: "Old words.")
        defer { vm.flushPendingSave(); vm.db.hardDeleteEntry(id: entry.id) }
        let start = vm.db.revisions(entryId: entry.id)
        vm.snapshotRevisionBaselineIfNeeded(of: entry)
        vm.snapshotRevisionBaselineIfNeeded(of: entry)
        let after = vm.db.revisions(entryId: entry.id)
        if start.isEmpty {
            #expect(after.count == 1)
            #expect(after.first?.isAuto == false)
        } else {
            #expect(after.count == start.count, "an entry with history gets no extra baseline")
        }
    }
}
