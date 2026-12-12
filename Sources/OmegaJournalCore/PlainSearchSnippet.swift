import Foundation

// MARK: - Search snippets from plain text (pure)

/// Search-hit snippets for list rows and the command palette, cut from the
/// entry's PLAIN summary (`MarkdownPlainPreview.summary`) instead of the raw
/// Markdown body — the palette showed "- [ ] Call mom - [x] Water the plants".
/// Falls back to the raw body when a term only occurs in Markdown syntax
/// (e.g. searching "[x]"), so a matching entry never loses its snippet.
public enum PlainSearchSnippet {
    public static func forRecord(_ record: SearchQuery.Record, terms: [String], hiddenLocked: Bool,
                                 radius: Int = 56) -> SearchSnippet? {
        if record.isHidden && hiddenLocked { return nil }
        let plain = MarkdownPlainPreview.summary(EntryStampCodec.split(record.body).rest, maxLines: 400)
        return SearchSnippet.make(from: plain, terms: terms, radius: radius)
            ?? SearchSnippet.make(from: record.body, terms: terms, radius: radius)
    }
}
