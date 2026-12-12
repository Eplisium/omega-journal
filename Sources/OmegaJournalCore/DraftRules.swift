import Foundation

// MARK: - Blank-draft rule (automatic context)

/// Whether a new draft holds anything the user put there.
public enum DraftRules {
    /// True when the draft holds nothing but the automatic context the editor
    /// added by itself (`autoContextBody`, the full body it produced): no
    /// title, tags, mood or attachment, and a body equal to that context
    /// (whitespace at the ends ignored). Such a draft is discarded on Done
    /// like an untouched blank one.
    public static func isAutoContextOnly(title: String, body: String, tags: [String], moodIsDefault: Bool,
                                         hasAttachments: Bool, autoContextBody: String) -> Bool {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, tags.isEmpty,
              moodIsDefault, !hasAttachments else { return false }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == autoContextBody.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
