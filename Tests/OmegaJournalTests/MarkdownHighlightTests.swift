import Foundation
import Testing
@testable import OmegaJournalCore

@Suite("Markdown highlight grammar")
nonisolated struct MarkdownHighlightTests {
    private func spans(_ s: String) -> [MarkdownHighlightSpan] {
        let ns = s as NSString
        return MarkdownHighlight.spans(in: ns, range: NSRange(location: 0, length: ns.length),
                                       codeRanges: MarkdownLogic.codeBlockRanges(in: s))
    }

    private func text(_ s: String, _ r: NSRange) -> String { (s as NSString).substring(with: r) }

    private func kinds(_ s: String, _ kind: MarkdownHighlightKind) -> [String] {
        spans(s).filter { $0.kind == kind }.map { text(s, $0.range) }
    }

    @Test("headings 1 through 6 are sized; the marker includes one space")
    func headingLevels() {
        for level in 1...6 {
            let s = String(repeating: "#", count: level) + " Title"
            let all = spans(s)
            #expect(all.first?.kind == .heading(level: level))
            #expect(all.first.map { text(s, $0.range) } == s)
            #expect(kinds(s, .headingMarker) == [String(repeating: "#", count: level) + " "])
        }
        #expect(spans("####### seven").isEmpty)
        #expect(spans("#nospace").allSatisfy { $0.kind == .tag })
    }

    @Test("a task is a task exactly when parseBlocks says so")
    func taskAlignment() {
        let done = "- [x] done"
        #expect(kinds(done, .taskMarker) == ["- [x]"])
        #expect(kinds(done, .completedTask) == [done])
        #expect(kinds("  * [ ] open", .taskMarker) == ["  * [ ]"])
        #expect(kinds("  * [ ] open", .completedTask).isEmpty)
        // No space after `]`: the reader renders a bullet, so does the editor now.
        #expect(kinds("- [x]done", .taskMarker).isEmpty)
        #expect(kinds("- [x]done", .listMarker) == ["- "])
    }

    @Test("lists, quotes and rules")
    func structure() {
        #expect(kinds("- item", .listMarker) == ["- "])
        #expect(kinds("\t+ item", .listMarker) == ["\t+ "])
        #expect(kinds("12) item", .listMarker) == ["12) "])
        #expect(kinds("> > quoted *x*", .quote) == ["> > quoted *x*"])
        #expect(kinds("* * *", .rule) == ["* * *"])
        #expect(kinds("* * *", .listMarker).isEmpty, "a rule is not also a bullet")
        #expect(kinds("___", .rule) == ["___"])
    }

    @Test("inline kinds, wiki links and tags; nothing inside code")
    func inlineKinds() {
        let s = "**b** *i* _u_ ~~s~~ `c` [l](https://x.y/a_(b)) [[Wiki|w]] #tag \\[[NotWiki]]"
        #expect(kinds(s, .bold) == ["**b**"])
        #expect(kinds(s, .italic) == ["*i*", "_u_"])
        #expect(kinds(s, .strikethrough) == ["~~s~~"])
        #expect(kinds(s, .inlineCode) == ["`c`"])
        #expect(kinds(s, .link) == ["[l](https://x.y/a_(b))"])
        #expect(kinds(s, .wikiLink) == ["[[Wiki|w]]"])
        #expect(kinds(s, .tag) == ["#tag"])
        let code = "```\n# not a heading **x** [[W]]\n```\n`[[Also]]` [[Yes]]"
        let all = spans(code)
        #expect(all.map(\.kind) == [.inlineCode, .wikiLink])
        #expect(kinds(code, .wikiLink) == ["[[Yes]]"])
    }

    @Test("ranges are UTF-16 and CRLF lines exclude the terminator")
    func utf16AndCRLF() {
        let s = "😀 text\r\n## Head 🎉\r\n- [x] ✅ done\r\n"
        #expect(kinds(s, .heading(level: 2)) == ["## Head 🎉"])
        #expect(kinds(s, .completedTask) == ["- [x] ✅ done"])
    }

    @Test("a partial range is widened to whole lines")
    func partialRange() {
        let s = "# One\nplain **bold** text\n## Two"
        let ns = s as NSString
        let mid = ns.range(of: "bold")
        let got = MarkdownHighlight.spans(in: ns, range: NSRange(location: mid.location, length: 1), codeRanges: [])
        #expect(got.map { text(s, $0.range) } == ["**bold**"])
    }

    nonisolated static let corpus = """
    # H1
    ###### H6
    plain paragraph with #tag
    - bullet
      - nested bullet
    * [ ] open task
    - [X] done task
    - [x]notatask
    1. first
    2) second
    > quote
    >> deeper
    ---
    - - -
    *  *  *
    ```swift
    # inside code
    - [ ] inside code
    ```
    ~~~
    > also code
    ~~~
    final line
    """

    @Test("block kinds agree with parseBlocks line by line")
    func agreesWithParseBlocks() {
        let s = Self.corpus
        let ns = s as NSString
        let all = spans(s)
        let lines = s.components(separatedBy: "\n")
        var offsets: [Int] = []
        var o = 0
        for l in lines { offsets.append(o); o += (l as NSString).length + 1 }
        func lineOf(_ r: NSRange) -> Int { (offsets.lastIndex { $0 <= r.location }) ?? 0 }
        var editor: [Int: String] = [:]
        for span in all {
            let kind: String? = switch span.kind {
            case .heading(let level): "h\(level)"
            case .taskMarker: "task"
            case .quote: "quote"
            case .rule: "rule"
            case .listMarker: "list"
            default: nil
            }
            guard let kind else { continue }
            let line = lineOf(span.range)
            if editor[line] != "task" { editor[line] = kind }   // a task also carries a list marker
        }
        var reader: [Int: String] = [:]
        for item in MarkdownLogic.parseBlocks(s) {
            switch item.block {
            case .heading(let level, _): reader[item.line] = "h\(level)"
            case .task: reader[item.line] = "task"
            case .quote: reader[item.line] = "quote"
            case .rule: reader[item.line] = "rule"
            case .bullet, .ordered: reader[item.line] = "list"
            default: break
            }
        }
        #expect(editor == reader)
        _ = ns
    }
}
