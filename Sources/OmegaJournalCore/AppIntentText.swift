import Foundation

/// Text that arrives from Siri, Shortcuts or a deep link.
public enum AppIntentText {
    /// Trimmed text, or nil when empty.
    public static func clean(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
