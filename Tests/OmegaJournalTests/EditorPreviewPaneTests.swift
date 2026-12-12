import AppKit
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// The editor's Split/Preview pane renders like the reader (same style
/// factory, `[[link]]` resolution) through the reader's caches, and only
/// when the debounced text changes.
@MainActor
@Suite("Editor preview pane", .serialized)
struct EditorPreviewPaneTests {
    private func settle(_ window: NSWindow, _ hosting: NSView, seconds: Double = 0.05) {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
    }

    /// One short layout + run-loop turn.
    private func pump(_ window: NSWindow, _ hosting: NSView) {
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let s = view as? NSScrollView, let t = s.documentView as? NSTextView { return t }
        for sub in view.subviews { if let t = textView(in: sub) { return t } }
        return nil
    }

    @Test("the preview style is the reader's, minus interactive tasks")
    func previewUsesReaderStyle() {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let titles: Set<String> = ["alpha"]
        let reader = MarkdownRenderStyle.reader(interactiveTasks: true, resolvedLinkTitles: titles, editorFontSize: 19,
                                                textFamily: W2EditTextFamily.allCases.last?.rawValue ?? "", legacyFontDesign: "default")
        let preview = MarkdownRenderStyle.reader(interactiveTasks: false, resolvedLinkTitles: titles, editorFontSize: 19,
                                                 textFamily: W2EditTextFamily.allCases.last?.rawValue ?? "", legacyFontDesign: "default")
        #expect(reader.fontDesign == preview.fontDesign)
        #expect(reader.textScale == preview.textScale && preview.textScale != 1)
        #expect(preview.resolvedLinkTitles == titles)
        #expect(reader.interactiveTasks && !preview.interactiveTasks)
        // Same cache key shape: an identical style is one render for both panes.
        W2EditReaderCache.reset()
        let before = W2EditReaderCache.renderCount
        _ = W2EditReaderCache.renderSegments("Hi [[alpha]]", style: preview, lineOffset: 0, titlesGeneration: 7)
        _ = W2EditReaderCache.renderSegments("Hi [[alpha]]", style: preview, lineOffset: 0, titlesGeneration: 7)
        #expect(W2EditReaderCache.renderCount == before + 1)
    }

    @Test("the image split is memoised per body")
    func piecesMemoised() {
        MarkdownBodyPieces.reset()
        let body = "Intro\n\n![](omega-attachment://a.png)\n\nOutro"
        let before = MarkdownBodyPieces.buildCount
        let first = MarkdownBodyPieces.pieces(of: body)
        for _ in 0..<5 { #expect(MarkdownBodyPieces.pieces(of: body) == first) }
        #expect(MarkdownBodyPieces.buildCount == before + 1)
        #expect(first.count == 3)
        _ = MarkdownBodyPieces.pieces(of: body + " more")
        #expect(MarkdownBodyPieces.buildCount == before + 2)
        #expect(MarkdownBodyPieces.pieces(of: body) == first)   // still cached (capacity > 1)
        #expect(MarkdownBodyPieces.buildCount == before + 2)
    }

    @Test("typing in split view does not re-render the preview per keystroke")
    func previewSkipsKeystrokes() async throws {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let vm = JournalViewModel()
        let entry = vm.createEntry(title: "Preview", body: "Some words with [[Nowhere]].")
        defer { vm.stopEditing(); vm.flushPendingSave(); vm.editorMode = .write; vm.db.hardDeleteEntry(id: entry.id) }
        vm.editorMode = .split
        let hosting = NSHostingView(rootView: EditorView(vm: vm, entry: entry))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        settle(window, hosting)
        let tv = try #require(textView(in: hosting))
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        settle(window, hosting)

        let before = EditorPreviewPane.evaluations
        let editorBefore = EditorView.bodyEvaluations
        for ch in "abcde" {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
            pump(window, hosting)   // well inside the 250 ms debounce
        }
        #expect(EditorView.bodyEvaluations - editorBefore < 5)   // EditorTextModel: not per keystroke
        #expect(EditorPreviewPane.evaluations - before <= 1, "preview re-rendered \(EditorPreviewPane.evaluations - before)× while typing")
        // After the debounce the preview catches up once.
        // A nested run loop inside a main-actor test never drains main-actor
        // jobs, so yield for real to let the debounce task finish.
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(150))
            settle(window, hosting)
        }
        #expect(EditorPreviewPane.evaluations > before)
    }
}
