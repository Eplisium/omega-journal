import Foundation

// MARK: - What a landed autosave can change

/// Which derived state a saved edit can have moved. The keystroke path does
/// no derived work at all; when the debounced write lands only the narrowest
/// refresh that covers the change runs.
public enum SaveImpact: Int, Comparable, Sendable {
    /// Nothing derived reads the changed fields.
    case none
    /// Title, body, mood or date changed: smart-folder rules may match
    /// differently (and Spotlight titles may move).
    case smartFolders
    /// Tags or visibility / lifecycle / notebook changed: tag counts and tree,
    /// notebook counts and smart folders all re-derive.
    case organization

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public static func classify(isNewToLists: Bool, tagsChanged: Bool, scopeChanged: Bool,
                                contentChanged: Bool) -> SaveImpact {
        if isNewToLists || tagsChanged || scopeChanged { return .organization }
        return contentChanged ? .smartFolders : .none
    }
}
