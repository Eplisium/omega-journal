import Testing
import AppKit
import SwiftUI
@testable import OmegaJournal

@Suite("Markdown renderer")
@MainActor
struct MarkdownRendererTests {
    private func text(_ md: String, style: MarkdownRenderStyle = .default) -> String {
        RenderedMarkdown.text(md, style: style)
    }

    @Test("task list renders checkbox glyphs with strikethrough when done")
    func tasks() {
        let out = RenderedMarkdown.attributed("- [ ] open\n- [x] done")
        let s = String(out.characters)
        #expect(s.contains("\u{2610}") && s.contains("\u{2611}"))
        let struck = out.runs.filter { $0.strikethroughStyle != nil }.map { String(out.characters[$0.range]) }
        #expect(struck == ["done"])
    }

    @Test("interactive tasks carry a toggle link with the source line")
    func interactive() {
        let out = RenderedMarkdown.attributed("intro\n- [ ] a", style: MarkdownRenderStyle(interactiveTasks: true))
        let links = out.runs.compactMap(\.link)
        #expect(links.count == 1)
        #expect(MarkdownLogic_taskLine(links[0]) == 1)
    }

    @Test("fenced code is not inline-parsed")
    func fence() {
        #expect(text("```\n**not bold** # nope\n```") == "**not bold** # nope")
    }

    @Test("strikethrough, underscore italics and bold")
    func inline() {
        let out = RenderedMarkdown.attributed("~~gone~~ _it_ **b**")
        #expect(String(out.characters) == "gone it b")
        #expect(out.runs.contains { $0.strikethroughStyle != nil })
    }

    @Test("invalid link destinations are not linked; valid ones are")
    func links() {
        #expect(RenderedMarkdown.attributed("[x](url)").runs.allSatisfy { $0.link == nil })
        #expect(RenderedMarkdown.attributed("[x](javascript:alert(1))").runs.allSatisfy { $0.link == nil })
        #expect(RenderedMarkdown.attributed("[x](https://example.com)").runs.contains { $0.link != nil })
    }

    @Test("bare URLs autolink")
    func autolink() {
        let out = RenderedMarkdown.attributed("see https://example.com/a now")
        let linked = out.runs.filter { $0.link != nil }.map { String(out.characters[$0.range]) }
        #expect(linked == ["https://example.com/a"])
    }

    @Test("nested and 1) lists keep their text")
    func lists() {
        let s = text("- a\n  - b\n1) c")
        #expect(s.contains("a") && s.contains("b") && s.contains("1) c"))
        #expect(s.components(separatedBy: "\n").count == 3)
    }

    @Test("a table is a grid segment, never text")
    func table() {
        #expect(text("| a | bb |\n|---|---|\n| 1 | 2 |").isEmpty)
        let segs = MarkdownRenderer.renderSegments("| a | bb |\n|---|---|\n| 1 | 2 |")
        guard segs.count == 1, case let .table(_, header, _, rows) = segs[0] else { Issue.record("no table"); return }
        #expect(header.map { String($0.characters) } == ["a", "bb"])
        #expect(rows.map { $0.map { String($0.characters) } } == [["1", "2"]])
    }

    @Test("horizontal rule is bounded and long documents render quickly")
    func rulesAndPerf() {
        #expect(text("---").count <= 40)
        let big = String(repeating: "Lorem **ipsum** dolor `sit` amet, https://example.com consectetur.\n", count: 3000)
        let start = Date()
        _ = RenderedMarkdown.attributed(big)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test("blank lines are preserved")
    func blanks() {
        #expect(text("a\n\nb") == "a\n\nb")
    }
}

@Suite("Markdown segments")
@MainActor
struct MarkdownSegmentTests {
    @Test("tables split the document into text, table, text")
    func split() {
        let segs = MarkdownRenderer.renderSegments("before\n\n| a | b |\n|---|--:|\n| 1 | **2** |\nafter")
        #expect(segs.count == 3)
        guard case .text = segs[0], case let .table(_, header, aligns, rows) = segs[1], case .text = segs[2] else {
            Issue.record("unexpected segment shape"); return
        }
        #expect(header.count == 2 && aligns == [.leading, .trailing])
        #expect(String(rows[0][1].characters) == "2")
    }

    @Test("documents without tables are a single text segment; empty is none")
    func plain() {
        #expect(MarkdownRenderer.renderSegments("a\nb").count == 1)
        #expect(MarkdownRenderer.renderSegments("").count <= 1)
    }

    @Test("task links keep absolute source line numbers after a table")
    func taskLines() {
        let segs = MarkdownRenderer.renderSegments("| a |\n|---|\n| 1 |\n- [ ] t", style: MarkdownRenderStyle(interactiveTasks: true))
        guard let last = segs.last, case let .text(_, attr) = last else { Issue.record("no text"); return }
        #expect(attr.runs.compactMap(\.link).first?.lastPathComponent == "3")
    }
}

private func MarkdownLogic_taskLine(_ url: URL) -> Int? {
    url.scheme == "omega-task" ? Int(url.lastPathComponent) : nil
}

@Suite("Markdown editor commands")
@MainActor
struct MarkdownEditorCommandTests {
    private func makeView(_ text: String, selection: NSRange) -> NSTextView {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        tv.string = text
        tv.setSelectedRange(selection)
        return tv
    }

    @Test("toggleTask converts a bullet, then toggles done")
    func toggleTask() {
        let tv = makeView("- item", selection: NSRange(location: 0, length: 0))
        tv.applyMarkdownCommand(.toggleTask)
        #expect(tv.string == "- [ ] item")
        tv.applyMarkdownCommand(.toggleTask)
        #expect(tv.string == "- [x] item")
        tv.applyMarkdownCommand(.toggleTask)
        #expect(tv.string == "- [ ] item")
    }

    @Test("toggleTask works across multiple selected lines and skips blanks")
    func toggleMulti() {
        let tv = makeView("a\n\nb", selection: NSRange(location: 0, length: 4))
        tv.applyMarkdownCommand(.toggleTask)
        #expect(tv.string == "- [ ] a\n\n- [ ] b")
    }
}
