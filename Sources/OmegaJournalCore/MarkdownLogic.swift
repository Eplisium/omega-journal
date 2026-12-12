import Foundation

// MARK: - Markdown logic (pure, unit-testable)
//
// Parsing and list-editing rules used by the editor and renderer. No AppKit,
// no SwiftUI. All offsets are UTF-16 (NSString) offsets so they can be handed
// straight to NSTextView.

// MARK: Block model

public struct MarkdownBlockItem: Equatable, Sendable {
    public enum Alignment: Equatable, Sendable { case leading, center, trailing }

    public enum Block: Equatable, Sendable {
        case blank
        case heading(level: Int, text: String)
        case paragraph(text: String)
        case quote(depth: Int, text: String)
        case bullet(level: Int, text: String)
        case ordered(level: Int, number: String, delimiter: String, text: String)
        case task(level: Int, done: Bool, text: String)
        case codeFence(language: String, lines: [String])
        case rule
        case table(header: [String], alignments: [Alignment], rows: [[String]])
    }

    /// Zero-based index of the first source line of this block.
    public let line: Int
    public let block: Block

    public init(line: Int, block: Block) {
        self.line = line
        self.block = block
    }
}

public struct MarkdownListContext: Equatable, Sendable {
    /// Text to insert after the newline when Return is pressed at end of item.
    public let nextPrefix: String
    /// UTF-16 length of the marker (quote prefix + indent + bullet/number/checkbox).
    public let markerLength: Int
    /// True when the item has no content after its marker.
    public let isEmptyItem: Bool
    /// What an empty item's line becomes when Return is pressed on it (outdent or clear).
    public let exitLine: String
    /// For ordered lists: the number of the current item.
    public let orderedNumber: Int?
}

public enum MarkdownLogic {

    // MARK: Regex helpers
    //
    // The line classifiers are internal: `MarkdownHighlight` (the editor's
    // source colouring) uses the same ones as `parseBlocks`.

    private static let quotePrefixRegex = try! NSRegularExpression(pattern: #"^(?:[ \t]*>[ \t]?)+"#)
    private static let taskRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]) \[([ xX])\](?: (.*))?$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+])[ \t]+(.*)$"#)
    private static let bulletMarkerOnlyRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+])[ \t]*$"#)
    private static let orderedRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(\d{1,9})([.)])(?:[ \t]+(.*))?$"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$"#)
    private static let tableSeparatorRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$"#)

    /// The line classifiers, for `MarkdownHighlight`.
    enum LineClassifier {
        static var quotePrefix: NSRegularExpression { MarkdownLogic.quotePrefixRegex }
        static var task: NSRegularExpression { MarkdownLogic.taskRegex }
        static var bullet: NSRegularExpression { MarkdownLogic.bulletRegex }
        static var ordered: NSRegularExpression { MarkdownLogic.orderedRegex }
        static var heading: NSRegularExpression { MarkdownLogic.headingRegex }
    }

    private static func groups(_ regex: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    private static func utf16Length(_ s: String) -> Int { (s as NSString).length }

    /// Indent width in columns (tab = 4).
    public static func indentWidth(_ s: String) -> Int {
        var w = 0
        for c in s { if c == "\t" { w += 4 } else if c == " " { w += 1 } else { break } }
        return w
    }

    // MARK: List continuation

    public static func listContext(forLine line: String) -> MarkdownListContext? {
        var quote = ""
        var rest = line
        if let g = groups(quotePrefixRegex, line), let q = g[0] {
            quote = q
            rest = (line as NSString).substring(from: (q as NSString).length)
        }
        let quoteLen = utf16Length(quote)
        let quoteDepth = quote.filter { $0 == ">" }.count
        let quoteExit = quoteDepth > 1 ? String(repeating: "> ", count: quoteDepth - 1) : ""

        // Task list: `- [ ] text`
        if let g = groups(taskRegex, rest), let indent = g[1], let bullet = g[2] {
            let text = g[4] ?? ""
            let marker = "\(indent)\(bullet) [ ] "
            let markerLen = quoteLen + utf16Length(indent) + utf16Length("\(bullet) [\(g[3] ?? " ")] ")
            return MarkdownListContext(
                nextPrefix: quote + marker,
                markerLength: markerLen,
                isEmptyItem: text.trimmingCharacters(in: .whitespaces).isEmpty,
                exitLine: exitLine(quote: quote, quoteExit: quoteExit, indent: indent, marker: "\(bullet) [ ] "),
                orderedNumber: nil)
        }
        // Bullet: keeps the user's marker (-, * or +).
        if let g = groups(bulletRegex, rest), let indent = g[1], let bullet = g[2] {
            let text = g[3] ?? ""
            let markerLen = quoteLen + utf16Length(rest) - utf16Length(text)
            return MarkdownListContext(
                nextPrefix: quote + indent + bullet + " ",
                markerLength: markerLen,
                isEmptyItem: text.trimmingCharacters(in: .whitespaces).isEmpty,
                exitLine: exitLine(quote: quote, quoteExit: quoteExit, indent: indent, marker: bullet + " "),
                orderedNumber: nil)
        }
        if let g = groups(bulletMarkerOnlyRegex, rest), let indent = g[1], let bullet = g[2] {
            // "- " typed then trailing space trimmed away by the user.
            return MarkdownListContext(
                nextPrefix: quote + indent + bullet + " ",
                markerLength: quoteLen + utf16Length(rest),
                isEmptyItem: true,
                exitLine: exitLine(quote: quote, quoteExit: quoteExit, indent: indent, marker: bullet + " "),
                orderedNumber: nil)
        }
        // Ordered: `1.` or `1)`.
        if let g = groups(orderedRegex, rest), let indent = g[1], let digits = g[2], let delim = g[3] {
            let text = g[4] ?? ""
            let n = Int(digits) ?? 1
            let markerLen = quoteLen + utf16Length(rest) - utf16Length(text)
            return MarkdownListContext(
                nextPrefix: quote + indent + "\(n + 1)\(delim) ",
                markerLength: markerLen,
                isEmptyItem: text.trimmingCharacters(in: .whitespaces).isEmpty,
                exitLine: exitLine(quote: quote, quoteExit: quoteExit, indent: indent, marker: "\(digits)\(delim) "),
                orderedNumber: n)
        }
        // Bare (possibly nested) blockquote.
        if !quote.isEmpty {
            let normalized = quote.hasSuffix(" ") ? quote : quote + " "
            return MarkdownListContext(
                nextPrefix: normalized,
                markerLength: quoteLen,
                isEmptyItem: rest.trimmingCharacters(in: .whitespaces).isEmpty,
                exitLine: quoteExit,
                orderedNumber: nil)
        }
        return nil
    }

    private static func exitLine(quote: String, quoteExit: String, indent: String, marker: String) -> String {
        if !indent.isEmpty {
            return quote + outdent(indent) + marker
        }
        return quote.isEmpty ? "" : quoteExit
    }

    // MARK: Indent / outdent

    /// Adds one indent level (two spaces). Empty lines are left alone.
    public static func indentLine(_ line: String) -> String {
        line.isEmpty ? line : "  " + line
    }

    /// Removes one indent level: a tab, or up to two spaces.
    public static func outdent(_ s: String) -> String {
        if s.hasPrefix("\t") { return String(s.dropFirst()) }
        if s.hasPrefix("  ") { return String(s.dropFirst(2)) }
        if s.hasPrefix(" ") { return String(s.dropFirst()) }
        return s
    }

    /// Indents/outdents every line of a block (which may end with a newline).
    /// A blank CRLF line (`"\r"` once split) is left alone like a blank LF line.
    public static func shiftBlock(_ block: String, outdenting: Bool) -> String {
        let (lines, trailing) = splitBlockLines(block)
        let shifted = lines.map { line in
            outdenting ? outdent(line) : (line == "\r" ? line : indentLine(line))
        }
        return shifted.joined(separator: "\n") + (trailing > 0 ? "\n" : "")
    }

    /// Splits a block taken from `NSString.lineRange(for:)` into its lines
    /// (split on `"\n"`, so a CRLF line keeps its `"\r"`) without the phantom
    /// empty line after a trailing break, plus that break's UTF-16 length
    /// (`"\r\n"` = 2, `"\n"` = 1, none = 0). Use this instead of
    /// `hasSuffix("\n")`: `"\r\n"` is ONE Swift Character, so the Character
    /// check misses CRLF endings and the next line gets swallowed.
    public static func splitBlockLines(_ block: String) -> (lines: [String], trailingBreakLength: Int) {
        var lines = block.components(separatedBy: "\n")
        guard block.utf16.last == 10 else { return (lines, 0) }
        lines.removeLast()
        let units = Array(block.utf16.suffix(2))
        return (lines, units.count == 2 && units[0] == 13 ? 2 : 1)
    }

    public static func isListLine(_ line: String) -> Bool {
        guard let ctx = listContext(forLine: line) else { return false }
        // Pure blockquote lines aren't list items.
        return ctx.orderedNumber != nil || groups(bulletRegex, stripQuote(line)) != nil
            || groups(bulletMarkerOnlyRegex, stripQuote(line)) != nil
            || groups(taskRegex, stripQuote(line)) != nil
    }

    private static func stripQuote(_ line: String) -> String {
        if let g = groups(quotePrefixRegex, line), let q = g[0] {
            return (line as NSString).substring(from: (q as NSString).length)
        }
        return line
    }

    // MARK: Ordered renumbering

    /// After inserting/removing an ordered item at `lineIndex`, computes the edit
    /// that renumbers the following sibling items. Returns nil when nothing changes.
    public static func renumberEdit(in text: String, fromLine lineIndex: Int) -> (range: NSRange, replacement: String)? {
        let lines = text.components(separatedBy: "\n")
        guard lineIndex >= 0, lineIndex < lines.count,
              let g = groups(orderedRegex, splitCR(lines[lineIndex]).0),
              let indent = g[1], let digits = g[2], let delim = g[3],
              var expected = Int(digits) else { return nil }
        expected += 1
        let baseWidth = indentWidth(indent)

        var newLines = lines
        var first: Int?
        var last = lineIndex
        var j = lineIndex + 1
        while j < lines.count {
            let (l, eol) = splitCR(lines[j])
            if l.trimmingCharacters(in: .whitespaces).isEmpty { break }
            let w = indentWidth(l)
            if w > baseWidth { j += 1; continue }           // nested content
            guard w == baseWidth, let og = groups(orderedRegex, l),
                  let ind = og[1], let d = og[3], d == delim else { break }
            let body = og[4]
            let rebuilt = "\(ind)\(expected)\(d)" + (body.map { " " + $0 } ?? "") + eol
            if rebuilt != lines[j] {
                newLines[j] = rebuilt
                if first == nil { first = j }
                last = j
            }
            expected += 1
            j += 1
        }
        guard let f = first else { return nil }
        var offset = 0
        for i in 0..<f { offset += utf16Length(lines[i]) + 1 }
        let span = lines[f...last]
        let oldLen = span.reduce(0) { $0 + utf16Length($1) } + (last - f)
        let replacement = newLines[f...last].joined(separator: "\n")
        return (NSRange(location: offset, length: oldLen), replacement)
    }

    /// Zero-based line index containing a UTF-16 offset.
    public static func lineIndex(ofUTF16Offset offset: Int, in text: String) -> Int {
        var n = 0
        var i = 0
        for u in text.utf16 {
            if i >= offset { break }
            if u == 10 { n += 1 }
            i += 1
        }
        return n
    }

    // MARK: Task toggling

    /// Toggles `- [ ]` ↔ `- [x]` on a line. Returns nil when the line is not a task.
    public static func toggledTask(_ line: String) -> String? {
        let (core, eol) = splitCR(line)
        guard let g = groups(taskRegex, core), let indent = g[1], let bullet = g[2], let mark = g[3] else { return nil }
        let done = mark == "x" || mark == "X"
        let text = g[4].map { " " + $0 } ?? ""
        return "\(indent)\(bullet) [\(done ? " " : "x")]\(text)" + eol
    }

    /// Splits a trailing `\r` (CRLF line from a `\n` split) off so rewrites can preserve it.
    private static func splitCR(_ line: String) -> (String, String) {
        line.hasSuffix("\r") ? (String(line.dropLast()), "\r") : (line, "")
    }

    /// Cycles a line for the editor's checkbox command:
    /// task → toggled, bullet → task, plain text → task.
    public static func cycledTaskLine(_ line: String) -> String {
        if let t = toggledTask(line) { return t }
        let (core, eol) = splitCR(line)
        if let g = groups(bulletRegex, core), let indent = g[1], let bullet = g[2] {
            return "\(indent)\(bullet) [ ] \(g[3] ?? "")" + eol
        }
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        return "\(indent)- [ ] " + String(line.dropFirst(indent.count))
    }

    /// Toggles the task on `lineIndex` of `body`; nil if that line isn't a task
    /// (or is inside a fenced code block).
    public static func togglingTask(inBody body: String, lineIndex: Int) -> String? {
        var lines = body.components(separatedBy: "\n")
        guard lineIndex >= 0, lineIndex < lines.count else { return nil }
        let blocks = parseBlocks(body)
        guard blocks.contains(where: { $0.line == lineIndex && { if case .task = $0.block { return true }; return false }($0) }),
              let toggled = toggledTask(lines[lineIndex]) else { return nil }
        lines[lineIndex] = toggled
        return lines.joined(separator: "\n")
    }

    public static let taskURLScheme = "omega-task"

    public static func taskURL(line: Int) -> URL? { URL(string: "\(taskURLScheme)://toggle/\(line)") }

    public static func taskLine(from url: URL) -> Int? {
        guard url.scheme == taskURLScheme, let n = Int(url.lastPathComponent) else { return nil }
        return n
    }

    // MARK: Counting

    /// Fast whitespace-delimited word count over UTF-16 units.
    public static func wordCount(_ s: String) -> Int {
        var count = 0
        var inWord = false
        for u in s.utf16 {
            let ws = u == 32 || (u >= 9 && u <= 13) || u == 0x85 || u == 0xA0
                || u == 0x1680 || (u >= 0x2000 && u <= 0x200A) || u == 0x2028 || u == 0x2029
                || u == 0x202F || u == 0x205F || u == 0x3000
            if ws { inWord = false } else if !inWord { inWord = true; count += 1 }
        }
        return count
    }

    // MARK: Code fences

    private static func fenceMarker(_ rawLine: String) -> (char: Character, count: Int, info: String)? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine   // CRLF text
        let t = line.drop { $0 == " " }
        guard line.count - t.count <= 3, let c = t.first, c == "`" || c == "~" else { return nil }
        let run = t.prefix { $0 == c }
        guard run.count >= 3 else { return nil }
        let info = String(t.dropFirst(run.count)).trimmingCharacters(in: .whitespaces)
        if c == "`" && info.contains("`") { return nil }
        return (c, run.count, info)
    }

    /// UTF-16 ranges (whole lines, including the fences) of fenced code blocks.
    /// An unterminated fence runs to the end of the text.
    public static func codeBlockRanges(in text: String) -> [NSRange] {
        var ranges: [NSRange] = []
        var offset = 0
        var open: (char: Character, count: Int, start: Int)?
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let len = utf16Length(line)
            let hasNewline = i < lines.count - 1
            let lineEnd = offset + len + (hasNewline ? 1 : 0)
            if let o = open {
                if let f = fenceMarker(line), f.char == o.char, f.count >= o.count, f.info.isEmpty {
                    ranges.append(NSRange(location: o.start, length: lineEnd - o.start))
                    open = nil
                }
            } else if let f = fenceMarker(line) {
                open = (f.char, f.count, offset)
            }
            offset = lineEnd
        }
        if let o = open { ranges.append(NSRange(location: o.start, length: offset - o.start)) }
        return ranges
    }

    // MARK: Block parser

    public static func parseBlocks(_ markdown: String) -> [MarkdownBlockItem] {
        let lines = markdown.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var out: [MarkdownBlockItem] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { out.append(.init(line: i, block: .blank)); i += 1; continue }

            if let f = fenceMarker(line) {
                var body: [String] = []
                var j = i + 1
                while j < lines.count {
                    if let c = fenceMarker(lines[j]), c.char == f.char, c.count >= f.count, c.info.isEmpty { break }
                    body.append(lines[j]); j += 1
                }
                out.append(.init(line: i, block: .codeFence(language: f.info, lines: body)))
                i = j + 1
                continue
            }

            // Table: header row with a pipe followed by a separator row.
            if line.contains("|"), i + 1 < lines.count,
               lines[i + 1].contains("-"),
               groups(tableSeparatorRegex, lines[i + 1]) != nil {
                let header = splitTableRow(line)
                let seps = splitTableRow(lines[i + 1])
                if !header.isEmpty, seps.count == header.count {
                    let aligns: [MarkdownBlockItem.Alignment] = seps.map {
                        let l = $0.hasPrefix(":"), r = $0.hasSuffix(":")
                        return l && r ? .center : (r ? .trailing : .leading)
                    }
                    var rows: [[String]] = []
                    var j = i + 2
                    while j < lines.count, lines[j].contains("|"),
                          !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                        var cells = splitTableRow(lines[j])
                        if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                        rows.append(Array(cells.prefix(header.count)))
                        j += 1
                    }
                    out.append(.init(line: i, block: .table(header: header, alignments: aligns, rows: rows)))
                    i = j
                    continue
                }
            }

            // Horizontal rule (checked before lists so `* * *` / `- - -` are rules).
            if isRuleLine(line) {
                out.append(.init(line: i, block: .rule)); i += 1; continue
            }

            if let g = groups(headingRegex, line), let hashes = g[1] {
                out.append(.init(line: i, block: .heading(level: hashes.count, text: g[2] ?? ""))); i += 1; continue
            }

            if let g = groups(quotePrefixRegex, line), let q = g[0] {
                let depth = q.filter { $0 == ">" }.count
                let text = (line as NSString).substring(from: (q as NSString).length)
                out.append(.init(line: i, block: .quote(depth: depth, text: text))); i += 1; continue
            }

            if let g = groups(taskRegex, line), let indent = g[1] {
                out.append(.init(line: i, block: .task(level: indentWidth(indent) / 2,
                                                       done: g[3] != " ", text: g[4] ?? "")))
                i += 1; continue
            }
            if let g = groups(bulletRegex, line), let indent = g[1] {
                out.append(.init(line: i, block: .bullet(level: indentWidth(indent) / 2, text: g[3] ?? ""))); i += 1; continue
            }
            if let g = groups(orderedRegex, line), let indent = g[1], let n = g[2], let d = g[3] {
                out.append(.init(line: i, block: .ordered(level: indentWidth(indent) / 2, number: n, delimiter: d, text: g[4] ?? "")))
                i += 1; continue
            }

            out.append(.init(line: i, block: .paragraph(text: line))); i += 1
        }
        return out
    }

    /// `---`, `* * *`, `___`: three or more of one of `-*_`, spaces allowed between.
    static func isRuleLine(_ line: String) -> Bool {
        let compact = line.trimmingCharacters(in: .whitespaces).filter { $0 != " " }
        guard compact.count >= 3, let c = compact.first, "-*_".contains(c) else { return false }
        return compact.allSatisfy { $0 == c }
    }

    public static func splitTableRow(_ row: String) -> [String] {
        var t = row.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var cur = ""
        var i = t.startIndex
        while i < t.endIndex {
            let ch = t[i]
            let next = t.index(after: i)
            // Only `\|` is an escape (a literal pipe); other backslashes are kept (paths, etc.).
            if ch == "\\", next < t.endIndex, t[next] == "|" { cur.append("|"); i = t.index(after: next); continue }
            if ch == "|" { cells.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; i = next; continue }
            cur.append(ch)
            i = next
        }
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        return cells
    }

    // MARK: Links

    /// Returns a URL only for web/mail links that look valid; nil otherwise.
    public static func safeLinkURL(_ string: String) -> URL? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return nil }
            return url
        case "mailto":
            return url.path.contains("@") || !(url.absoluteString.dropFirst(7)).isEmpty ? url : nil
        default:
            return nil
        }
    }

    // MARK: Contrast

    /// True when dark text reads better on the given sRGB background (0…1 components).
    public static func prefersDarkText(onRed r: Double, green g: Double, blue b: Double) -> Bool {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        // Contrast vs white = 1.05/(lum+0.05); vs black = (lum+0.05)/0.05
        return (lum + 0.05) / 0.05 > 1.05 / (lum + 0.05)
    }
}

// MARK: - Typing helpers (auto-pairing, URL paste)

public struct MarkdownTypingEdit: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange
}

extension MarkdownLogic {
    private static let pairs: [Character: Character] = [
        "`": "`", "*": "*", "_": "_", "~": "~", "(": ")", "[": "]", "\"": "\"",
    ]
    private static let closers: Set<Character> = [")", "]", "`", "\""]

    /// Pasting an http(s)/mailto URL over a single-line selection makes `[selection](url)`.
    public static func pasteLink(selected: String, pasted: String) -> String? {
        let url = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty, !selected.contains("\n"), !url.contains(where: { $0.isWhitespace }),
              safeLinkURL(url) != nil, safeLinkURL(selected) == nil else { return nil }
        return "[\(selected)](\(url))"
    }

    /// Edit to perform when `typed` is entered at `selection`, or nil to let it type normally.
    /// - Selection + opener wraps the selection and keeps it selected.
    /// - Empty selection: `` ` ``, `(`, `[` insert a pair when the next character is blank/closer
    ///   (never after a backtick, so ``` fences still work); typing a closer skips over it.
    public static func autoPairEdit(typed: Character, in text: String, selection: NSRange) -> MarkdownTypingEdit? {
        autoPairEdit(typed: typed, in: text as NSString, selection: selection)
    }

    /// `autoPairEdit(typed:in:selection:)` over the text view's live string (no copy).
    public static func autoPairEdit(typed: Character, in ns: NSString, selection: NSRange) -> MarkdownTypingEdit? {
        guard selection.location != NSNotFound, NSMaxRange(selection) <= ns.length else { return nil }

        if selection.length > 0 {
            guard let close = pairs[typed] else { return nil }
            let inner = ns.substring(with: selection)
            if inner.contains("\n") && typed != "`" && typed != "*" && typed != "_" && typed != "~" { return nil }
            return MarkdownTypingEdit(range: selection, replacement: "\(typed)\(inner)\(close)",
                                      selection: NSRange(location: selection.location + 1, length: selection.length))
        }

        let loc = selection.location
        // Whole composed characters on each side of the caret: a lone UTF-16
        // unit of an emoji/astral character is not a UnicodeScalar, and the old
        // `?? " "` fallback made every emoji read as whitespace.
        let next: Character? = loc < ns.length ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: loc)).first : nil
        let prev: Character? = loc > 0 ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: loc - 1)).last : nil

        if closers.contains(typed), next == typed {
            return MarkdownTypingEdit(range: NSRange(location: loc, length: 0), replacement: "",
                                      selection: NSRange(location: loc + 1, length: 0))
        }
        guard typed == "`" || typed == "(" || typed == "[", let close = pairs[typed] else { return nil }
        if typed == "`" && prev == "`" { return nil }
        if let n = next, !(n.isWhitespace || closers.contains(n)) { return nil }
        return MarkdownTypingEdit(range: NSRange(location: loc, length: 0), replacement: "\(typed)\(close)",
                                  selection: NSRange(location: loc + 1, length: 0))
    }
}

// MARK: - Inline style toggles (bold / italic / code / strikethrough)

extension MarkdownLogic {
    private static let starUnit: UInt16 = 42   // "*"

    /// The edit for an inline style command (`open`/`close` = `**`, `*`,
    /// `` ` `` or `~~`) on `selection`, as UTF-16 offsets.
    /// - Markers count whether they sit inside the selection (`**word**`
    ///   selected) or just outside it (a double-clicked `word` in `**word**`):
    ///   a present style is removed, an absent one is added.
    /// - Bold and italic share `*`, so a star run is read by its length:
    ///   two or more stars carry bold, an odd count carries italic (`***` is
    ///   both). ⌘I on `**word**` gives `***word***`, not plain `*word*`.
    /// - Removing markers that were outside the selection keeps the text
    ///   selected; otherwise the whole result is selected, and an empty
    ///   selection puts the caret between the markers.
    public static func inlineWrapEdit(open: String, close: String, in text: String, selection: NSRange) -> MarkdownTypingEdit {
        let ns = text as NSString
        if open == close, !open.isEmpty, open.utf16.allSatisfy({ $0 == starUnit }) {
            return starWrapEdit(markerLength: open.utf16.count, in: ns, selection: selection)
        }
        let selected = ns.substring(with: selection)
        let o = (open as NSString).length, c = (close as NSString).length, n = selection.length
        // Markers inside the selection: unwrap.
        if selected.hasPrefix(open), selected.hasSuffix(close), n >= o + c {
            let inner = (selected as NSString).substring(with: NSRange(location: o, length: n - o - c))
            return MarkdownTypingEdit(range: selection, replacement: inner,
                                      selection: NSRange(location: selection.location, length: (inner as NSString).length))
        }
        // Markers just outside the selection: remove them.
        if selection.location >= o, NSMaxRange(selection) + c <= ns.length,
           ns.substring(with: NSRange(location: selection.location - o, length: o)) == open,
           ns.substring(with: NSRange(location: NSMaxRange(selection), length: c)) == close {
            return MarkdownTypingEdit(range: NSRange(location: selection.location - o, length: o + n + c), replacement: selected,
                                      selection: NSRange(location: selection.location - o, length: n))
        }
        let wrapped = open + selected + close
        return MarkdownTypingEdit(range: selection, replacement: wrapped, selection: n == 0
            ? NSRange(location: selection.location + o, length: 0)
            : NSRange(location: selection.location, length: (wrapped as NSString).length))
    }

    /// `*`/`**` toggle over the whole star runs at both edges of the selection
    /// (inside and immediately outside it). Stars in a run are interchangeable,
    /// so the run is rebuilt with `markerLength` stars more or fewer per side.
    private static func starWrapEdit(markerLength m: Int, in ns: NSString, selection: NSRange) -> MarkdownTypingEdit {
        let selected = ns.substring(with: selection) as NSString
        let n = selected.length
        var lead = 0
        while lead < n, selected.character(at: lead) == starUnit { lead += 1 }
        var trail = 0
        if lead == n {
            // Only stars selected (or nothing): split the run between the sides.
            lead = n / 2
            trail = n - lead
        } else {
            while selected.character(at: n - 1 - trail) == starUnit { trail += 1 }
        }
        var before = 0
        while selection.location - before > 0, ns.character(at: selection.location - before - 1) == starUnit { before += 1 }
        var after = 0
        while NSMaxRange(selection) + after < ns.length, ns.character(at: NSMaxRange(selection) + after) == starUnit { after += 1 }

        let left = before + lead, right = trail + after
        let run = min(left, right)
        let present = m >= 2 ? run >= 2 : run % 2 == 1
        let newLeft = present ? left - m : left + m
        let newRight = present ? right - m : right + m
        let core = selected.substring(with: NSRange(location: lead, length: n - lead - trail))
        let range = NSRange(location: selection.location - before, length: before + n + after)
        let replacement = String(repeating: "*", count: newLeft) + core + String(repeating: "*", count: newRight)
        let newSelection: NSRange
        if n == 0 {
            newSelection = NSRange(location: range.location + newLeft, length: 0)
        } else if lead == 0 && trail == 0 && (before > 0 || after > 0) {
            newSelection = NSRange(location: range.location + newLeft, length: (core as NSString).length)
        } else {
            newSelection = NSRange(location: range.location, length: (replacement as NSString).length)
        }
        return MarkdownTypingEdit(range: range, replacement: replacement, selection: newSelection)
    }
}
