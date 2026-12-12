import Foundation
import Observation
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// Patches carried over from the R1 reports into the view-model layer:
/// the `[[link]]` title generation counter (the reader no longer hashes every
/// entry per render) and the DST-safe end of today.
@Suite("Session track: R1 patches", .serialized)
struct SessionR1PatchTests {
    nonisolated final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// Whether `change` fires an observation registered by `read`.
    static func fires(_ read: () -> Void, after change: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.set() }
        change()
        return flag.isSet
    }

    // MARK: Link title generation

    @Test("the reader's title generation reads no entry list, so a body edit can't invalidate it")
    func titleGenerationIsO1() throws {
        let (vm, root) = try EditorKeystrokeAndDraftTests.makeVM()
        defer { EditorKeystrokeAndDraftTests.tearDown(vm, root) }
        _ = vm.createEntry(title: "Alpha", body: "one")
        vm.stopEditing()
        let gen = ReaderCache.titleGeneration(vm)
        var edited = try #require(vm.entries.first)
        edited.body = "a different body"
        // A body-only list change: the old per-render hash read `vm.entries`
        // (every id and title), so this observation fired and the reader
        // re-hashed the whole library on its next render.
        let fired = Self.fires({ _ = ReaderCache.titleGeneration(vm) },
                               after: { vm.updateEntry(edited) })
        #expect(!fired, "titleGeneration must not observe the entry lists")
        #expect(vm.entries.first?.body == "a different body")
        #expect(ReaderCache.titleGeneration(vm) == gen)
    }

    @Test("a title, hidden-flag or lock change still moves the generation and rebuilds the title set")
    func titleGenerationInvalidates() throws {
        let (vm, root) = try EditorKeystrokeAndDraftTests.makeVM()
        defer { EditorKeystrokeAndDraftTests.tearDown(vm, root) }
        _ = vm.createEntry(title: "Alpha", body: "one")
        vm.stopEditing()
        let start = ReaderCache.linkableTitles(vm)
        #expect(start.titles.contains("alpha"))

        var renamed = try #require(vm.entries.first)
        renamed.title = "Beta"
        #expect(Self.fires({ _ = ReaderCache.titleGeneration(vm) }, after: { vm.updateEntry(renamed) }))
        let afterRename = ReaderCache.linkableTitles(vm)
        #expect(afterRename.generation != start.generation)
        #expect(afterRename.titles.contains("beta"))

        var hidden = renamed
        hidden.isHidden = true
        vm.updateEntry(hidden)
        #expect(ReaderCache.titleGeneration(vm) != afterRename.generation)

        // A lock-state change re-keys the set (masking differs while locked).
        let beforeLock = ReaderCache.titleGeneration(vm)
        vm.sessionDidChange()
        #expect(ReaderCache.titleGeneration(vm) != beforeLock)
    }

    @Test("two windows never share a title generation")
    func generationsAreProcessUnique() throws {
        let (a, rootA) = try EditorKeystrokeAndDraftTests.makeVM()
        defer { EditorKeystrokeAndDraftTests.tearDown(a, rootA) }
        let (b, rootB) = try EditorKeystrokeAndDraftTests.makeVM()
        defer { EditorKeystrokeAndDraftTests.tearDown(b, rootB) }
        _ = a.createEntry(title: "Only in A", body: "x")
        _ = b.createEntry(title: "Only in B", body: "y")
        #expect(a.linkTitlesGeneration != b.linkTitlesGeneration)
    }

    // MARK: DST end of today

    static let santiago: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Santiago")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        santiago.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test("This Week ends at the next midnight on a skipped-midnight day")
    func thisWeekWindowOnDSTDay() {
        let c = Self.santiago
        // 2019-09-08 starts at 01:00; the old formula ended "today" at 01:00 tomorrow.
        let window = JournalViewModel.thisWeekWindow(now: Self.at(2019, 9, 8, 12), calendar: c)
        #expect(window.upperBound == Self.at(2019, 9, 9, 0))
        #expect(!JournalViewModel.isInThisWeekWindow(Self.at(2019, 9, 9, 0, 30), now: Self.at(2019, 9, 8, 12),
                                                     calendar: c))
    }

    @Test("context day intervals and Shortcuts 'to' dates stop at the next midnight on a DST day")
    func contextAndIntentDayEnds() {
        let c = Self.santiago
        let day = ContextFormatting.dayInterval(Self.at(2019, 9, 8, 12), calendar: c)
        #expect(day.end == Self.at(2019, 9, 9, 0))
        let records = [
            IntentEntryRecord(id: "in", title: "Late evening", createdAt: Self.at(2019, 9, 8, 23, 30)),
            IntentEntryRecord(id: "out", title: "Just after midnight", createdAt: Self.at(2019, 9, 9, 0, 30)),
        ]
        let found = IntentEntryQueryLogic.find(IntentEntryFilter(to: Self.at(2019, 9, 8, 12)), in: records,
                                            hiddenLocked: true, appLocked: false, calendar: c,
                                            now: Self.at(2019, 9, 20, 12))
        #expect(found.map(\.id) == ["in"])
    }
}
