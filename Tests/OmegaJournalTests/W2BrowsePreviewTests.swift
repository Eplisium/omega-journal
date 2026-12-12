import Testing
import OmegaJournalCore

/// List-row / Today-card previews: one line of prose that keeps block
/// boundaries instead of running headings, tasks and paragraphs together.
@Suite("W2 browse · Markdown row preview")
nonisolated struct W2BrowsePreviewTests {
    @Test("headings lead their first block; paragraphs and items are separated")
    func headingsAndBlocks() {
        let md = """
        It's live!

        ### What went well
        - Kept the scope **tiny**
        - Wrote tests first

        ## Next
        - [ ] Write a launch post
        - [x] Ship it
        > A quote
        """
        #expect(MarkdownPlainPreview.summary(md)
                == "It's live! · What went well — Kept the scope tiny · Wrote tests first · Next — ○ Write a launch post · ✓ Ship it · A quote")
    }

    @Test("the audit's sample no longer leaks ☐ or runs the heading into the text")
    func auditSample() {
        let md = "It's live!\n\n### What went well\n- Kept the scope **tiny**\n- [ ] Write a post\n> A quote"
        let out = MarkdownPlainPreview.summary(md)
        #expect(!out.contains("☐"))
        #expect(!out.contains("•"))
        #expect(out.contains("What went well — Kept the scope tiny"))
        #expect(out.hasPrefix("It's live! · "))
    }

    @Test("wrapped lines of one paragraph join with a space; blank lines split paragraphs")
    func paragraphs() {
        #expect(MarkdownPlainPreview.summary("one\ntwo\n\nthree") == "one two · three")
        #expect(MarkdownPlainPreview.summary("one\r\ntwo\r\n\r\nthree") == "one two · three")
    }

    @Test("a trailing heading with nothing under it stands alone; hashtags are text")
    func edgeHeadings() {
        #expect(MarkdownPlainPreview.summary("# Title\n## Sub\nBody") == "Title · Sub — Body")
        #expect(MarkdownPlainPreview.summary("Body\n\n## Later") == "Body · Later")
        #expect(MarkdownPlainPreview.summary("#gratitude today") == "#gratitude today")
    }

    @Test("numbered items, rules, fences and bare markers")
    func otherBlocks() {
        #expect(MarkdownPlainPreview.summary("1. First\n2) Second\n---\n- \n- [ ]\n```\nlet x = 1\n```") == "First · Second · let x = 1")
    }

    @Test("only the first lines are read")
    func lineCap() {
        let md = (1...100).map { "line \($0)" }.joined(separator: "\n\n")
        let out = MarkdownPlainPreview.summary(md, maxLines: 3)
        #expect(out == "line 1 · line 2 · line 3")
    }

    @Test("entry previews drop the stamp and fall back to No content")
    func entryPreview() {
        let body = EntryStampCodec.join(stamp: EntryStamp(location: "Lisbon", weather: "sunny"), rest: "## Hi\nHello world")
        #expect(MarkdownPlainPreview.entryPreview(body: body) == "Hi — Hello world")
        #expect(MarkdownPlainPreview.entryPreview(body: "   \n\n") == MarkdownPlainPreview.emptyEntryPreview)
        #expect(MarkdownPlainPreview.entryPreview(body: "- [ ]\n---") == "No content")
    }
}
