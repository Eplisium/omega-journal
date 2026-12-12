import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// Differing adjacent blocks get a short spacer line inside the same text run
/// (one selectable Text kept); an author-typed blank replaces it.
@Suite("Markdown block spacing")
struct MarkdownBlockSpacingTests {
    private func texts(_ md: String, style: MarkdownRenderStyle = .default) -> [AttributedString] {
        MarkdownRenderer.renderSegments(md, style: style).compactMap {
            if case .text(_, let attr) = $0 { return attr }
            return nil
        }
    }

    /// Number of spacer newlines (small-font "\n" runs) in `attr`.
    private func spacers(_ attr: AttributedString, style: MarkdownRenderStyle = .default) -> Int {
        let spacerFont = MarkdownRenderer.blockSpacer(style: style).runs.first?.font
        return attr.runs.filter { run in
            run.font == spacerFont && String(attr[run.range].characters) == "\n"
        }.count
    }

    @Test("heading → paragraph and paragraph → list get one spacer each")
    func differingBlocksSpaced() throws {
        let attr = try #require(texts("# Title\nBody text\n- item").first)
        #expect(String(attr.characters).hasPrefix("Title\n\nBody text\n\n"))
        #expect(spacers(attr) == 2)
    }

    @Test("same-kind neighbours stay tight")
    func sameKindTight() throws {
        #expect(spacers(try #require(texts("one line\nsecond line").first)) == 0)
        #expect(spacers(try #require(texts("- a\n1. b\n- [ ] c").first)) == 0, "list flavours mix without gaps")
        #expect(spacers(try #require(texts("> q1\n> q2").first)) == 0)
    }

    @Test("an author-typed blank replaces the spacer")
    func blankReplacesSpacer() throws {
        let attr = try #require(texts("# Title\n\nBody").first)
        #expect(spacers(attr) == 0)
        #expect(String(attr.characters) == "Title\n\nBody")
    }

    @Test("code fence edges are spaced; still one run")
    func codeEdges() throws {
        let all = texts("Before\n```\ncode\n```\nAfter")
        #expect(all.count == 1)
        #expect(spacers(try #require(all.first)) == 2)
    }

    @Test("the spacer scales with the text and task lines stay absolute")
    func scaleAndTaskLines() throws {
        var style = MarkdownRenderStyle.default
        style.textScale = 1.5
        style.interactiveTasks = true
        let attr = try #require(texts("Intro\n- [ ] task", style: style).first)
        #expect(spacers(attr, style: style) == 1)
        #expect(MarkdownRenderer.blockSpacer(style: style).runs.first?.font
                == .system(size: 16 * MarkdownRenderer.blockSpacerScale * 1.5))
        let links = attr.runs.compactMap(\.link)
        #expect(links.contains { MarkdownLogic.taskLine(from: $0) == 1 })
    }

    @Test("a run after a table starts without a spacer")
    func noLeadingSpacerAfterTable() throws {
        let segs = MarkdownRenderer.renderSegments("Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n# After")
        let last = try #require(segs.last)
        guard case .text(_, let attr) = last else { Issue.record("expected text after the table"); return }
        #expect(String(attr.characters) == "After")
    }
}
