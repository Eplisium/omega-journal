import Foundation

// MARK: - Entry title display rule
//
// One rule for how an entry title is shown on every surface (list rows, reader,
// window title, accessibility labels, link graph, map pins, exports, EPUB,
// Ask your journal, Year in review, Shortcuts results): a title that is empty
// or contains only whitespace/newlines reads "Untitled". A real title is shown
// exactly as stored (no trimming). Display only — stored titles never change.

public enum EntryTitle {
    /// The placeholder shown for a blank title. One place to localise it later.
    public static let untitled = "Untitled"

    /// True when `raw` has no visible characters (empty, spaces, tabs, newlines).
    public static func isBlank(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The title to show for `raw`: "Untitled" when blank, otherwise `raw` unchanged.
    public static func display(_ raw: String) -> String {
        isBlank(raw) ? untitled : raw
    }

    /// The title used inside export/save FILE NAMES. Kept on the pre-R5 rule
    /// (only an exactly empty title becomes "Untitled") so existing file names
    /// and suggested save names don't change; display surfaces use `display`.
    public static func fileName(_ raw: String) -> String {
        raw.isEmpty ? untitled : raw
    }
}
