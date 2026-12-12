import Foundation
import OmegaJournalCore

// MARK: - Editor session forwarders

/// `EditorSession` state under the view model's historical names, so views,
/// commands and tests keep compiling unchanged.
extension JournalViewModel {
    /// The entry the editor shows. Assigning routes through the session: an
    /// id opens it (`EditorSession.open`), nil closes it
    /// (`EditorSession.close(.leftScope)`); prefer calling those directly.
    var editingEntryId: String? {
        get { editor.editingEntryId }
        set {
            if let newValue { editor.open(newValue) } else { editor.close(.leftScope) }
        }
    }
    /// This editor session's untouched blank draft (see `EditorSession.newDraftId`).
    var newDraftId: String? {
        get { editor.newDraftId }
        set { editor.newDraftId = newValue }
    }
    /// Automatic context the editor added to the new draft by itself.
    var autoContextDraft: (id: String, body: String)? {
        get { editor.autoContextDraft }
        set { editor.autoContextDraft = newValue }
    }
    var isZenMode: Bool {
        get { editor.isZenMode }
        set { editor.isZenMode = newValue }
    }
    var editorMode: EditorMode {
        get { editor.editorMode }
        set { editor.editorMode = newValue }
    }
    /// Editor save indicator: `.pending` while a debounced autosave is queued,
    /// `.failed(reason)` while any snapshot in `unsavedSnapshots` is unsaved.
    var saveState: SaveState {
        get { editor.saveState }
        set { editor.saveState = newValue }
    }
}
