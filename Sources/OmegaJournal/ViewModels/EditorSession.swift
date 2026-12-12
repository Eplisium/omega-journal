import Foundation
import OmegaJournalCore

// MARK: - Editor session

/// The open editor of one window: which entry it edits, the blank-draft
/// markers of that session, Zen, the Write/Split/Preview mode and the save
/// indicator. There is ONE way to end a session, `close(_:)`; it drops the
/// draft markers, leaves Zen and settles the save indicator, so the next
/// editor never opens straight into full-window Zen with a stale
/// "Saved"/"Saving…" footer.
///
/// Persisting the pending autosave is NOT the session's job:
/// `JournalViewModel.stopEditing()` flushes before it closes, and every other
/// close path runs after a flush (`applyLibraryChange`, `reload`,
/// `relocateEntries`, `deleteForever`).
@MainActor
@Observable
final class EditorSession {
    enum EditorMode: String, CaseIterable, Identifiable {
        case write = "Write"
        case split = "Split"
        case preview = "Preview"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .write: "pencil"
            case .split: "rectangle.split.2x1"
            case .preview: "eye"
            }
        }
    }

    /// Why a session ended (documents each call site; the effect is the same).
    enum CloseReason: Equatable {
        /// Done, ⌘↩, locking a hidden entry: `stopEditing()`. Settles the
        /// indicator and leaves Zen even when no editor was open.
        case done
        /// The entry left the loaded scope (notebook switch, restore, move).
        case leftScope
        /// A trash / hide / bulk change closed the editor on its entry.
        case libraryChange
        /// The entry was deleted permanently.
        case deleted
    }

    /// The entry the editor shows, or nil when no editor is open.
    private(set) var editingEntryId: String?
    /// The blank entry the open editor session created (⌘N, a Calendar day),
    /// until it is given any content. Only this draft may be discarded
    /// outright; any other entry that ends up empty goes to Trash instead.
    @ObservationIgnored var newDraftId: String? {
        didSet { if newDraftId == nil { autoContextDraft = nil } }
    }
    /// The automatic context (place / weather / events) the editor added to
    /// the new draft by itself, as the full body it produced. A draft holding
    /// only that is still discarded on Done (`isDiscardableDraftContent`).
    @ObservationIgnored var autoContextDraft: (id: String, body: String)?
    var isZenMode = false
    var editorMode: EditorMode = .write
    /// Editor save indicator: `.pending` while a debounced autosave is queued,
    /// `.failed(reason)` while any snapshot in the save queue is unsaved.
    var saveState: SaveStatus = .idle

    @ObservationIgnored let saveQueue: SaveQueue
    @ObservationIgnored let db: DatabaseManager

    init(db: DatabaseManager, saveQueue: SaveQueue) {
        self.db = db
        self.saveQueue = saveQueue
    }

    var isOpen: Bool { editingEntryId != nil }

    /// Points the editor at `id` (switching from another entry keeps Zen).
    /// `asNewDraft` marks it as this session's blank draft.
    func open(_ id: String, asNewDraft: Bool = false) {
        editingEntryId = id
        dropStaleDraftMarkers()
        if asNewDraft { newDraftId = id }
    }

    /// Ends the session (see `CloseReason`).
    func close(_ reason: CloseReason) {
        let wasOpen = editingEntryId != nil
        editingEntryId = nil
        dropStaleDraftMarkers()
        guard wasOpen || reason == .done else { return }
        if isZenMode { isZenMode = false }
        // A failed save stays visible (and retryable) after the editor closes.
        let settled = saveQueue.currentFailureState ?? .idle
        if saveState != settled { saveState = settled }
    }

    /// The blank-draft marker belongs to one editor session only.
    private func dropStaleDraftMarkers() {
        if newDraftId != nil, newDraftId != editingEntryId { newDraftId = nil }
        if autoContextDraft != nil, autoContextDraft?.id != newDraftId { autoContextDraft = nil }
    }
}
