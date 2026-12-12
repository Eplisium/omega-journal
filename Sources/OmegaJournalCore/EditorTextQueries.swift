import Foundation

// MARK: - Editor queries over the text view's live string
//
// The NSTextView coordinator reads its text through `textStorage.mutableString`
// (no copy). Bridging that mutable string to a Swift `String` copies the whole
// document, so the per-keystroke queries also take an `NSString`. UTF-16
// semantics are identical to the `String` versions (they bridge with
// `text as NSString` and run the same steps); `EditorTextQueryAgreementTests`
// pins that. The String versions live in SlashCommands.swift / WritingFocus.swift.

extension SlashCommands {
    /// `context(in:caret:codeRanges:)` over an NSString. `codeRanges` must be the
    /// fenced-code ranges of `ns` (the coordinator's last highlight pass has them).
    public static func context(in ns: NSString, caret: Int, codeRanges: [NSRange]) -> SlashContext? {
        guard caret >= 1, caret <= ns.length else { return nil }
        let lineStart = ns.lineRange(for: NSRange(location: caret - 1, length: 0)).location
        var i = caret - 1
        while i >= lineStart {
            let c = ns.character(at: i)
            if c == 47 { // "/"
                if i > lineStart {
                    let prev = ns.character(at: i - 1)
                    guard let scalar = UnicodeScalar(prev), CharacterSet.whitespaces.contains(scalar) else { return nil }
                }
                let len = caret - i
                guard len - 1 <= maxQueryLength else { return nil }
                if MarkdownLogic.intersectsAny(NSRange(location: i, length: 0), sortedRanges: codeRanges) { return nil }
                return SlashContext(range: NSRange(location: i, length: len),
                                    query: ns.substring(with: NSRange(location: i + 1, length: len - 1)))
            }
            if let scalar = UnicodeScalar(c), CharacterSet.whitespacesAndNewlines.contains(scalar) { return nil }
            i -= 1
        }
        return nil
    }
}

extension WritingFocusLogic {
    /// `paragraphRange(in:caret:)` over an NSString.
    public static func paragraphRange(in ns: NSString, caret: Int) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let c = min(max(caret, 0), ns.length)
        // A caret at the very end sits on the last line.
        let probe = (c == ns.length && c > 0) ? c - 1 : c
        let line = ns.lineRange(for: NSRange(location: probe, length: 0))
        func isBlank(_ r: NSRange) -> Bool {
            ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if isBlank(line) { return line }
        var start = line.location
        while start > 0 {
            let prev = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            if isBlank(prev) { break }
            start = prev.location
        }
        var end = NSMaxRange(line)
        while end < ns.length {
            let next = ns.lineRange(for: NSRange(location: end, length: 0))
            if isBlank(next) { break }
            end = NSMaxRange(next)
        }
        return NSRange(location: start, length: end - start)
    }
}
