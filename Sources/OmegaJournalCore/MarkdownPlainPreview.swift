import Foundation

// MARK: - Plain-text preview of Markdown

/// Turns Markdown into short, readable plain text for cards (e.g. template
/// previews) so users see what they'll get — "Gratitude", "• One thing…" —
/// instead of raw syntax like "## Gratitude" or "- [ ] ".
public enum MarkdownPlainPreview {
    public static func lines(_ markdown: String, limit: Int = 6) -> [String] {
        var out: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            if inFence { if !line.isEmpty { out.append(line) }; if out.count >= limit { break }; continue }
            if line.isEmpty { continue }
            // Bare markers left after trimming ("- ", "- [ ] ") carry no content.
            if ["-", "*", "+", "- [ ]", "* [ ]", "- []", "- [x]", "- [X]"].contains(line) { continue }
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) && line.count >= 3 { continue }

            // Headings
            if line.hasPrefix("#") {
                line = String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            }
            // Block quotes
            while line.hasPrefix(">") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // Task items, then bullets
            if let rest = strip(line, prefixes: ["- [ ] ", "* [ ] ", "- [] "]) {
                line = "☐ " + rest
            } else if let rest = strip(line, prefixes: ["- [x] ", "- [X] ", "* [x] ", "* [X] "]) {
                line = "☑ " + rest
            } else if let rest = strip(line, prefixes: ["- ", "* ", "+ "]) {
                line = "• " + rest
            }
            line = inline(line)
            if line.isEmpty || line == "•" || line == "☐" { continue }
            out.append(line)
            if out.count >= limit { break }
        }
        return out
    }

    public static func text(_ markdown: String, limit: Int = 6) -> String {
        lines(markdown, limit: limit).joined(separator: "\n")
    }

    // MARK: One-line summary (list rows, Today cards)

    /// Separator between blocks (paragraphs, list items) in `summary`.
    public static let blockSeparator = " · "
    /// Joins a heading to the first block under it in `summary`.
    public static let headingSeparator = " — "
    /// Open / done task markers in `summary` (`☐`/`☑` read as stray glyphs in prose).
    public static let openTaskMarker = "○"
    public static let doneTaskMarker = "✓"

    /// Markdown flattened to ONE line of prose for list rows and Today cards.
    ///
    /// Joining `lines(_:)` with spaces ran headings into the text and dropped
    /// paragraph breaks ("It's live! What went well • Kept the scope tiny ☐
    /// Write a la…"). Here every block keeps its boundary:
    /// - a heading leads the first block under it: "What went well — Kept the scope tiny";
    ///   a heading with nothing under it stands alone;
    /// - paragraphs and list items are separated by " · " (wrapped lines of one
    ///   paragraph join with a space);
    /// - bullets and numbers are dropped, tasks read "○ Call mom" / "✓ Walk";
    /// - quotes keep their text, fences keep their code lines, rules vanish.
    /// Only the first `maxLines` non-blank lines are read (rows show ~2 lines).
    public static func summary(_ markdown: String, maxLines: Int = 16) -> String {
        var segments: [String] = []
        var heading: String?
        var paragraph: [String] = []
        var inFence = false
        var seen = 0

        func emit(_ raw: String) {
            let text = inline(raw)
            guard !text.isEmpty else { return }
            if let h = heading {
                segments.append(h + headingSeparator + text)
                heading = nil
            } else {
                segments.append(text)
            }
        }
        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            emit(paragraph.joined(separator: " "))
            paragraph.removeAll()
        }
        func setHeading(_ text: String) {
            flushParagraph()
            if let pending = heading { segments.append(pending) }
            let h = inline(text)
            heading = h.isEmpty ? nil : h
        }

        // Walk lines lazily: long bodies stop after `maxLines` instead of
        // splitting the whole entry on every row render.
        var cursor = markdown[...]
        while !cursor.isEmpty {
            let end = cursor.firstIndex(where: \.isNewline) ?? cursor.endIndex
            let raw = cursor[..<end]
            cursor = end == cursor.endIndex ? cursor[end...] : cursor[cursor.index(after: end)...]
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flushParagraph()
                inFence.toggle()
                continue
            }
            if line.isEmpty { flushParagraph(); continue }
            seen += 1
            if seen > maxLines { break }
            if inFence { emit(line); continue }
            if line.count >= 3, line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" || $0 == " " }) {
                flushParagraph(); continue
            }
            if line.hasPrefix("#") {
                let text = String(line.drop(while: { $0 == "#" }))
                // "#tag" (no space) is a hashtag, not a heading.
                if text.isEmpty || text.first == " " {
                    setHeading(text.trimmingCharacters(in: .whitespaces))
                    continue
                }
            }
            var body = line
            var isQuote = false
            while body.hasPrefix(">") {
                body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
                isQuote = true
            }
            if let item = listItem(body) {
                flushParagraph()
                if !item.isEmpty { emit(item) }
                continue
            }
            if isQuote && body.isEmpty { flushParagraph(); continue }
            paragraph.append(body)
        }
        flushParagraph()
        if let pending = heading { segments.append(pending) }
        return segments.joined(separator: blockSeparator)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Shown for an entry whose body has no readable text.
    public static let emptyEntryPreview = "No content"

    /// The list-row / Today-card preview of an entry body: the trailing
    /// location/weather stamp is removed, then `summary` flattens the rest.
    public static func entryPreview(body: String) -> String {
        let text = summary(EntryStampCodec.split(body).rest)
        return text.isEmpty ? emptyEntryPreview : text
    }

    /// A list item's text without its marker ("○ "/"✓ " for tasks), "" for a
    /// bare marker, or nil when `line` is not a list item.
    private static func listItem(_ line: String) -> String? {
        let open = ["- [ ]", "* [ ]", "+ [ ]", "- []", "* []"]
        let done = ["- [x]", "- [X]", "* [x]", "* [X]", "+ [x]", "+ [X]"]
        for marker in open where line == marker || line.hasPrefix(marker + " ") {
            let rest = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? "" : openTaskMarker + " " + rest
        }
        for marker in done where line == marker || line.hasPrefix(marker + " ") {
            let rest = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? "" : doneTaskMarker + " " + rest
        }
        if ["-", "*", "+"].contains(line) { return "" }
        if let rest = strip(line, prefixes: ["- ", "* ", "+ "]) { return rest }
        // "1. Step" / "2) Step"
        if let match = line.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) {
            return String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func strip(_ s: String, prefixes: [String]) -> String? {
        for p in prefixes where s.hasPrefix(p) {
            return String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Removes inline emphasis/code markers and collapses links to their text.
    static func inline(_ s: String) -> String {
        var r = s
        // [text](url) -> text ; ![alt](url) -> alt ; [[Wiki]] -> Wiki
        r = r.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        r = r.replacingOccurrences(of: #"\[\[([^\]\n]+)\]\]"#, with: "$1", options: .regularExpression)
        for marker in ["**", "__", "~~", "`"] {
            r = r.replacingOccurrences(of: marker, with: "")
        }
        r = r.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)([^*]+?)\*(?!\w)"#, with: "$1", options: .regularExpression)
        r = r.replacingOccurrences(of: #"(?<!\w)_(?!\s)([^_]+?)_(?!\w)"#, with: "$1", options: .regularExpression)
        return r.trimmingCharacters(in: .whitespaces)
    }
}
