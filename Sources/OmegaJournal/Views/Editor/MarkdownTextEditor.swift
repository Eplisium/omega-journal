import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Markdown Text Editor
//
// SwiftUI's TextEditor gives no access to the selected range, so markdown formatting
// commands (bold, italic, link…) can't be implemented on top of it. This wraps a real
// NSTextView so we can wrap the selection, auto-continue lists, and syntax-highlight
// the markdown source as the user types.

/// Formatting operations the toolbar and ⌘-shortcuts can apply to the editor.
enum MarkdownCommand: CaseIterable {
    case bold, italic, code, strikethrough
    case heading1, heading2, heading3
    case bulletList, numberedList, checkbox, quote
    case link, divider, codeBlock
    /// Toggles `- [ ]` ↔ `- [x]` on the selected lines (converts bullets/plain lines to tasks).
    case toggleTask

    /// Characters placed on either side of the selection, for simple wrapping commands.
    var wrap: (String, String)? {
        switch self {
        case .bold: ("**", "**")
        case .italic: ("*", "*")
        case .code: ("`", "`")
        case .strikethrough: ("~~", "~~")
        default: nil
        }
    }

    /// Text inserted at the start of each selected line, for block commands.
    var linePrefix: String? {
        switch self {
        case .heading1: "# "
        case .heading2: "## "
        case .heading3: "### "
        case .bulletList: "- "
        case .numberedList: "1. "
        case .checkbox: "- [ ] "
        case .quote: "> "
        default: nil
        }
    }

    var icon: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .strikethrough: "strikethrough"
        case .heading1: "textformat.size.larger"
        case .heading2: "textformat.size"
        case .heading3: "textformat.size.smaller"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .checkbox: "checklist"
        case .quote: "text.quote"
        case .link: "link"
        case .divider: "minus"
        case .codeBlock: "curlybraces"
        case .toggleTask: "checkmark.square"
        }
    }

    var label: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .code: "Inline Code"
        case .strikethrough: "Strikethrough"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bulletList: "Bullet List"
        case .numberedList: "Numbered List"
        case .checkbox: "Checklist"
        case .quote: "Quote"
        case .link: "Link"
        case .divider: "Divider"
        case .codeBlock: "Code Block"
        case .toggleTask: "Toggle Task Done"
        }
    }

    /// Menu-bar shortcut (Format menu in `OmegaJournalApp`), shown in tooltips
    /// and the editor's Format menu so moving a command off the toolbar never
    /// hides how to reach it from the keyboard.
    var shortcutHint: String {
        switch self {
        case .bold: "⌘B"
        case .italic: "⌘I"
        case .strikethrough: "⇧⌘X"
        case .code: "⇧⌘E"
        case .heading1: "⌃⌘1"
        case .heading2: "⌃⌘2"
        case .heading3: "⌃⌘3"
        case .bulletList: "⇧⌘8"
        case .numberedList: "⇧⌘7"
        case .checkbox: "⇧⌘L"
        case .toggleTask: "⇧⌘D"
        case .quote: "⇧⌘'"
        case .link: "⇧⌘K"
        case .codeBlock: "⇧⌘J"
        case .divider: "⇧⌘-"
        }
    }

    /// Everyday commands kept as one-click toolbar icons.
    static let toolbarPrimary: [MarkdownCommand] = [.bold, .italic, .heading1, .heading2, .bulletList, .checkbox, .link]

    /// The editor's labeled Format menu: every command, grouped like the
    /// menu-bar Format menu, so nothing is lost by trimming the icon row.
    static let formatMenuSections: [[MarkdownCommand]] = [
        [.bold, .italic, .strikethrough, .code],
        [.heading1, .heading2, .heading3],
        [.bulletList, .numberedList, .checkbox, .toggleTask, .quote],
        [.link, .codeBlock, .divider],
    ]
}

/// Lets SwiftUI parents send formatting commands down into the NSTextView.
@MainActor
@Observable
final class MarkdownEditorController {
    @ObservationIgnored fileprivate weak var textView: NSTextView?

    func apply(_ command: MarkdownCommand) {
        // A source hidden behind the preview never takes format edits.
        guard let tv = textView, tv.enclosingScrollView?.isHidden != true else { return }
        tv.applyMarkdownCommand(command)
    }

    /// A Format-menu shortcut (sent to one window as `WindowRequest.format`). Applied
    /// only when it is meant for the body: ⌘B while typing in the Title, tag
    /// or find field must not edit the body out of sight.
    func applyMenuCommand(_ command: MarkdownCommand) {
        guard let tv = textView else { return }
        let focusWindow = NSApp?.keyWindow ?? tv.window
        guard Self.menuCommandTargetsBody(focused: focusWindow?.firstResponder, body: tv) else { return }
        apply(command)
    }

    /// The body takes a menu command when it has focus, or when nothing
    /// text-like does (no field to type in, e.g. right after a click on the
    /// toolbar). Any other text input — a field editor for the Title/tag
    /// fields, the find bar, another text view — owns the shortcut instead.
    static func menuCommandTargetsBody(focused: NSResponder?, body: NSTextView) -> Bool {
        guard let focused, focused !== body else { return true }
        return !(focused is NSText || focused is NSTextField)
    }

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }

    /// Inserts text at the caret, replacing any selection.
    func insert(_ text: String) {
        guard let tv = textView else { return }
        tv.insertText(text, replacementRange: tv.selectedRange())
    }

    /// Wraps the text view's own find bar visibility so Esc can close it first.
    var isFindBarVisible: Bool {
        textView?.enclosingScrollView?.isFindBarVisible ?? false
    }

    func hideFindBar() {
        guard let tv = textView else { return }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.hideFindInterface.rawValue
        tv.performTextFinderAction(item)
    }

    /// Opens the text view's find bar (optionally with replace).
    func showFind(replace: Bool = false) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        let item = NSMenuItem()
        item.tag = (replace ? NSTextFinder.Action.showReplaceInterface : NSTextFinder.Action.showFindInterface).rawValue
        tv.performTextFinderAction(item)
    }

    /// Applies a pure completion edit (slash command / wiki link) through the undo-aware path.
    func apply(_ edit: CompletionEdit) {
        guard let tv = textView else { return }
        let len = (tv.string as NSString).length
        guard edit.range.location >= 0, NSMaxRange(edit.range) <= len else { return }
        if tv.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
            tv.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
            tv.setSelectedRange(NSRange(location: min(edit.caret, (tv.string as NSString).length), length: 0))
            tv.didChangeText()
        }
        tv.window?.makeFirstResponder(tv)
    }

    /// Replaces the selection range with `edit` and selects `selectionLength` characters
    /// starting `caretOffset` into the inserted text (used by table placeholders).
    func apply(_ edit: CompletionEdit, selecting length: Int, at location: Int) {
        apply(edit)
        guard let tv = textView, length > 0 else { return }
        tv.setSelectedRange(NSRange(location: location, length: length))
    }

    /// Current caret (UTF-16) or nil without a text view.
    var caretLocation: Int? { textView?.selectedRange().location }
    /// True when the caret's line is empty before the slash (used to decide on a leading newline).
    var text: String { textView?.string ?? "" }
}

/// Inline suggestion popover state computed by the editor (positions are in the editor view's
/// top-left-origin coordinate space).
enum EditorSuggestion: Equatable {
    case slash(SlashContext, CGRect)
    case wiki(MarkdownWikiCompletion, CGRect)

    var caretRect: CGRect {
        switch self { case .slash(_, let r), .wiki(_, let r): r }
    }
}

enum SuggestionKey { case up, down, accept, dismiss }

/// Theme-driven colors for source highlighting.
struct MarkdownEditorPalette: Hashable {
    var text: NSColor
    var muted: NSColor
    var accent: NSColor
    var code: NSColor
    var link: NSColor
    var tag: NSColor

    static let system = MarkdownEditorPalette(
        text: .labelColor, muted: .secondaryLabelColor, accent: .controlAccentColor,
        code: .systemOrange, link: .controlAccentColor, tag: .controlAccentColor)
}

extension MarkdownEditorPalette {
    /// The editor palette for a theme's colours (EditorView caches one per theme).
    init(bodyText: Color, secondaryText: Color, accent: Color) {
        let accentNS = NSColor(accent)
        self.init(text: NSColor(bodyText), muted: NSColor(secondaryText), accent: accentNS,
                  code: accentNS.blended(withFraction: 0.35, of: .systemOrange) ?? .systemOrange,
                  link: accentNS, tag: accentNS.withAlphaComponent(0.85))
    }

    private struct ThemeKey: Hashable { let body: Color, secondary: Color, accent: Color, scheme: ColorScheme }
    @MainActor private static var cache: [ThemeKey: MarkdownEditorPalette] = [:]
    /// Palettes built (tests).
    @MainActor private(set) static var builds = 0

    /// `init(bodyText:secondaryText:accent:)`, built once per set of theme colours and
    /// appearance (a dynamic `Color` may convert differently in light and dark).
    @MainActor static func cached(bodyText: Color, secondaryText: Color, accent: Color,
                                  colorScheme: ColorScheme) -> MarkdownEditorPalette {
        let key = ThemeKey(body: bodyText, secondary: secondaryText, accent: accent, scheme: colorScheme)
        if let hit = cache[key] { return hit }
        if cache.count > 16 { cache.removeAll() }   // themes are few; never grows unbounded
        let made = MarkdownEditorPalette(bodyText: bodyText, secondaryText: secondaryText, accent: accent)
        cache[key] = made
        builds += 1
        return made
    }
}

/// What the highlighter's attributes depend on. A change means a full restyle;
/// equal signatures across SwiftUI updates keep typing incremental. Colours
/// compare by identity first, then by resolved sRGB components (an `NSColor`
/// rebuilt from a SwiftUI `Color` on every render need not be `isEqual`).
struct EditorStyleSignature: Equatable {
    let fontName: String
    let pointSize: CGFloat
    let lineSpacing: CGFloat
    let palette: MarkdownEditorPalette

    init(font: NSFont, lineSpacing: CGFloat, palette: MarkdownEditorPalette) {
        fontName = font.fontName
        pointSize = font.pointSize
        self.lineSpacing = lineSpacing
        self.palette = palette
    }

    static func == (a: Self, b: Self) -> Bool {
        a.fontName == b.fontName && a.pointSize == b.pointSize && a.lineSpacing == b.lineSpacing
            && sameColor(a.palette.text, b.palette.text) && sameColor(a.palette.muted, b.palette.muted)
            && sameColor(a.palette.accent, b.palette.accent) && sameColor(a.palette.code, b.palette.code)
            && sameColor(a.palette.link, b.palette.link) && sameColor(a.palette.tag, b.palette.tag)
    }

    static func sameColor(_ a: NSColor, _ b: NSColor) -> Bool {
        if a === b || a == b { return true }
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        return x.redComponent == y.redComponent && x.greenComponent == y.greenComponent
            && x.blueComponent == y.blueComponent && x.alphaComponent == y.alphaComponent
    }
}

/// Fonts the highlighter applies, built once per style signature
/// (`NSFontManager.convert` is not free and used to run on every pass).
struct EditorFonts {
    let base: NSFont
    let mono: NSFont
    let bold: NSFont
    let italic: NSFont
    let h1: NSFont
    let h2: NSFont
    let h3: NSFont
    /// `####`–`######` (the reader sizes these too; they used to get only the marker colour).
    let h4to6: NSFont

    func heading(_ level: Int) -> NSFont {
        switch level { case 1: h1; case 2: h2; case 3: h3; default: h4to6 }
    }

    init(base: NSFont) {
        self.base = base
        mono = NSFont.monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular)
        bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        h1 = NSFont.systemFont(ofSize: base.pointSize + 10, weight: .bold)
        h2 = NSFont.systemFont(ofSize: base.pointSize + 6, weight: .bold)
        h3 = NSFont.systemFont(ofSize: base.pointSize + 3, weight: .semibold)
        h4to6 = NSFont.systemFont(ofSize: base.pointSize, weight: .semibold)
    }
}

extension NSTextView {
    /// The live text, without copying it (`string` bridges the storage's mutable
    /// string to a Swift String: a whole-document copy). Read it inside one
    /// synchronous callback; never keep it across an edit.
    var nsText: NSString { textStorage?.mutableString ?? "" }
}

struct MarkdownTextEditor: NSViewRepresentable {
    /// The text when no `textModel` is given (ignored when one is).
    @Binding var text: String
    var font: NSFont
    var lineSpacing: CGFloat = 6
    var isTypewriterMode: Bool = false
    /// Dims every paragraph except the one holding the caret.
    var isFocusMode: Bool = false
    /// Max text column width in points (0 = fill the pane); the column is centred.
    var columnWidth: Double = 0
    /// See `OmegaTextView.minimumSideInset`.
    var minimumSideInset: CGFloat = 8
    /// Slash / `[[` popover state changes (nil = hide).
    var onSuggestion: ((EditorSuggestion?) -> Void)?
    /// Navigation keys while a popover is showing. Return true when consumed.
    var onSuggestionKey: ((SuggestionKey) -> Bool)?
    var controller: MarkdownEditorController
    var palette: MarkdownEditorPalette = .system
    var onCommandReturn: (() -> Void)?
    /// Esc pressed in the text view. Return true when handled (find bar / zen closed).
    var onEscape: (() -> Bool)?
    /// Number of words in the current selection (0 when nothing is selected).
    var onSelectionWords: ((Int) -> Void)?
    /// Called when the pasteboard holds an image and no text. Return true if consumed.
    var onPasteImage: ((Data, String) -> Bool)?
    /// False while the source is covered by the preview: the view stays mounted
    /// (caret, scroll position and undo survive a Preview round trip) but is
    /// hidden from clicks, the key-view loop and VoiceOver, and gives up focus.
    var isActive: Bool = true
    /// Entry id: the caret/selection (and whether the text had focus) is kept
    /// when this text view goes away and restored by the next one for the same
    /// entry — Zen mode swaps in a separate editor, and reopening an entry
    /// builds a new one. nil = no memory.
    var selectionMemoryKey: String? = nil
    /// The editor's text model (`EditorView`). When set it replaces `text`:
    /// the coordinator writes each edit into it (no Binding round trip), and
    /// the view takes its text only after `replace(_:)` — passed in
    /// `textModelRevision` so SwiftUI updates this view when it moves.
    var textModel: EditorTextModel? = nil
    /// `textModel.externalRevision` at the parent's last render.
    var textModelRevision = 0

    /// The current text (not observed: `EditorTextModel.text` is ignored by
    /// Observation, so reading it here never ties a render to typing).
    var currentText: String { textModel?.text ?? text }

    /// In-memory only; offsets and a focus flag, never text.
    @MainActor static var selectionMemory = EditorSelectionMemory()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Builds the scroll view + text view pair. Same construction as
    /// `NSTextView.scrollableTextView()`, with two differences: an `OmegaTextView`
    /// subclass (image paste, centred column) and a `WrappingScrollView` that
    /// pins the document width to the visible width.
    ///
    /// The old version created the text view 400pt wide inside a 0pt scroll
    /// view. With `.width` autoresizing the text view only ever grows by the
    /// clip view's *delta*, so it stayed 400pt wider than the pane forever and
    /// every line wrapped past the right edge (prose was clipped, never visible).
    static let bodyAccessibilityLabel = "Entry text"
    static let bodyAccessibilityHelp = "Markdown. Type a slash for formatting, dates, moods and links."

    static func makeScrollableTextView() -> (NSScrollView, OmegaTextView) {
        let scrollView = WrappingScrollView()
        let contentSize = scrollView.contentSize
        // TextKit 2 explicitly: viewport-based (non-contiguous) layout, so a
        // long entry is never laid out end to end on open or per keystroke.
        // Nothing below may touch `layoutManager` — that silently swaps the
        // view back to TextKit 1 (see `W2EditTextKit`).
        let textView = OmegaTextView(usingTextLayoutManager: true)
        textView.frame = NSRect(origin: .zero, size: contentSize)
        textView.installTextKit1FallbackHook()
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        // VoiceOver: without this the body is announced as a bare "text area".
        textView.setAccessibilityLabel(Self.bodyAccessibilityLabel)
        textView.setAccessibilityHelp(Self.bodyAccessibilityHelp)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = textView
        return (scrollView, textView)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let (scrollView, textView) = Self.makeScrollableTextView()
        textView.onPasteImage = { data, ext in context.coordinator.parent.onPasteImage?(data, ext) ?? false }
        textView.onCommandReturn = { [weak coordinator = context.coordinator] in
            guard let handler = coordinator?.parent.onCommandReturn else { return false }
            handler()
            return true
        }

        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 12)
        textView.columnWidth = columnWidth
        textView.minimumSideInset = minimumSideInset
        textView.padsForTypewriter = isTypewriterMode
        let text = currentText
        textView.string = text
        textView.selectionMemoryKey = selectionMemoryKey
        if let key = selectionMemoryKey,
           let saved = Self.selectionMemory.restore(for: key, textLength: (text as NSString).length) {
            textView.setSelectedRange(NSRange(location: saved.location, length: saved.length))
            textView.restoreFocusOnAttach = saved.wasFocused
            textView.revealSelectionOnAttach = true
        }

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        controller.textView = textView
        scrollView.isHidden = !isActive
        context.coordinator.applyHighlighting(to: textView, full: true)
        context.coordinator.observeUndo(of: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        controller.textView = textView

        // Only touch the text storage when the model genuinely diverged (equal text
        // must never be reassigned: it resets the caret and wipes the undo stack).
        var needsFull = false
        let text = currentText
        if !textView.nsText.isEqual(to: text) {
            let selected = textView.selectedRange()
            let whole = NSRange(location: 0, length: textView.nsText.length)
            // Replace through the undo-aware path so external edits stay undoable.
            if textView.shouldChangeText(in: whole, replacementString: text) {
                context.coordinator.suppressChangeCallback = true
                textView.textStorage?.replaceCharacters(in: whole, with: text)
                context.coordinator.suppressChangeCallback = false
                textView.didChangeText()
            }
            let safeLocation = min(selected.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: safeLocation, length: 0))
            needsFull = true
        }
        if context.coordinator.styleSignature != context.coordinator.signature(for: self) { needsFull = true }
        context.coordinator.applyHighlighting(to: textView, full: needsFull)

        if let omega = textView as? OmegaTextView {
            omega.columnWidth = columnWidth
            omega.minimumSideInset = minimumSideInset
            omega.padsForTypewriter = isTypewriterMode
        }
        context.coordinator.applyFocusDimming(to: textView)
        if isTypewriterMode {
            context.coordinator.centerCaret(in: textView, scrollView: scrollView)
        }
        Self.applyActive(isActive, scrollView: scrollView, textView: textView)
    }

    /// SwiftUI tears the editor down (entry switch, Zen toggle, closing the
    /// editor). Every text view shares the window's undo manager, so the dead
    /// view's typing would stay on Edit ▸ Undo: ⌘Z in the next editor would
    /// silently "undo" text in a detached view (and keep its storage alive).
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.stopObservingUndo()
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if let undo = coordinator.lastUndoManager ?? textView.undoManager {
            if let storage = textView.textStorage { undo.removeAllActions(withTarget: storage) }
            undo.removeAllActions(withTarget: textView)
        }
        coordinator.lastUndoManager = nil
    }

    /// Hides/shows the source without tearing it down. Hiding drops first
    /// responder so typing can't land in invisible text.
    static func applyActive(_ active: Bool, scrollView: NSScrollView, textView: NSTextView) {
        guard scrollView.isHidden == active else { return }
        if !active, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
        scrollView.isHidden = !active
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextEditor
        var suppressChangeCallback = false
        private var highlightScheduled = false
        private var needsFullPass = true
        /// Union of ranges touched since the last highlight pass (post-edit coordinates).
        private var dirtyRange: NSRange?
        private var lastCodeRanges: [NSRange] = []
        var styleSignature: EditorStyleSignature?
        /// Fonts for `styleSignature` (rebuilt only when it changes).
        private var fonts: EditorFonts?
        /// Last selection word count sent to `onSelectionWords` (only changes are sent).
        private var lastSelectionWords: Int?
        /// The (window) undo manager this text view registered its edits with,
        /// remembered while attached so `dismantleNSView` can clear them even
        /// once the view has left the window.
        weak var lastUndoManager: UndoManager?

        init(_ parent: MarkdownTextEditor) { self.parent = parent }

        func signature(for editor: MarkdownTextEditor) -> EditorStyleSignature {
            EditorStyleSignature(font: editor.font, lineSpacing: editor.lineSpacing, palette: editor.palette)
        }

        // MARK: Delegate

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            // Smart paste / auto-pairing. Skipped while an IME composition is in progress.
            let ns = textView.nsText
            if !textView.hasMarkedText(), let typed = replacementString {
                let sel = textView.selectedRange()
                if typed.count > 1, affectedCharRange == sel, sel.length > 0,
                   NSPasteboard.general.string(forType: .string) == typed,
                   let link = MarkdownLogic.pasteLink(selected: ns.substring(with: sel), pasted: typed) {
                    textView.insertText(link, replacementRange: sel)
                    return false
                }
                if typed.count == 1, let ch = typed.first, affectedCharRange == sel,
                   let edit = MarkdownLogic.autoPairEdit(typed: ch, in: ns, selection: sel) {
                    if edit.replacement.isEmpty {
                        textView.setSelectedRange(edit.selection)
                    } else {
                        textView.insertText(edit.replacement, replacementRange: edit.range)
                        textView.setSelectedRange(edit.selection)
                    }
                    return false
                }
            }
            let removed = affectedCharRange.length > 0 && NSMaxRange(affectedCharRange) <= ns.length
                ? ns.substring(with: affectedCharRange) : ""
            noteEdit(range: affectedCharRange, replacementLength: (replacementString as NSString?)?.length ?? 0,
                     fenceSensitive: W2EditFenceScan.hasFenceCharacter(removed)
                        || W2EditFenceScan.hasFenceCharacter(replacementString ?? ""))
            return true
        }

        /// Records an edit (pre-edit `range` replaced by `replacementLength` UTF-16
        /// units) so the next highlight pass restyles only what changed.
        /// `fenceSensitive`: whether the removed or inserted text holds a
        /// backtick or tilde (nil = unknown, e.g. a programmatic edit). An
        /// edit known not to is the only kind that may skip the
        /// whole-document fence scan.
        func noteEdit(range: NSRange, replacementLength: Int, fenceSensitive: Bool? = nil) {
            let newRange = NSRange(location: range.location, length: replacementLength)
            if let d = dirtyRange { dirtyRange = NSUnionRange(d, newRange) } else { dirtyRange = newRange }
            pendingEdits.append((range.location, range.length, replacementLength))
            if fenceSensitive != false { pendingEditsMayTouchFences = true }
        }

        /// Set by any pending edit that may have added or removed fence text.
        private var pendingEditsMayTouchFences = false
        /// Whole-document fence scans run / skipped (tests).
        private(set) var fenceScanCount = 0
        private(set) var fenceScanSkips = 0

        /// The fence ranges after the pending edits without rescanning the
        /// document, or nil when only a scan can tell: the edits may have
        /// touched fence text (removed / inserted, or on the edited lines),
        /// moved a range boundary, or touched a block that runs to the end of
        /// the text (an open fence grows with typing at the end).
        private func fastCodeRanges(in ns: NSString) -> [NSRange]? {
            guard !pendingEditsMayTouchFences, !pendingEdits.isEmpty, let dirty = dirtyRange,
                  NSMaxRange(dirty) <= ns.length else { return nil }
            var textLen = lastTextLength
            var ranges = lastCodeRanges
            for e in pendingEdits {
                if let last = ranges.last, NSMaxRange(last) == textLen, e.loc + e.oldLen >= last.location { return nil }
                guard let moved = W2EditFenceScan.shift(ranges, editAt: e.loc, oldLength: e.oldLen,
                                                        newLength: e.newLen) else { return nil }
                ranges = moved
                textLen += e.newLen - e.oldLen
            }
            guard textLen == ns.length else { return nil }
            if W2EditFenceScan.hasFenceCharacter(ns.substring(with: ns.lineRange(for: dirty))) { return nil }
            return ranges
        }

        /// Edits since the last pass, used to predict where unchanged code
        /// fences moved to. Without this, inserting one character shifts every
        /// later fence offset and looks like "fences changed" (a full restyle
        /// of the whole document on every keystroke).
        private var pendingEdits: [(loc: Int, oldLen: Int, newLen: Int)] = []

        /// Text length at the previous pass (to recognise a fence that runs to the end).
        private var lastTextLength = 0

        /// Maps the previous pass's code ranges through `pendingEdits`. Returns
        /// nil when an edit touches a range boundary (structure may have changed).
        /// `growTrailing`: a range ending at the end of the text is treated as an
        /// unterminated fence, so an edit at its end grows it (typing at the bottom
        /// of an open ``` block stays incremental instead of a full restyle).
        private func predictedCodeRanges(growTrailing: Bool = false) -> [NSRange]? {
            var ranges = lastCodeRanges
            var textLen = lastTextLength
            for e in pendingEdits {
                let delta = e.newLen - e.oldLen
                let editEnd = e.loc + e.oldLen
                var next: [NSRange] = []
                for r in ranges {
                    let runsToEnd = growTrailing && NSMaxRange(r) == textLen
                    if runsToEnd && e.loc > r.location && editEnd <= NSMaxRange(r) {
                        next.append(NSRange(location: r.location, length: r.length + delta))
                    } else if NSMaxRange(r) <= e.loc { next.append(r) }
                    else if r.location >= editEnd { next.append(NSRange(location: r.location + delta, length: r.length)) }
                    else if e.loc > r.location && editEnd < NSMaxRange(r) {
                        next.append(NSRange(location: r.location, length: r.length + delta))
                    } else { return nil }
                }
                ranges = next
                textLen += delta
            }
            return ranges
        }

        /// Synchronous highlight pass on `storage` (the async scheduler calls the
        /// same code). Exposed so tests can measure it without a run loop.
        func highlightNow(_ storage: NSTextStorage) { runHighlight(storage) }

        /// Range restyled by the most recent pass (whole document for a full pass).
        private(set) var lastHighlightRange: NSRange?

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if let undo = tv.undoManager { lastUndoManager = undo }
            if !suppressChangeCallback { writeBack(tv) }
            applyHighlighting(to: tv)
            applyFocusDimming(to: tv)
            updateSuggestion(in: tv, fromTyping: true)
            if parent.isTypewriterMode, let sv = tv.enclosingScrollView { centerCaret(in: tv, scrollView: sv) }
        }

        /// Hands the text view's text to the model (or binding) when it differs.
        @discardableResult
        private func writeBack(_ tv: NSTextView) -> Bool {
            if let model = parent.textModel {
                guard !tv.nsText.isEqual(to: model.text) else { return false }
                model.userEdited(tv.string)
            } else {
                guard !tv.nsText.isEqual(to: parent.text) else { return false }
                parent.text = tv.string
            }
            return true
        }

        // MARK: Undo of programmatic edits

        private var undoObservers: [NSObjectProtocol] = []
        private weak var observedTextView: NSTextView?

        /// Undoing or redoing an edit made through `shouldChangeText` +
        /// `replaceCharacters` (an external write in `updateNSView`, a slash
        /// or completion edit) restores the storage WITHOUT `textDidChange`,
        /// so the text on screen and the editor's text (and its autosave)
        /// drifted apart. The undo manager's own notifications close that gap.
        func observeUndo(of tv: NSTextView) {
            observedTextView = tv
            guard undoObservers.isEmpty else { return }
            for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
                // queue nil: delivered synchronously on the posting (main) thread.
                undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                    let manager = (note.object as AnyObject?).map(ObjectIdentifier.init)
                    MainActor.assumeIsolated { self?.undoManagerDidChange(manager) }
                })
            }
        }

        func stopObservingUndo() {
            undoObservers.forEach(NotificationCenter.default.removeObserver)
            undoObservers = []
        }

        private func undoManagerDidChange(_ manager: ObjectIdentifier?) {
            guard !suppressChangeCallback, let tv = observedTextView, let manager,
                  manager == tv.undoManager.map(ObjectIdentifier.init)
                    || manager == lastUndoManager.map(ObjectIdentifier.init) else { return }
            if writeBack(tv) { applyHighlighting(to: tv, full: true) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            applyFocusDimming(to: tv)
            updateSuggestion(in: tv, fromTyping: false)
            if parent.isTypewriterMode, let sv = tv.enclosingScrollView { centerCaret(in: tv, scrollView: sv) }
            guard let cb = parent.onSelectionWords else { return }
            let r = tv.selectedRange()
            let words = r.length == 0 ? 0 : MarkdownLogic.wordCount(tv.nsText.substring(with: r))
            guard words != lastSelectionWords else { return }
            lastSelectionWords = words
            selectionWordsSent += 1
            DispatchQueue.main.async { cb(words) }
        }

        // MARK: Suggestions (slash commands, [[ wiki links)

        /// `onSelectionWords` deliveries (tests).
        private(set) var selectionWordsSent = 0

        private var suggestionActive = false
        private var lastSuggestion: EditorSuggestion?
        /// Start offset of a token the user dismissed with Esc, so it doesn't pop straight back up.
        private var dismissedStart: Int?

        private func publish(_ s: EditorSuggestion?) {
            guard s != lastSuggestion else { return }
            lastSuggestion = s
            suggestionActive = s != nil
            let cb = parent.onSuggestion
            DispatchQueue.main.async { cb?(s) }
        }

        /// Typing may open a popover; mere caret movement may only update/close one.
        func updateSuggestion(in tv: NSTextView, fromTyping: Bool) {
            guard parent.onSuggestion != nil else { return }
            let sel = tv.selectedRange()
            guard !tv.hasMarkedText(), sel.length == 0 else { publish(nil); return }
            if !fromTyping && !suggestionActive { return }
            let ns = tv.nsText
            let caret = sel.location
            let ctxStart: Int
            var found: EditorSuggestion?
            if let wiki = MarkdownLogic.wikiCompletionContext(in: ns, caret: caret) {
                ctxStart = wiki.range.location
                found = .wiki(wiki, caretRect(in: tv, at: caret))
            } else if let slash = SlashCommands.context(in: ns, caret: caret, codeRanges: currentCodeRanges(ns)) {
                ctxStart = slash.range.location
                found = .slash(slash, caretRect(in: tv, at: caret))
            } else { dismissedStart = nil; publish(nil); return }
            if dismissedStart == ctxStart { publish(nil); return }
            dismissedStart = nil
            publish(found)
        }

        /// Fence ranges for `ns` without a rescan when the last highlight pass
        /// already knows them (that pass, or the edits since, predict them);
        /// otherwise a fresh scan.
        private func currentCodeRanges(_ ns: NSString) -> [NSRange] {
            if !needsFullPass, pendingEdits.isEmpty, lastTextLength == ns.length { return lastCodeRanges }
            if !needsFullPass, let fast = fastCodeRanges(in: ns) { return fast }
            return MarkdownLogic.codeBlockRanges(in: ns as String)
        }

        /// Caret rectangle in the scroll view's top-left-origin space.
        private func caretRect(in tv: NSTextView, at caret: Int) -> CGRect {
            guard let sv = tv.enclosingScrollView else { return .zero }
            let length = tv.nsText.length
            let ch = min(max(caret - 1, 0), max(length - 1, 0))
            var rect = CGRect.zero
            if length > 0, let r = W2EditTextKit.boundingRect(in: tv, characterRange: NSRange(location: ch, length: 1)) {
                rect = r
                rect.origin.x = caret == 0 ? rect.minX : rect.maxX
            }
            rect.origin.x += tv.textContainerOrigin.x
            rect.origin.y += tv.textContainerOrigin.y
            var inSV = tv.convert(rect, to: sv)
            if !sv.isFlipped { inSV.origin.y = sv.bounds.height - inSV.maxY }
            return inSV
        }

        func dismissCurrentSuggestion() {
            if let s = lastSuggestion {
                switch s { case .slash(let c, _): dismissedStart = c.range.location
                           case .wiki(let c, _): dismissedStart = c.range.location }
            }
            publish(nil)
        }

        // MARK: Focus dimming (non-destructive: temporary attributes only)

        /// What the last dimming pass applied (nil = nothing dimmed). Focus
        /// mode off and nothing dimmed costs nothing per keystroke; on, the
        /// sweep only re-runs when the active paragraph or length moved.
        private var dimmed: (active: NSRange, length: Int)?
        private(set) var focusSweepCount = 0

        func applyFocusDimming(to tv: NSTextView) {
            if !parent.isFocusMode && dimmed == nil { return }   // off and nothing dimmed: no text read
            let ns = tv.nsText
            guard parent.isFocusMode, ns.length > 0 else {
                if dimmed != nil {
                    W2EditTextKit.clearDimming(in: tv)
                    dimmed = nil
                    focusSweepCount += 1
                }
                return
            }
            let active = WritingFocusLogic.paragraphRange(in: ns, caret: tv.selectedRange().location)
            if let dimmed, dimmed.active == active, dimmed.length == ns.length { return }
            focusSweepCount += 1
            W2EditTextKit.clearDimming(in: tv)
            let dim = parent.palette.text.withAlphaComponent(0.3)
            W2EditTextKit.dim(WritingFocusLogic.dimRanges(textLength: ns.length, active: active).filter { $0.length > 0 },
                              color: dim, in: tv)
            dimmed = (active, ns.length)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if suggestionActive, let handler = parent.onSuggestionKey, !NSEvent.modifierFlags.contains(.command) {
                let key: SuggestionKey?
                switch selector {
                case #selector(NSResponder.moveUp(_:)): key = .up
                case #selector(NSResponder.moveDown(_:)): key = .down
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): key = .accept
                case #selector(NSResponder.cancelOperation(_:)): key = .dismiss
                default: key = nil
                }
                if let key {
                    if key == .dismiss { dismissCurrentSuggestion(); return true }
                    if handler(key) { return true }
                }
            }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // ⌘↩ never gets here: `OmegaTextView.performKeyEquivalent` takes it first.
                return continueList(in: textView)
            case #selector(NSResponder.insertTab(_:)):
                return shiftLines(in: textView, outdenting: false)
            case #selector(NSResponder.insertBacktab(_:)):
                return shiftLines(in: textView, outdenting: true)
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onEscape?() ?? false
            default:
                return false
            }
        }

        // MARK: Tab / Shift-Tab

        /// Tab indents list items (or any multi-line selection); Shift-Tab outdents.
        /// Returns false to let a plain Tab insert a tab character in ordinary prose.
        private func shiftLines(in textView: NSTextView, outdenting: Bool) -> Bool {
            let ns = textView.nsText
            let sel = textView.selectedRange()
            let lineRange = ns.lineRange(for: sel)
            let block = ns.substring(with: lineRange)
            // CRLF-safe: "\r\n" is one Character, so measure breaks in UTF-16.
            let (lines, trailingBreak) = MarkdownLogic.splitBlockLines(block)
            let multiLine = block.trimmingCharacters(in: .newlines).utf16.contains(10)
            let firstLine = (lines.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard multiLine || MarkdownLogic.isListLine(firstLine) || outdenting else { return false }

            let shifted = MarkdownLogic.shiftBlock(block, outdenting: outdenting)
            if shifted == block { return outdenting }   // swallow Shift-Tab even when nothing to remove
            guard textView.shouldChangeText(in: lineRange, replacementString: shifted) else { return true }
            textView.textStorage?.replaceCharacters(in: lineRange, with: shifted)
            let delta = (shifted as NSString).length - lineRange.length
            if multiLine || sel.length > 0 {
                textView.setSelectedRange(NSRange(location: lineRange.location, length: (shifted as NSString).length - trailingBreak))
            } else {
                textView.setSelectedRange(NSRange(location: max(lineRange.location, sel.location + delta), length: 0))
            }
            textView.didChangeText()
            return true
        }

        // MARK: List continuation

        /// Pressing Return inside a list item continues the list; on an empty item it ends
        /// (or outdents) it. All offsets are UTF-16.
        private func continueList(in textView: NSTextView) -> Bool {
            let ns = textView.nsText
            let sel = textView.selectedRange()
            let caret = min(sel.location, ns.length)
            let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
            var contentRange = lineRange
            while contentRange.length > 0, [10, 13].contains(ns.character(at: NSMaxRange(contentRange) - 1)) {
                contentRange.length -= 1
            }
            let line = ns.substring(with: contentRange)
            guard let ctx = MarkdownLogic.listContext(forLine: line) else { return false }
            // Caret inside the marker: behave like a normal newline.
            if caret - lineRange.location < ctx.markerLength && !ctx.isEmptyItem { return false }

            if ctx.isEmptyItem && sel.length == 0 {
                // Only when the caret is at the end of the (empty) item.
                guard caret >= NSMaxRange(contentRange) || caret - lineRange.location >= ctx.markerLength else { return false }
                if textView.shouldChangeText(in: contentRange, replacementString: ctx.exitLine) {
                    textView.textStorage?.replaceCharacters(in: contentRange, with: ctx.exitLine)
                    textView.setSelectedRange(NSRange(location: contentRange.location + (ctx.exitLine as NSString).length, length: 0))
                    textView.didChangeText()
                }
                return true
            }

            textView.insertText("\n" + ctx.nextPrefix, replacementRange: sel)

            // Ordered lists: renumber following siblings so inserting mid-list stays consistent.
            if ctx.orderedNumber != nil {
                let text = textView.string
                let newLine = MarkdownLogic.lineIndex(ofUTF16Offset: textView.selectedRange().location, in: text)
                if let edit = MarkdownLogic.renumberEdit(in: text, fromLine: newLine) {
                    let keep = textView.selectedRange()
                    if textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
                        textView.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
                        textView.setSelectedRange(keep)
                        textView.didChangeText()
                    }
                }
            }
            return true
        }

        /// Keeps the caret vertically centred (typewriter scrolling).
        func centerCaret(in textView: NSTextView, scrollView: NSScrollView) {
            let caret = textView.selectedRange()
            guard let rect = W2EditTextKit.boundingRect(in: textView, characterRange: caret) else { return }
            let clamped = WritingFocusLogic.typewriterOffset(
                caretMidY: Double(rect.midY + textView.textContainerOrigin.y),
                viewportHeight: Double(scrollView.contentView.bounds.height),
                documentHeight: Double(textView.bounds.height))
            guard abs(scrollView.contentView.bounds.origin.y - CGFloat(clamped)) > 0.5 else { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(clamped)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        // MARK: Syntax highlighting

        /// Highlighting runs on the shared text storage; coalesce so fast typing stays smooth.
        /// Only the edited paragraph(s) are restyled unless `full` is requested, or a code
        /// fence appeared/disappeared (which changes styling further down the document).
        func applyHighlighting(to textView: NSTextView, full: Bool = false) {
            if full { needsFullPass = true }
            guard !highlightScheduled else { return }
            highlightScheduled = true
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self else { return }
                self.highlightScheduled = false
                guard let textView, let storage = textView.textStorage else { return }
                self.runHighlight(storage)
            }
        }

        private func runHighlight(_ storage: NSTextStorage) {
            let ns = storage.string as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            let codeRanges: [NSRange]
            if !needsFullPass, let fast = fastCodeRanges(in: ns) {
                // Plain prose edit: the fences only moved with the text.
                codeRanges = fast
                fenceScanSkips += 1
            } else {
                codeRanges = MarkdownLogic.codeBlockRanges(in: storage.string)
                fenceScanCount += 1
                if codeRanges != lastCodeRanges, codeRanges != predictedCodeRanges(),
                   codeRanges != predictedCodeRanges(growTrailing: true) { needsFullPass = true }
            }
            lastCodeRanges = codeRanges
            lastTextLength = ns.length
            pendingEdits.removeAll()
            pendingEditsMayTouchFences = false

            var target = fullRange
            if !needsFullPass, let dirty = dirtyRange, NSMaxRange(dirty) <= ns.length, dirty.length < 20_000 {
                target = ns.lineRange(for: dirty)
            } else if !needsFullPass, dirtyRange == nil {
                return
            }
            needsFullPass = false
            dirtyRange = nil
            styleSignature = signature(for: parent)
            lastHighlightRange = target
            highlight(storage, in: target, codeRanges: codeRanges)
        }

        private func highlight(_ storage: NSTextStorage, in range: NSRange, codeRanges: [NSRange]) {
            let f = fontsForCurrentStyle()
            let baseFont = f.base
            let pal = parent.palette
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = parent.lineSpacing

            let text = storage.string
            let ns = text as NSString
            let mono = f.mono

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: pal.text,
                .paragraphStyle: paragraph,
            ], range: range)

            // Code blocks: mono, no other styling inside.
            for cr in codeRanges {
                let inter = NSIntersectionRange(cr, range)
                if inter.length > 0 {
                    storage.addAttributes([.font: mono, .foregroundColor: pal.code], range: inter)
                }
            }

            // The grammar is Core's (`MarkdownHighlight`, shared with parseBlocks);
            // this only maps kinds to attributes, in span order (later wins).
            for span in MarkdownHighlight.spans(in: ns, range: range, codeRanges: codeRanges) {
                storage.addAttributes(Self.attributes(for: span.kind, fonts: f, palette: pal), range: span.range)
            }

            storage.endEditing()
        }

        static func attributes(for kind: MarkdownHighlightKind, fonts f: EditorFonts,
                               palette pal: MarkdownEditorPalette) -> [NSAttributedString.Key: Any] {
            switch kind {
            case .heading(let level): [.font: f.heading(level)]
            case .headingMarker: [.foregroundColor: pal.accent.withAlphaComponent(0.6)]
            case .bold: [.font: f.bold]
            case .italic: [.font: f.italic]
            case .strikethrough: [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: pal.muted]
            case .inlineCode: [.font: f.mono, .foregroundColor: pal.code]
            case .listMarker: [.foregroundColor: pal.accent]
            case .completedTask: [.foregroundColor: pal.muted]
            case .taskMarker: [.foregroundColor: pal.accent, .font: f.bold]
            case .quote: [.foregroundColor: pal.muted, .font: f.italic]
            case .rule: [.foregroundColor: pal.muted.withAlphaComponent(0.6)]
            case .link, .wikiLink: [.foregroundColor: pal.link]
            case .tag: [.foregroundColor: pal.tag]
            }
        }

        /// Fonts for the current style; rebuilt only when the signature moved.
        private var fontsSignature: EditorStyleSignature?
        private(set) var fontBuildCount = 0
        private func fontsForCurrentStyle() -> EditorFonts {
            let sig = styleSignature ?? signature(for: parent)
            if let fonts, fontsSignature == sig { return fonts }
            let built = EditorFonts(base: parent.font)
            fonts = built
            fontsSignature = sig
            fontBuildCount += 1
            return built
        }
    }
}

// MARK: - NSTextView command application

extension NSTextView {
    /// Applies a markdown formatting command to the current selection.
    func applyMarkdownCommand(_ command: MarkdownCommand) {
        let ns = string as NSString
        let selection = selectedRange()

        // Inline wrapping: **bold**, *italic*, `code`, ~~strike~~ — markers just
        // outside the selection count, and bold/italic share star runs.
        if let (open, close) = command.wrap {
            let edit = MarkdownLogic.inlineWrapEdit(open: open, close: close, in: string, selection: selection)
            guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
            textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
            setSelectedRange(edit.selection)
            didChangeText()
            return
        }

        if command == .toggleTask {
            let lineRange = ns.lineRange(for: selection)
            // CRLF-safe split; the trailing line break stays out of the selection.
            let (lines, trailingBreak) = MarkdownLogic.splitBlockLines(ns.substring(with: lineRange))
            let out = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : MarkdownLogic.cycledTaskLine($0) }
                .joined(separator: "\n") + (trailingBreak > 0 ? "\n" : "")
            replaceAndSelect(out, in: lineRange, selectLength: (out as NSString).length - trailingBreak)
            didChangeText()
            return
        }

        // Line prefixes: headings, lists, quotes
        if let prefix = command.linePrefix {
            let lineRange = ns.lineRange(for: selection)
            let replacement = OmegaCore.applyLinePrefix(prefix, to: ns.substring(with: lineRange))
            replaceAndSelect(replacement, in: lineRange, selectLength: (replacement as NSString).length)
            didChangeText()
            return
        }

        switch command {
        case .link:
            let selected = ns.substring(with: selection)
            let label = selected.isEmpty ? "text" : selected
            let replacement = "[\(label)](url)"
            // Put the caret on "url" so the user can type straight over it.
            let urlOffset = selection.location + (("[\(label)](" ) as NSString).length
            replaceAndSelect(replacement, in: selection, selectLength: 0)
            setSelectedRange(NSRange(location: urlOffset, length: 3))

        case .divider:
            insertBlock("\n---\n")

        case .codeBlock:
            let selected = ns.substring(with: selection)
            let replacement = "```\n\(selected)\n```"
            replaceAndSelect(replacement, in: selection, selectLength: 0)
            // Caret lands just after the opening fence.
            setSelectedRange(NSRange(location: selection.location + 4, length: (selected as NSString).length))

        default:
            break
        }
        didChangeText()
    }

    private func insertBlock(_ text: String) {
        insertText(text, replacementRange: selectedRange())
    }

    private func replaceAndSelect(_ replacement: String, in range: NSRange, selectLength: Int) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        setSelectedRange(NSRange(location: range.location, length: selectLength))
    }
}


/// Scroll view that keeps its document view exactly as wide as the visible area,
/// so wrapped text can never run off the right edge — regardless of the initial
/// frame, sidebar toggles, split/preview switches or scroller style changes.
final class WrappingScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let doc = documentView else { return }
        let width = contentSize.width
        if abs(doc.frame.width - width) > 0.5 {
            doc.setFrameSize(NSSize(width: width, height: doc.frame.height))
        }
        // Typewriter padding is half the viewport *height*; a vertical-only
        // resize never changes the document width, so refresh it here too
        // (it used to stay at the height the editor opened with).
        (doc as? OmegaTextView)?.refreshInsets()
    }
}

/// NSTextView that hands pasted images to the host (as attachments) instead of dropping them.
final class OmegaTextView: NSTextView {
    var onPasteImage: ((Data, String) -> Bool)?
    /// ⌘↩ while typing (Done). Returns true when handled.
    var onCommandReturn: (() -> Bool)?

    /// ⌘↩ arrives as a key equivalent, not as `insertNewline`: the menu's
    /// Edit Entry ⌘↩ is disabled while editing, so without this the press
    /// just beeps. Only the focused text view takes it, and only plain ⌘↩.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, Self.isCommandReturn(event), onCommandReturn?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// True for ⌘↩ / ⌘⌤ with no other modifiers (⇧⌘↩ is Zen mode).
    nonisolated static func isCommandReturn(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 else { return false }
        return event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
    }
    /// See `MarkdownTextEditor.selectionMemoryKey`.
    var selectionMemoryKey: String?
    var restoreFocusOnAttach = false
    var revealSelectionOnAttach = false

    /// Records the caret for the next text view of this entry. Zen mode swaps
    /// editors with an animation, so the new view is built while this one is
    /// still on screen: the memory must already be current at that moment
    /// (written on every selection/focus change), not only on removal.
    /// A view that merely lost focus never records "unfocused" — the other
    /// editor of the same entry is the one that has it.
    func rememberSelection(focused: Bool) {
        guard let key = selectionMemoryKey, window != nil else { return }
        let r = selectedRange()
        let keepFocus = MarkdownTextEditor.selectionMemory.restore(for: key, textLength: Int.max)?.wasFocused ?? false
        MarkdownTextEditor.selectionMemory.remember(
            .init(location: r.location, length: r.length, wasFocused: focused || keepFocus), for: key)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { rememberSelection(focused: true) }
        return ok
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, let window, window.firstResponder === self { rememberSelection(focused: true) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, window.firstResponder === self { rememberSelection(focused: true) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, restoreFocusOnAttach || revealSelectionOnAttach else { return }
        let focus = restoreFocusOnAttach
        restoreFocusOnAttach = false
        revealSelectionOnAttach = false
        // Next run-loop turn: SwiftUI finishes inserting the hierarchy first.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                if focus, self.enclosingScrollView?.isHidden != true { window.makeFirstResponder(self) }
                self.scrollRangeToVisible(self.selectedRange())
            }
        }
    }

    /// Centred column width (0 = fill). The inset grows with the view so the text column stays centred.
    var columnWidth: Double = 0 { didSet { if oldValue != columnWidth { refreshInsets() } } }
    /// Typewriter mode pads the document so the first/last lines can reach the vertical centre.
    var padsForTypewriter = false { didSet { if oldValue != padsForTypewriter { refreshInsets() } } }
    /// Smallest side inset (points) when the column is wider than the view.
    /// The editor uses the reader's edge inset minus line-fragment padding so
    /// text starts at the same x in both modes.
    var minimumSideInset: CGFloat = 8 { didSet { if oldValue != minimumSideInset { refreshInsets() } } }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        // Never be wider than the visible area: a wider document view wraps
        // text past the pane's right edge where it can't be seen.
        if !isHorizontallyResizable, let scroll = enclosingScrollView {
            let visible = scroll.contentSize.width
            if visible > 0 { size.width = visible }
        }
        super.setFrameSize(size)
        refreshInsets()
    }

    func refreshInsets() {
        let col = WritingFocusLogic.clampedColumnWidth(columnWidth)
        let width: CGFloat = col > 0 ? max(minimumSideInset, (bounds.width - CGFloat(col)) / 2) : minimumSideInset
        let viewport = enclosingScrollView?.contentView.bounds.height ?? 0
        let height: CGFloat = padsForTypewriter && viewport > 0 ? max(12, viewport / 2) : 12
        if abs(textContainerInset.width - width) > 0.5 || abs(textContainerInset.height - height) > 0.5 {
            textContainerInset = NSSize(width: width, height: height)
        }
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if pb.string(forType: .string) == nil, let handler = onPasteImage {
            if let png = pb.data(forType: .png), handler(png, "png") { return }
            if let tiff = pb.data(forType: .tiff), handler(tiff, "tiff") { return }
        }
        super.paste(sender)
    }
}
