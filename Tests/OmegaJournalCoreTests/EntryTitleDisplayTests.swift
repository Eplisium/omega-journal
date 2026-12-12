import Foundation
import Testing
@testable import OmegaJournalCore

// One "Untitled" rule (EntryTitle.display): an empty or whitespace/newline-only
// title reads "Untitled" on every Core surface; a real title is shown as stored.

@Suite("Entry title display rule")
struct EntryTitleDisplayTests {
    static let blanks = ["", " ", "   ", "\t", "\n", " \n\t "]

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    @Test("blank titles read Untitled", arguments: blanks)
    func blankIsUntitled(_ raw: String) {
        #expect(EntryTitle.isBlank(raw))
        #expect(EntryTitle.display(raw) == "Untitled")
    }

    @Test("a real title is untouched, surrounding spaces included",
          arguments: ["Run", " Run ", "Untitled", "untitled", "**x** [y](z)", "  a\n"])
    func realTitleUntouched(_ raw: String) {
        #expect(!EntryTitle.isBlank(raw))
        #expect(EntryTitle.display(raw) == raw)
    }

    @Test("file names keep the pre-R5 rule (only an empty title becomes Untitled)")
    func fileNameRuleUnchanged() {
        #expect(EntryTitle.fileName("") == "Untitled")
        #expect(EntryTitle.fileName("   ") == "   ")
        #expect(EntryTitle.fileName("Run") == "Run")
        let e = ExportableEntry(id: "1", title: "   ", body: "b", mood: 3, moodLabel: "Okay", tags: [],
                                createdAt: Self.day(2026, 10, 1), updatedAt: Self.day(2026, 10, 1))
        #expect(ExportFormats.fileStem(e, calendar: Self.calendar) == "2026-10-01 ")
        let empty = ExportableEntry(id: "2", title: "", body: "b", mood: 3, moodLabel: "Okay", tags: [],
                                    createdAt: Self.day(2026, 10, 1), updatedAt: Self.day(2026, 10, 1))
        #expect(ExportFormats.fileStem(empty, calendar: Self.calendar) == "2026-10-01 Untitled")
    }

    @Test("export rows and HTML pages", arguments: [("  ", "Untitled"), ("Walk", "Walk")])
    func exportRows(_ pair: (String, String)) {
        let e = ExportableEntry(id: "1", title: pair.0, body: "b", mood: 3, moodLabel: "Okay", tags: [],
                                createdAt: Self.day(2026, 10, 1), updatedAt: Self.day(2026, 10, 1))
        #expect(e.displayTitle == pair.1)
        #expect(ExportFormats.entryPage(e).contains("<h1>\(pair.1)</h1>"))
        #expect(ExportFormats.indexPage(title: "J", entries: [(e, "a.html")]).contains("<strong>\(pair.1)</strong>"))
    }

    @Test("EPUB entries", arguments: [("\n ", "Untitled"), ("Walk", "Walk")])
    func epub(_ pair: (String, String)) {
        #expect(EPUBEntry(id: "1", title: pair.0, date: Self.day(2026, 1, 1), markdown: "x").displayTitle == pair.1)
    }

    @Test("Shortcuts summaries", arguments: [(" ", "Untitled"), ("Walk", "Walk")])
    func intents(_ pair: (String, String)) {
        let r = IntentEntryRecord(id: "1", title: pair.0, createdAt: Self.day(2026, 1, 1))
        #expect(IntentEntryQueryLogic.summary(r).displayTitle == pair.1)
    }

    @Test("link graph nodes", arguments: [("  ", "Untitled"), ("Alpha", "Alpha")])
    func linkGraph(_ pair: (String, String)) {
        let graph = LinkGraph.build(entries: [
            LinkableEntry(id: "a", title: pair.0, body: "see [[Beta]]"),
            LinkableEntry(id: "b", title: "Beta", body: ""),
        ])
        #expect(graph.nodes.first { $0.id == "a" }?.title == pair.1)
        #expect(graph.nodes.first { $0.id == "b" }?.title == "Beta")
    }

    @Test("map pins", arguments: [("\t", "Untitled"), ("Park day", "Park day")])
    func placePins(_ pair: (String, String)) {
        let body = PlaceStampCodec.settingPlace("Park", coordinate: PlaceCoordinate(latitude: 40, longitude: -76),
                                                on: "Body")
        let points = PlaceIndex.points(from: [PlaceSourceEntry(id: "1", title: pair.0, body: body,
                                                               createdAt: Self.day(2026, 1, 1), isHidden: false)],
                                       hiddenLocked: false)
        #expect(points.map(\.title) == [pair.1])
    }

    @Test("Ask your journal sources", arguments: [("   ", "Untitled"), ("River", "River")])
    func askSources(_ pair: (String, String)) {
        let record = SearchQuery.Record(id: "1", title: pair.0, body: "A walk by the river.", tags: [],
                                        moodName: "Good", moodValue: 4, createdAt: Self.day(2026, 1, 1),
                                        attachmentCount: 0, hasImage: false, wordCount: 5, isHidden: false)
        let sources = AskJournalRetrieval.rank(question: "river", records: [record], hiddenLocked: false,
                                               now: Self.day(2026, 1, 2))
        #expect(sources.map(\.title) == [pair.1])
    }

    @Test("Year in review titles", arguments: [(" \n", "Untitled"), ("Big day", "Big day")])
    func yearReview(_ pair: (String, String)) {
        let review = YearReviewBuilder.build(year: 2026, entries: [
            YearReviewEntry(title: pair.0, wordCount: 300, mood: 4, tags: [], createdAt: Self.day(2026, 2, 1),
                            isFavorite: true),
        ], calendar: Self.calendar)
        #expect(review.longestEntryTitle == pair.1)
        #expect(review.favoriteTitles == [pair.1])
    }

    @Test("review highlights link", arguments: [("  ", "Untitled"), ("Walk", "Walk")])
    func reviewHighlights(_ pair: (String, String)) {
        let draft = ReviewGenerator.draft(period: .week, entries: [
            ReviewEntry(title: pair.0, body: "words here", mood: 4, tags: [], createdAt: Self.day(2026, 3, 4),
                        isFavorite: true),
        ], reference: Self.day(2026, 3, 4), calendar: Self.calendar)
        #expect(draft.body.contains("[[\(pair.1)]]"))
    }

    @Test("accessibility row label", arguments: [(" \t", "Untitled"), ("Walk", "Walk")])
    func a11yRow(_ pair: (String, String)) {
        let label = A11yDescriptions.entryRowLabel(A11yEntrySummary(title: pair.0, moodLabel: "Okay", dateText: "Today"))
        #expect(label == "\(pair.1), Okay, Today")
    }

    @Test("window title", arguments: [("\n", "Untitled"), ("Walk", "Walk")])
    func windowTitle(_ pair: (String, String)) {
        let format = WindowTitleFormat.compute(section: "All Entries", entryTitle: pair.0, entryIsHidden: false,
                                               hiddenLocked: false, isEditing: false, appLocked: false)
        #expect(format.title == pair.1)
    }
}
