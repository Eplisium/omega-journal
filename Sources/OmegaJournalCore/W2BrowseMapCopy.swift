import Foundation

/// Map workspace copy (pure, testable).
public enum W2BrowseMapCopy {
    public static let emptyTitle = "Add a place to an entry to see it here"

    /// Explains how places reach the map; names entries that have a place
    /// name but no coordinates so the user knows why they're missing.
    public static func emptyMessage(namedOnly: Int) -> String {
        guard namedOnly > 0 else {
            return "Use Add context in the editor to save where you are, or import from Apple Journal."
        }
        let lead = namedOnly == 1 ? "1 entry names a place" : "\(namedOnly) entries name a place"
        return "\(lead) without a map location. Use Add context in the editor to pin where you are."
    }
}
