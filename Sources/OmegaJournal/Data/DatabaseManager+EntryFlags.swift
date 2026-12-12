import Foundation

// MARK: - Metadata-only entry flags

/// Pin, favorite and mood are changed with one UPDATE of that column (plus
/// `updated_at`), never with a full `saveEntry` upsert. A window holding an
/// older in-memory copy of the entry must not be able to write that copy's
/// title or body back over newer text another window saved (the cross-window
/// data loss this replaces). Like `setArchived` / `setHidden`, these touch
/// no body, tag, FTS or cached-body state.
extension DatabaseManager {
    @discardableResult
    func setPinned(id: String, pinned: Bool, updatedAt: Date = Date()) -> Bool {
        entryRepository.setPinned(id: id, pinned: pinned, updatedAt: updatedAt)
    }

    @discardableResult
    func setFavorite(id: String, favorite: Bool, updatedAt: Date = Date()) -> Bool {
        entryRepository.setFavorite(id: id, favorite: favorite, updatedAt: updatedAt)
    }

    @discardableResult
    func setMood(id: String, mood: Mood, updatedAt: Date = Date()) -> Bool {
        entryRepository.setMood(id: id, mood: mood, updatedAt: updatedAt)
    }
}
