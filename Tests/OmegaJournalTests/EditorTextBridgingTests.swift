import Testing
import AppKit
import SwiftUI
import OmegaJournalCore
@testable import OmegaJournal

/// The editor coordinator reads the live text without copying it and only does
/// work that changed: an equal style signature across SwiftUI renders, fonts
/// built once per signature, selection word counts sent only on change.
@Suite("Editor text bridging", .serialized)
@MainActor
struct EditorTextBridgingTests {
    private func makeEditor(_ palette: MarkdownEditorPalette, text: String = "",
                            onSelectionWords: ((Int) -> Void)? = nil) -> MarkdownTextEditor {
        MarkdownTextEditor(text: .constant(text), font: .systemFont(ofSize: 15), lineSpacing: 6,
                           controller: MarkdownEditorController(), palette: palette,
                           onSelectionWords: onSelectionWords)
    }

    /// Theme colour shapes the app uses: dynamic system colours, hex presets, the accent.
    static let themes: [(Color, Color, Color)] = [
        (.primary, .secondary, .accentColor),
        (Color(hex: "#2B2B2B")!, Color(hex: "#7A7A7A")!, Color(hex: "#C0392B")!),
        (Color(nsColor: .labelColor), Color(nsColor: .secondaryLabelColor), .blue),
    ]

    @Test("a palette rebuilt from the same theme on every render keeps the style signature")
    func signatureStableAcrossRenders() {
        for (body, secondary, accent) in Self.themes {
            // Each EditorView body evaluation builds a fresh palette from the theme's Colors.
            let first = makeEditor(MarkdownEditorPalette(bodyText: body, secondaryText: secondary, accent: accent))
            let second = makeEditor(MarkdownEditorPalette(bodyText: body, secondaryText: secondary, accent: accent))
            let c = MarkdownTextEditor.Coordinator(first)
            #expect(c.signature(for: first) == c.signature(for: second))
        }
        // A real change is still seen.
        let a = makeEditor(MarkdownEditorPalette(bodyText: .black, secondaryText: .gray, accent: .red))
        let b = makeEditor(MarkdownEditorPalette(bodyText: .black, secondaryText: .gray, accent: .green))
        let c = MarkdownTextEditor.Coordinator(a)
        #expect(c.signature(for: a) != c.signature(for: b))
        var bigger = makeEditor(.system)
        bigger.font = .systemFont(ofSize: 17)
        #expect(c.signature(for: makeEditor(.system)) != c.signature(for: bigger))
    }

    @Test("typing after a re-render stays incremental and reuses the cached fonts")
    func noFullRestylePerRender() throws {
        let doc = String(repeating: "Some **bold** and *italic* prose with `code`.\n\n", count: 200)
        let storage = NSTextStorage(string: doc)
        let pal = { MarkdownEditorPalette(bodyText: .primary, secondaryText: .secondary, accent: .accentColor) }
        let c = MarkdownTextEditor.Coordinator(makeEditor(pal(), text: doc))
        c.highlightNow(storage)
        #expect(c.fontBuildCount == 1)
        for i in 0..<5 {
            // SwiftUI re-render: a new MarkdownTextEditor value with a freshly built palette.
            c.parent = makeEditor(pal(), text: doc)
            #expect(c.styleSignature == c.signature(for: c.parent), "render \(i) would force a full restyle")
            let loc = 10 + i
            c.noteEdit(range: NSRange(location: loc, length: 0), replacementLength: 1, fenceSensitive: false)
            storage.replaceCharacters(in: NSRange(location: loc, length: 0), with: "x")
            c.highlightNow(storage)
            let r = try #require(c.lastHighlightRange)
            #expect(r.length < 200, "pass \(i) restyled \(r.length) chars")
        }
        #expect(c.fontBuildCount == 1)
    }

    @Test("the selection word count is sent only when it changes")
    func selectionWordsOnlyOnChange() {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        tv.string = "one two three four"
        let c = MarkdownTextEditor.Coordinator(makeEditor(.system, onSelectionWords: { _ in }))
        func select(_ r: NSRange) {
            tv.setSelectedRange(r)
            c.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: tv))
        }
        select(NSRange(location: 0, length: 0))   // first report: 0
        select(NSRange(location: 3, length: 0))   // caret move: still 0
        select(NSRange(location: 5, length: 0))
        #expect(c.selectionWordsSent == 1)
        select(NSRange(location: 0, length: 7))   // "one two" → 2
        select(NSRange(location: 4, length: 9))   // "two three" → 2
        #expect(c.selectionWordsSent == 2)
        select(NSRange(location: 0, length: 0))   // back to 0
        #expect(c.selectionWordsSent == 3)
    }

    @Test("nsText is the live storage string, not a copy")
    func nsTextIsLive() {
        let tv = NSTextView(frame: .zero)
        tv.string = "abc"
        let ns = tv.nsText
        #expect(ns.isEqual(to: "abc"))
        tv.textStorage?.replaceCharacters(in: NSRange(location: 3, length: 0), with: "d")
        #expect(ns.isEqual(to: "abcd"))   // same object, so callers must not hold it across edits
    }
}

@Suite("Editor text queries: String and NSString agree")
struct EditorTextQueryAgreementTests {
    static let corpus: [String] = [
        "", "/", "a /he", "/head", "x\n/quote", "and/or", "1/2", " /abcdefghijklmnopqrstuvwxyz",
        "```\n/code\n```\n/after", "~~~\n/x", "text [[Par", "[[a]] [[b|c", "a\r\n/hi", "😀 /emo", "é /e\u{301}",
        "para one\nstill one\n\n  \npara two 😀\n", "\n\n\n", "x", "line\r\n\r\nnext\r\nmore",
        "[[", "[x[[y", "a [[b\nc", "[[t]", "café [[Ré",
    ]

    @Test func slashContextAgrees() {
        for text in Self.corpus {
            let ns = text as NSString
            let fences = MarkdownLogic.codeBlockRanges(in: text)
            for caret in -1...(ns.length + 1) {
                #expect(SlashCommands.context(in: ns, caret: caret, codeRanges: fences)
                        == SlashCommands.context(in: text, caret: caret), "\(text.debugDescription) @\(caret)")
            }
        }
    }

    @Test func paragraphRangeAgrees() {
        for text in Self.corpus {
            let ns = text as NSString
            for caret in -1...(ns.length + 1) {
                #expect(WritingFocusLogic.paragraphRange(in: ns, caret: caret)
                        == WritingFocusLogic.paragraphRange(in: text, caret: caret), "\(text.debugDescription) @\(caret)")
            }
        }
    }

    @Test func wikiCompletionAgrees() {
        for text in Self.corpus {
            let ns = text as NSString
            for caret in -1...(ns.length + 1) {
                #expect(MarkdownLogic.wikiCompletionContext(in: ns, caret: caret)
                        == MarkdownLogic.wikiCompletionContext(in: text, caret: caret))
            }
        }
    }

    @Test func autoPairAgrees() {
        for text in Self.corpus + ["(x)", "`", "[a]"] {
            let ns = text as NSString
            for loc in 0...ns.length {
                for len in [0, min(1, ns.length - loc)] {
                    for ch: Character in ["(", ")", "[", "]", "`", "*", "a"] {
                        let sel = NSRange(location: loc, length: len)
                        #expect(MarkdownLogic.autoPairEdit(typed: ch, in: ns, selection: sel)
                                == MarkdownLogic.autoPairEdit(typed: ch, in: text, selection: sel))
                    }
                }
            }
        }
    }
}
