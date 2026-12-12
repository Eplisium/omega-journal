import Foundation
import Testing
@testable import OmegaJournalCore

/// Backlinks, the link graph, link resolution, unlinked mentions and the
/// renderer all use one definition of a wiki link and of code
/// (`MarkdownLogic.wikiLinks` / `codeBlockRanges`), so they agree on every
/// body — including CommonMark fence edge cases the old `stripCode` got wrong.
@Suite("Wiki link agreement")
nonisolated struct WikiLinkAgreementTests {
    nonisolated static let bodies: [String] = [
        "Plain [[Alpha]] and [[Beta|the b]].",
        "```\n[[InFence]]\n```\n[[After]]",
        "intro\r\n```\r\n[[InCode]]\r\n```\r\n[[Real]]",
        // Four spaces of indent: not a fence, so the link is live.
        "    ```\n[[Indented]]\n    ```",
        // A shorter run can't close a longer fence.
        "````\n```\n[[StillCode]]\n````\n[[Out]]",
        // A fence line with an info string can't close.
        "```\n[[Code1]]\n```js\n[[Code2]]\n```\n[[Free]]",
        // Tilde fences, and a longer closing run.
        "~~~\n[[T]]\n~~~~\n[[U]]",
        "Some `[[inline]]` code and [[Real]] after `ticks`.",
        // A code span inside the brackets kills the link (old: joined into [[ab]]).
        "[[a`x`b]]",
        "Escaped \\[[NotALink]] but [[Yes]].",
        "[[  spaced  ]] [[|alias only]] [[]] [[a\nb]]",
        "Unclosed ``` mid-line [[Mid]]",
    ]

    @Test("linkTitles is wikiLinks' titles", arguments: bodies)
    func linkTitlesMatchRenderer(body: String) {
        #expect(WikiLinks.linkTitles(in: body) == MarkdownLogic.wikiLinks(in: body).map(\.title))
    }

    @Test("backlinks, graph and resolution agree with the renderer", arguments: bodies)
    func surfacesAgree(body: String) {
        let rendered = MarkdownLogic.wikiLinks(in: body).map(\.title)
        let source = LinkableEntry(id: "src", title: "Source", body: body)
        let candidates = ["Alpha", "Beta", "InFence", "After", "InCode", "Real", "Indented", "StillCode", "Out",
                          "Code1", "Code2", "Free", "T", "U", "inline", "a`x`b", "ab", "NotALink", "Yes",
                          "spaced", "Mid"]
        let targets = candidates.map { LinkableEntry(id: "t-\($0)", title: $0, body: "") }
        let pool = [source] + targets
        for t in targets {
            let linked = !WikiLinks.backlinks(toTitle: t.title, in: pool, excludingId: t.id).isEmpty
            #expect(linked == rendered.contains { $0.lowercased() == t.title.lowercased() }, "\(t.title) in \(body.debugDescription)")
        }
        let resolved = WikiLinks.resolveWikiLinks(in: body, entries: pool)
        #expect(resolved.map(\.title) == rendered)
        let graph = LinkGraph.build(entries: pool)
        let edgeTargets = Set(graph.edges.filter { $0.from == "src" }.map(\.to))
        let expected = Set(targets.filter { t in rendered.contains { $0.lowercased() == t.title.lowercased() } }.map(\.id))
        #expect(edgeTargets == expected)
    }

    @Test("a mention is never found inside code", arguments: bodies)
    func mentionsSkipCode(body: String) {
        let code = MarkdownLogic.codeBlockRanges(in: body)
        for word in ["InFence", "InCode", "StillCode", "Code1", "Code2", "inline", "Real", "Free"] {
            let plain = body.replacingOccurrences(of: "[[\(word)]]", with: word)
            guard let r = UnlinkedMentions.mentionRange(of: word, in: plain) else { continue }
            #expect(!MarkdownLogic.intersectsAny(r, sortedRanges: MarkdownLogic.codeBlockRanges(in: plain)),
                    "\(word) found in code in \(plain.debugDescription)")
            _ = code
        }
    }

    @Test("edge cases follow the renderer's fence rules")
    func fenceEdgeCases() {
        #expect(WikiLinks.linkTitles(in: "    ```\n[[Indented]]\n    ```") == ["Indented"])
        #expect(WikiLinks.linkTitles(in: "````\n```\n[[StillCode]]\n````\n[[Out]]") == ["Out"])
        #expect(WikiLinks.linkTitles(in: "```\n[[Code1]]\n```js\n[[Code2]]\n```\n[[Free]]") == ["Free"])
        #expect(WikiLinks.linkTitles(in: "[[a`x`b]]").isEmpty)
        #expect(WikiLinks.linkTitles(in: "Escaped \\[[NotALink]] but [[Yes]].") == ["Yes"])
    }
}
