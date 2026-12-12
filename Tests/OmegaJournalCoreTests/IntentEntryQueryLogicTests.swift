import Foundation
import Testing
@testable import OmegaJournalCore

// Pure Siri/Shortcuts privacy rules (moved from the app test target with the
// catalog itself; the AppEnum round trip stays in SiriIntentTests).
@Suite("Siri entity privacy")
struct IntentEntryQueryLogicTests {
    static let day: TimeInterval = 86_400
    static let base = Date(timeIntervalSince1970: 1_765_800_000) // 2025-12-15 12:00 UTC
    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    static let records: [IntentEntryRecord] = [
        IntentEntryRecord(id: "a", title: "Morning run", searchText: "felt strong by the river", createdAt: base,
                          mood: 5, moodName: "great", tags: ["fitness", "outdoors"], journalId: "J1"),
        IntentEntryRecord(id: "b", title: "Therapy notes", searchText: "river of worries", createdAt: base.addingTimeInterval(-day),
                          mood: 2, moodName: "bad", tags: ["private-tag"], journalId: "J1", isHidden: true),
        IntentEntryRecord(id: "c", title: "Old draft", searchText: "river", createdAt: base.addingTimeInterval(-2 * day),
                          tags: ["fitness"], journalId: "J2", isTrashed: true),
        IntentEntryRecord(id: "d", title: "Run club", searchText: "met people", createdAt: base.addingTimeInterval(-3 * day),
                          mood: 4, moodName: "good", tags: ["fitness/club"], journalId: "J2", isArchived: true),
    ]

    @Test func hiddenRecordsNeverCarryBodyOrTags() {
        let hidden = Self.records[1]
        #expect(hidden.searchText.isEmpty)
        #expect(hidden.tags.isEmpty)
    }

    @Test func lockedHiddenAndTrashedAreLeftOut() {
        let ids = IntentEntryQueryLogic.visible(Self.records, hiddenLocked: true, appLocked: false).map(\.id)
        #expect(ids == ["a", "d"])
        let unlocked = IntentEntryQueryLogic.visible(Self.records, hiddenLocked: false, appLocked: false).map(\.id)
        #expect(unlocked == ["a", "b", "d"])
    }

    @Test func appLockHidesEverything() {
        #expect(IntentEntryQueryLogic.visible(Self.records, hiddenLocked: false, appLocked: true).isEmpty)
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(), in: Self.records, hiddenLocked: false, appLocked: true).isEmpty)
        #expect(IntentEntryQueryLogic.tags(in: Self.records, hiddenLocked: false, appLocked: true).isEmpty)
        #expect(IntentEntryQueryLogic.entries(ids: ["a"], in: Self.records, hiddenLocked: false, appLocked: true).isEmpty)
    }

    @Test func lookupByIdRespectsTheLock() {
        #expect(IntentEntryQueryLogic.entries(ids: ["b", "a", "c"], in: Self.records, hiddenLocked: true, appLocked: false).map(\.id) == ["a"])
        let unlocked = IntentEntryQueryLogic.entries(ids: ["b"], in: Self.records, hiddenLocked: false, appLocked: false)
        #expect(unlocked.map(\.id) == ["b"])
        #expect(unlocked.first?.tags == [])
        #expect(unlocked.first?.title == "Therapy notes")
    }

    @Test func titleSearchMatchesTitlesOnly() {
        #expect(IntentEntryQueryLogic.titleMatches("run", in: Self.records, hiddenLocked: true, appLocked: false).map(\.id) == ["d", "a"]
                || IntentEntryQueryLogic.titleMatches("run", in: Self.records, hiddenLocked: true, appLocked: false).map(\.id) == ["a", "d"])
        // "Run club" starts with the query, so it ranks first.
        #expect(IntentEntryQueryLogic.titleMatches("run", in: Self.records, hiddenLocked: true, appLocked: false).first?.id == "d")
        #expect(IntentEntryQueryLogic.titleMatches("river", in: Self.records, hiddenLocked: false, appLocked: false).isEmpty)
        #expect(IntentEntryQueryLogic.titleMatches("therapy", in: Self.records, hiddenLocked: true, appLocked: false).isEmpty)
    }

    @Test func findUsesBodyOnlyForOrdinaryEntries() {
        let f = IntentEntryFilter(text: "river")
        // Hidden "b" mentions the river in its body: never matched, even unlocked. Trashed "c" never.
        #expect(IntentEntryQueryLogic.find(f, in: Self.records, hiddenLocked: false, appLocked: false).map(\.id) == ["a"])
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(text: "therapy"), in: Self.records, hiddenLocked: false, appLocked: false)
            .map(\.id) == ["b"])
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(text: "therapy"), in: Self.records, hiddenLocked: true, appLocked: false).isEmpty)
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(text: "river -strong"), in: Self.records, hiddenLocked: false, appLocked: false).isEmpty)
    }

    @Test func findByTagNotebookAndDates() {
        let byTag = IntentEntryQueryLogic.find(IntentEntryFilter(tag: "#Fitness"), in: Self.records, hiddenLocked: false, appLocked: false)
        #expect(byTag.map(\.id) == ["a", "d"])
        // A hidden entry's tags are never searchable.
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(tag: "private-tag"), in: Self.records, hiddenLocked: false, appLocked: false).isEmpty)
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(journalId: "J2"), in: Self.records, hiddenLocked: false, appLocked: false)
            .map(\.id) == ["d"])
        let range = IntentEntryFilter(from: Self.base.addingTimeInterval(-Self.day), to: Self.base.addingTimeInterval(-Self.day))
        #expect(IntentEntryQueryLogic.find(range, in: Self.records, hiddenLocked: false, appLocked: false, calendar: Self.utc).map(\.id) == ["b"])
        #expect(IntentEntryQueryLogic.find(IntentEntryFilter(limit: 1), in: Self.records, hiddenLocked: false, appLocked: false).count == 1)
    }

    @Test func tagListSkipsHiddenAndTrashed() {
        let tags = IntentEntryQueryLogic.tags(in: Self.records, hiddenLocked: false, appLocked: false)
        #expect(tags.map(\.name) == ["fitness", "fitness/club", "outdoors"])
        #expect(!tags.contains { $0.name == "private-tag" })
    }

    @Test func todaysEntrySkipsHiddenArchivedAndTrashed() {
        let now = Self.base.addingTimeInterval(3_600)
        let recs = [
            IntentEntryRecord(id: "x", title: "", createdAt: Self.base.addingTimeInterval(-60)),
            IntentEntryRecord(id: "y", title: "", createdAt: Self.base.addingTimeInterval(60), isHidden: true),
            IntentEntryRecord(id: "z", title: "", createdAt: Self.base.addingTimeInterval(120), isArchived: true),
            IntentEntryRecord(id: "w", title: "", createdAt: Self.base.addingTimeInterval(-Self.day)),
        ]
        #expect(IntentEntryQueryLogic.todaysEntryId(in: recs, now: now, calendar: Self.utc) == "x")
        #expect(IntentEntryQueryLogic.todaysEntryId(in: Array(recs.dropFirst()), now: now, calendar: Self.utc) == nil)
    }

    @Test func appendingKeepsTheStampLast() {
        let body = PlaceStampCodec.join(stamp: PlaceStamp(location: "Paris", weather: "Sunny"), rest: "First thought.\n")
        let out = IntentEntryQueryLogic.appending("  Second thought. ", to: body)
        let (stamp, rest) = PlaceStampCodec.split(out)
        #expect(rest == "First thought.\n\nSecond thought.")
        #expect(stamp?.location == "Paris")
        #expect(stamp?.weather == "Sunny")
        #expect(IntentEntryQueryLogic.appending("Hi", to: "") == "Hi")
        #expect(IntentEntryQueryLogic.appending("   ", to: "Keep") == "Keep")
    }
}
