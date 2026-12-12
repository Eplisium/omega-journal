import Foundation

// MARK: - Source-view highlighting grammar (pure, UTF-16)
//
// What the editor colours, as kinds over UTF-16 ranges. Block kinds come
// from the same line classifiers `parseBlocks` uses (heading, task, bullet,
// ordered, quote, rule), so a line is a task / heading / rule in the editor
// exactly when the reader renders it as one. Inline kinds come from one
// regex table. The editor maps kinds to attributes and keeps its own
// dirty-paragraph and fence-prediction machinery.

public enum MarkdownHighlightKind: Equatable, Sendable {
    /// Whole heading line (font by level, 1–6).
    case heading(level: Int)
    /// The `#`… marker and the space after it.
    case headingMarker
    case bold
    case italic
    case strikethrough
    case inlineCode
    /// Bullet or ordered-list marker (indent included).
    case listMarker
    /// Whole line of a checked task.
    case completedTask
    /// `- [ ]` / `- [x]` (indent included).
    case taskMarker
    /// Whole quoted line.
    case quote
    /// Whole horizontal-rule line.
    case rule
    /// `[text](url)`.
    case link
    /// `[[Title]]` / `[[Title|alias]]` (the reader's definition).
    case wikiLink
    case tag
}

public struct MarkdownHighlightSpan: Equatable, Sendable {
    public let range: NSRange
    public let kind: MarkdownHighlightKind
    public init(range: NSRange, kind: MarkdownHighlightKind) { self.range = range; self.kind = kind }
}

public enum MarkdownHighlight {
    // Inline grammar. Lookbehinds see only the scanned range (opaque bounds),
    // which is always whole lines.
    private static let boldRegex = try? NSRegularExpression(pattern: #"\*\*[^*\n]+\*\*"#)
    private static let italicStarRegex = try? NSRegularExpression(pattern: #"(?<!\*)\*[^*\n]+\*(?!\*)"#)
    private static let italicUnderscoreRegex = try? NSRegularExpression(pattern: #"(?<![\w_])_[^_\n]+_(?![\w_])"#)
    private static let strikeRegex = try? NSRegularExpression(pattern: #"~~[^~\n]+~~"#)
    /// URL may contain one level of balanced parens, e.g. wiki/Foo_(bar).
    private static let linkRegex = try? NSRegularExpression(pattern: #"\[[^\]\n]*\]\((?:[^()\n]|\([^()\n]*\))*\)"#)
    private static let tagRegex = try? NSRegularExpression(pattern: #"(?<![\w/])#[A-Za-z0-9_-]+"#)

    private enum LineBlock {
        case heading(level: Int, marker: NSRange)
        case rule
        case quote
        case task(marker: NSRange, done: Bool)
        case bullet(marker: NSRange)
        case ordered(marker: NSRange)
    }

    /// Spans inside `range` (widened to whole lines), skipping anything that
    /// touches `codeRanges` (sorted, from `codeBlockRanges`). Spans are in
    /// application order: a later span's attributes win over an earlier one's.
    public static func spans(in ns: NSString, range: NSRange, codeRanges: [NSRange]) -> [MarkdownHighlightSpan] {
        let full = NSRange(location: 0, length: ns.length)
        let clipped = NSIntersectionRange(range, full)
        guard ns.length > 0, clipped.location < ns.length || clipped.length > 0 else { return [] }
        let scan = ns.lineRange(for: clipped)
        let text = ns as String
        var out: [MarkdownHighlightSpan] = []
        func add(_ r: NSRange, _ kind: MarkdownHighlightKind) {
            guard r.location != NSNotFound, r.length > 0, NSMaxRange(r) <= ns.length,
                  !MarkdownLogic.intersectsAny(r, sortedRanges: codeRanges) else { return }
            out.append(MarkdownHighlightSpan(range: r, kind: kind))
        }

        // Classify each line once.
        var lines: [(content: NSRange, block: LineBlock)] = []
        var cursor = scan.location
        while cursor < NSMaxRange(scan) {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: cursor, length: 0))
            let content = NSRange(location: start, length: contentsEnd - start)
            if let block = classify(ns, text: text, line: content) { lines.append((content, block)) }
            guard end > cursor else { break }
            cursor = end
        }

        // 1. Headings: size by level, then the marker colour.
        for (content, block) in lines {
            if case let .heading(level, marker) = block {
                add(content, .heading(level: level))
                add(marker, .headingMarker)
            }
        }
        // 2. Emphasis and inline code.
        func inline(_ regex: NSRegularExpression?, _ kind: MarkdownHighlightKind) {
            regex?.enumerateMatches(in: text, range: scan) { m, _, _ in if let m { add(m.range, kind) } }
        }
        inline(boldRegex, .bold)
        inline(italicStarRegex, .italic)
        inline(italicUnderscoreRegex, .italic)
        inline(strikeRegex, .strikethrough)
        MarkdownLogic.inlineCodeSpans(in: text, range: scan).forEach { add($0, .inlineCode) }
        // 3. Structure.
        for (content, block) in lines {
            switch block {
            case .heading: break
            case let .bullet(marker), let .ordered(marker): add(marker, .listMarker)
            case let .task(marker, done):
                add(marker, .listMarker)
                if done { add(content, .completedTask) }
                add(marker, .taskMarker)
            case .quote: add(content, .quote)
            case .rule: add(content, .rule)
            }
        }
        // 4. Links, wiki links and tags.
        inline(linkRegex, .link)
        for link in MarkdownLogic.wikiLinks(in: text, within: scan, codeRanges: codeRanges) { add(link.range, .wikiLink) }
        inline(tagRegex, .tag)
        return out
    }

    /// The block kind `parseBlocks` would give this line (code and tables
    /// aside), with the marker range the editor colours.
    private static func classify(_ ns: NSString, text: String, line: NSRange) -> LineBlock? {
        // Cheap prefilter: block syntax starts with one of these after the indent.
        var i = line.location
        let end = NSMaxRange(line)
        while i < end, ns.character(at: i) == 32 || ns.character(at: i) == 9 { i += 1 }
        guard i < end else { return nil }
        let first = ns.character(at: i)
        let isDigit = first >= 48 && first <= 57
        guard first == 35 || first == 45 || first == 42 || first == 43 || first == 95 || first == 62 || isDigit else {
            return nil   // # - * + _ > digit
        }
        if first == 45 || first == 42 || first == 95, MarkdownLogic.isRuleLine(ns.substring(with: line)) { return .rule }
        func match(_ regex: NSRegularExpression) -> NSTextCheckingResult? {
            regex.firstMatch(in: text, range: line)
        }
        if first == 35, let m = match(MarkdownLogic.LineClassifier.heading) {
            let hashes = m.range(at: 1)
            return .heading(level: hashes.length, marker: NSRange(location: hashes.location, length: hashes.length + 1))
        }
        if first == 62 { return match(MarkdownLogic.LineClassifier.quotePrefix) != nil ? .quote : nil }
        if let m = match(MarkdownLogic.LineClassifier.task) {
            let mark = m.range(at: 3)
            let done = ns.character(at: mark.location) != 32
            return .task(marker: NSRange(location: line.location, length: NSMaxRange(mark) + 1 - line.location), done: done)
        }
        if let m = match(MarkdownLogic.LineClassifier.bullet) {
            let bullet = m.range(at: 2)
            return .bullet(marker: NSRange(location: line.location, length: NSMaxRange(bullet) + 1 - line.location))
        }
        if isDigit, let m = match(MarkdownLogic.LineClassifier.ordered) {
            let delim = m.range(at: 3)
            var stop = NSMaxRange(delim)
            if stop < end, ns.character(at: stop) == 32 || ns.character(at: stop) == 9 { stop += 1 }
            return .ordered(marker: NSRange(location: line.location, length: stop - line.location))
        }
        return nil
    }
}
