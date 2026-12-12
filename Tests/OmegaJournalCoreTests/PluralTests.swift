import Testing
@testable import OmegaJournalCore

// Plural replaced ~100 `n == 1 ? "x" : "y"` ternaries; these tables hold every
// singular/plural pair used in Sources and pin byte-identical output.

@Suite("Plural: byte-identical English for every word used")
struct PluralTests {
    /// Every (singular, plural) pair passed to `Plural.word` in Sources.
    static let words: [(String, String)] = [
        ("Move to Trash", "Move Entries to Trash"),
        ("Restore Entry", "Restore Entries"),
        ("Writing day", "Writing days"),
        ("a previous year", "previous years"),
        ("attachment", "attachments"),
        ("attachment was", "attachments were"),
        ("day", "days"),
        ("entry", "entries"),
        ("entry was", "entries were"),
        ("entry with a place", "entries with a place"),
        ("event", "events"),
        ("event today", "events today"),
        ("file", "files"),
        ("file was", "files were"),
        ("filter", "filters"),
        ("habit", "habits"),
        ("is", "are"),
        ("item", "items"),
        ("its attachments", "their attachments"),
        ("mention", "mentions"),
        ("more tag", "more tags"),
        ("page", "pages"),
        ("photo or recording", "photos and recordings"),
        ("text", "texts"),
        ("that filter was", "those filters were"),
        ("version", "versions"),
        ("week", "weeks"),
        ("word", "words"),
        ("year", "years")
    ]

    /// Every (singular, plural) pair passed to `Plural.count` (or written as
    /// `"\(n) \(Plural.word(n, …))"` where the old copy was "1 x" / "\(n) y").
    static let counts: [(String, String)] = [
        ("attachment", "attachments"),
        ("entry", "entries"),
        ("entry has", "entries have"),
        ("entry names a place", "entries name a place"),
        ("entry not saved", "entries not saved"),
        ("entry with a place", "entries with a place"),
        ("event today", "events today"),
        ("photo selected", "photos selected"),
        ("result", "results"),
        ("week", "weeks"),
        ("word", "words")
    ]

    static let samples = [0, 1, 2, 3, 11, 21, 101, 1_204, -1]

    @Test("word matches the old ternary for every pair and count", arguments: words)
    func wordTable(singular: String, plural: String) {
        for n in Self.samples {
            let old = n == 1 ? singular : plural
            #expect(Plural.word(n, singular, plural) == old, "\(n) \(singular)")
            if plural == singular + "s" {
                #expect(Plural.word(n, singular) == old, "default plural for \(singular)")
            }
        }
    }

    @Test("count matches the old \"1 x\" / \"\\(n) y\" ternary for every pair", arguments: counts)
    func countTable(singular: String, plural: String) {
        for n in Self.samples {
            let old = n == 1 ? "1 \(singular)" : "\(n) \(plural)"
            #expect(Plural.count(n, singular, plural) == old, "\(n) \(singular)")
            #expect("\(n) \(Plural.word(n, singular, plural))" == old)
        }
    }

    @Test("only exactly one is singular; no digit grouping; any integer type")
    func edges() {
        #expect(Plural.word(0, "entry", "entries") == "entries")
        #expect(Plural.word(-1, "day") == "days")
        #expect(Plural.count(1_204, "word") == "1204 words")
        #expect(Plural.count(Int64(1), "week") == "1 week")
        #expect(Plural.count(UInt(2), "week") == "2 weeks")
        #expect(Plural.word(1, "") == "" && Plural.word(2, "") == "s")
    }

    @Test("rewritten Core call sites keep their exact copy")
    func coreCallSites() {
        #expect(RowMetaFormat.wordCountText(1) == "1 word")
        #expect(RowMetaFormat.wordCountText(0) == "0 words")
        #expect(RowMetaFormat.wordCountText(1_204, locale: .init(identifier: "en_US")) == "1,204 words")
    }
}
