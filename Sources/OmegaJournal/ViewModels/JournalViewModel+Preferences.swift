import Foundation

/// Persisted editor preferences exposed to views, so views never touch the database directly.
extension JournalViewModel {
    /// Applies a font size that is already stored (loaded, or set in another
    /// window) without writing it again.
    func adoptEditorFontSize(_ size: Double) {
        adoptingSharedPreference = true
        defer { adoptingSharedPreference = false }
        editorFontSize = size
    }
}
