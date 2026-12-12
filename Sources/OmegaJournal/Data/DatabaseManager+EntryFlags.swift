import Foundation
import SQLite3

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
        setEntryFlag("is_pinned", value: pinned ? 1 : 0, id: id, updatedAt: updatedAt, context: "Pin failed")
    }

    @discardableResult
    func setFavorite(id: String, favorite: Bool, updatedAt: Date = Date()) -> Bool {
        setEntryFlag("is_favorite", value: favorite ? 1 : 0, id: id, updatedAt: updatedAt, context: "Favorite failed")
    }

    @discardableResult
    func setMood(id: String, mood: Mood, updatedAt: Date = Date()) -> Bool {
        setEntryFlag("mood", value: Int32(mood.rawValue), id: id, updatedAt: updatedAt, context: "Mood change failed")
    }

    /// `column` is one of the fixed names above, never user input.
    private func setEntryFlag(_ column: String, value: Int32, id: String, updatedAt: Date, context: String) -> Bool {
        execChecked("UPDATE entries SET \(column) = ?, updated_at = ? WHERE id = ?;", context: context) { stmt in
            sqlite3_bind_int(stmt, 1, value)
            sqlite3_bind_double(stmt, 2, updatedAt.timeIntervalSince1970)
            bindText(stmt, index: 3, value: id)
        }
    }
}
