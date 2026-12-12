import Foundation
import OmegaJournalCore

// MARK: - Editor text model

/// The open editor's body text, owned by `EditorView` (one per editor) and
/// written by `MarkdownTextEditor`'s coordinator on every keystroke.
///
/// The text itself is NOT observed: `EditorView.body` never depends on it,
/// so typing re-renders only the small views that read what a keystroke
/// changes (the footer counts, the save hook). What is observed:
/// - `revision`: every change (typing or `replace`); the save hook keys on it.
/// - `externalRevision`: `replace(_:)` only — the text view must take the
///   new text, through its undo-aware replace (`MarkdownTextEditor.updateNSView`).
/// - `wordCount` / `charCount`: live up to `W2EditEditorSeed.liveCountLimit`,
///   on the preview debounce above it.
/// - `isEmpty` / `hasText`: change only on the empty ↔ non-empty edge.
/// - `previewText`: the debounced copy the preview pane renders.
/// - `stamp`: the place/weather stamp kept apart from the body text.
@MainActor
@Observable
final class EditorTextModel {
    /// The body text without its stamp line. Write it with `userEdited`
    /// (text view) or `replace` (everything else).
    @ObservationIgnored private(set) var text: String
    private(set) var revision = 0
    private(set) var externalRevision = 0
    private(set) var wordCount: Int
    private(set) var charCount: Int
    private(set) var isEmpty: Bool
    private(set) var hasText: Bool
    private(set) var previewText: String
    var stamp: EntryStamp

    /// Preview / long-entry count debounce (cancelled on each change).
    @ObservationIgnored private var catchUp: Task<Void, Never>?
    /// `revision` the preview and the long-entry counts last caught up with.
    @ObservationIgnored private var caughtUpRevision = 0
    @ObservationIgnored let previewDelay: Duration

    init(text: String, stamp: EntryStamp, words: Int, characters: Int, previewDelay: Duration = .milliseconds(250)) {
        self.text = text
        self.stamp = stamp
        wordCount = words
        charCount = characters
        isEmpty = text.isEmpty
        hasText = EditorTextModel.hasText(text)
        previewText = text
        self.previewDelay = previewDelay
    }

    /// Seeded from the memoized split of an entry body.
    convenience init(seed: W2EditEditorSeed.Seed) {
        self.init(text: seed.rest, stamp: seed.stamp ?? EntryStamp(), words: seed.words, characters: seed.characters)
    }

    /// The body holds something other than whitespace. Stops at the first
    /// such character (the old check trimmed a copy of the whole body).
    nonisolated static func hasText(_ body: String) -> Bool {
        body.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// The full body as stored: text plus the stamp line.
    var storedBody: String { EntryStampCodec.join(stamp: stamp, rest: text) }

    // MARK: Writes

    /// The text view's own edit (typing, paste, undo, a formatting command):
    /// its storage already holds `new`.
    func userEdited(_ new: String) {
        guard new != text else { return }
        apply(new)
    }

    /// The ONE path for writes that don't start in the text view (revision
    /// restore, writing help, context, image resize, a block appended without
    /// a live text view). The text view picks it up through its undo-aware
    /// replace, so ⌘Z still reverts it.
    func replace(_ new: String) {
        guard new != text else { return }
        apply(new)
        externalRevision &+= 1
    }

    /// Replaces text and stamp together from a full stored body.
    func replace(storedBody: String) {
        let parts = EntryStampCodec.split(storedBody)
        replace(parts.rest)
        let newStamp = parts.stamp ?? EntryStamp()
        if newStamp != stamp { stamp = newStamp }
    }

    private func apply(_ new: String) {
        text = new
        revision &+= 1
        let empty = new.isEmpty
        if empty != isEmpty { isEmpty = empty }
        let has = Self.hasText(new)
        if has != hasText { hasText = has }
        // Long entries count on the debounce below, not per keystroke.
        if new.utf16.count <= W2EditEditorSeed.liveCountLimit { updateCounts() }
        scheduleCatchUp()
    }

    // MARK: Debounced work

    private func scheduleCatchUp() {
        catchUp?.cancel()
        let delay = previewDelay
        catchUp = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.catchUpNow()
        }
    }

    /// Brings the preview copy and long-entry counts up to date now.
    func catchUpNow() {
        catchUp?.cancel()
        catchUp = nil
        guard caughtUpRevision != revision else { return }
        caughtUpRevision = revision
        if previewText != text { previewText = text }
        if text.utf16.count > W2EditEditorSeed.liveCountLimit { updateCounts() }
    }

    /// Stops the debounce (the editor went away).
    func cancelPendingWork() {
        catchUp?.cancel()
        catchUp = nil
    }

    private func updateCounts() {
        let words = MarkdownLogic.wordCount(text)
        if words != wordCount { wordCount = words }
        let chars = text.utf16.count
        if chars != charCount { charCount = chars }
    }
}
