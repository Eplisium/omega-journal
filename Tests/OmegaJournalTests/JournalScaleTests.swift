import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// Wave 1 / data-perf: "it stays fast with 10,000 entries".
//
// A deterministic journal (≈300 words each, tags, moods, some hidden /
// archived / trashed) is seeded once per test process into a template under
// `TestSharedEnvironment.root` (swept with the run), then copied into a
// private directory for every test so the suites stay hermetic.
//
// Two suites share the same checks:
// - `JournalScaleCorrectnessTests` (default run): 500 entries, behaviour only.
// - `JournalScaleTests` (opt-in, `OJ_SCALE_TESTS=1`): 10,000 entries plus real
//   wall-clock budgets (`PerfBudget`, widened under Thread Sanitizer). CI runs
//   it as its own step: `OJ_SCALE_TESTS=1 swift test --skip-build --filter JournalScale`.
//   Seeding 10k entries and decrypting them per VM is the biggest main-actor
//   hog of the suite, so it stays out of the default run.

@MainActor
enum JournalScaleFixture {
    static let entryCount = 10_000
    static let vocabulary: [String] = """
    morning rain coffee walk river quiet garden letter friend school work meeting window evening \
    music dinner kitchen bread mountain train station winter summer autumn spring forest notebook \
    garden ocean harbor market lantern candle mirror bridge meadow pebble thunder harvest orchard \
    village journey memory picture blanket hallway library laughter silence promise question answer \
    yesterday tomorrow weekend holiday birthday sister brother mother father neighbor teacher doctor
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    static let tagPool = ["work", "family", "health", "travel", "ideas", "gratitude", "reading",
                          "projects/home", "projects/garden", "dreams", "fitness", "music"]

    /// Deterministic generator (SplitMix64) so every run seeds the same journal.
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    static func makeEntries(count: Int = entryCount) -> [JournalEntry] {
        var rng = Rng(state: 0x0E6A_2026)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var out: [JournalEntry] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            var words: [String] = []
            words.reserveCapacity(300)
            for _ in 0..<300 { words.append(vocabulary[rng.int(vocabulary.count)]) }
            // A unique marker word per entry makes single-hit searches exact.
            words[rng.int(300)] = "marker\(i)x"
            var e = JournalEntry(id: String(format: "w1data-%05d", i), title: "", body: "", mood: .neutral,
                                 tags: [], createdAt: base, updatedAt: base, isPinned: false, isFavorite: false,
                                 isArchived: false, deletedAt: nil, isHidden: false, attachments: [])
            e.title = "Day \(i) " + vocabulary[rng.int(vocabulary.count)]
            e.body = words.joined(separator: " ")
            e.tags = Array(Set((0..<rng.int(4)).map { _ in tagPool[rng.int(tagPool.count)] })).sorted()
            e.mood = Mood.allCases[rng.int(Mood.allCases.count)]
            e.createdAt = base.addingTimeInterval(Double(i) * 3_600)
            e.updatedAt = e.createdAt
            let roll = rng.int(100)
            e.isPinned = roll == 0
            e.isFavorite = roll < 10
            e.isHidden = roll >= 90 && roll < 93      // 3%
            e.isArchived = roll >= 93 && roll < 98    // 5%
            if roll >= 98 { e.deletedAt = Date().addingTimeInterval(-86_400) } // 2%, inside trash retention
            out.append(e)
        }
        return out
    }

    /// Seeds `entries` in ONE transaction through the real save path
    /// (encryption, tag junction rows, FTS), so the fixture is exactly what
    /// the app would have written.
    static func seed(_ db: DatabaseManager, entries: [JournalEntry]) -> Bool {
        db.inTransaction {
            for e in entries { db.performSave(e) }
        }
    }

    /// `OJ_SCALE_TESTS` set (to anything): run the 10k suite.
    nonisolated static var scaleTestsEnabled: Bool {
        ProcessInfo.processInfo.environment["OJ_SCALE_TESTS"] != nil
    }

    /// Template journals built once per test process and size; tests get a private copy.
    private static var templates: [Int: URL] = [:]

    static func template(count: Int) -> URL {
        if let url = templates[count] { return url }
        let journal = TestJournal("w1data-template-\(count)")
        let clock = ContinuousClock()
        let started = clock.now
        precondition(seed(journal.db, entries: makeEntries(count: count)), "Journal scale fixture seed failed")
        journal.db.checkpointForTesting()
        report("seed \(count) entries (one transaction)", clock.now - started)
        templates[count] = journal.directory
        return journal.directory
    }

    /// A private copy of the seeded journal.
    static func copy(count: Int) -> (root: URL, db: DatabaseManager) {
        let source = template(count: count)
        let root = TestJournal.makeDirectory("w1data")
        let file = TestJournal.databaseFileName
        try? FileManager.default.copyItem(at: source.appendingPathComponent(file), to: root.appendingPathComponent(file))
        let db = DatabaseManager(databasePath: root.appendingPathComponent(file).path,
                                 attachmentsPath: root.appendingPathComponent("attachments").path)
        return (root, db)
    }

    static func report(_ label: String, _ d: Duration) {
        let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        print("[Journal scale] \(label): \(String(format: "%.1f", ms)) ms")
    }

    @discardableResult
    static func time<T>(_ label: String, _ body: () throws -> T) rethrows -> (T, Duration) {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try body()
        let elapsed = clock.now - start
        report(label, elapsed)
        return (value, elapsed)
    }
}

// MARK: - Shared checks

/// The checks both suites run. `budget(label)` returns the wall-clock limit
/// for a step, or nil to measure without asserting (the 500-entry run).
@MainActor
struct JournalScaleChecks {
    let count: Int
    let budget: (String) -> Duration?

    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let (value, elapsed) = try JournalScaleFixture.time(label, body)
        if let limit = budget(label) {
            #expect(elapsed < limit, "\(label) took \(elapsed), budget \(limit) at \(count) entries")
        }
        return value
    }

    func fixtureShape() {
        let (root, db) = JournalScaleFixture.copy(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let total = db.scalarIntForTesting("SELECT COUNT(*) FROM entries;")
        #expect(total == count)
        // About 2% trashed, 5% archived, 3% hidden (see makeEntries).
        #expect(db.entryCount(scope: .trashed) > count / 100)
        #expect(db.entryCount(scope: .archived) > count * 3 / 100)
        #expect(db.entryCount(scope: .hidden) > count * 2 / 100)
    }

    func initialLoad() {
        let (root, db) = JournalScaleFixture.copy(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = timed("VM initial load") { JournalViewModel(database: db) }
        let active = db.entryCount(scope: .active)
        #expect(vm.entries.count == active)
        #expect(vm.trashedEntries.count == db.entryCount(scope: .trashed))
        #expect(vm.archivedEntries.count == db.entryCount(scope: .archived))
        #expect(vm.hiddenEntries.count == db.entryCount(scope: .hidden))
        #expect(vm.entries.allSatisfy { !$0.body.isEmpty })
    }

    func mutations() throws {
        let (root, db) = JournalScaleFixture.copy(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        timed("full reload()") { vm.reload() }
        let target = try #require(vm.entries.first { !$0.isPinned && !$0.isHidden })
        timed("togglePin") { vm.togglePin(target) }
        timed("reload after pin") { vm.reload() }
        #expect(vm.entries.first?.id == target.id || vm.entries.first?.isPinned == true)
        let fav = try #require(vm.entries.first { $0.id == target.id })
        timed("toggleFavorite") { vm.toggleFavorite(fav) }
        let arch = try #require(vm.entries.first { $0.id == target.id })
        timed("toggleArchive") { vm.toggleArchive(arch) }
        #expect(vm.archivedEntries.contains { $0.id == target.id })
        let hide = try #require(vm.entries.first { !$0.isHidden && !$0.isPinned })
        timed("toggleHidden") { vm.toggleHidden(hide) }
        #expect(vm.hiddenEntries.contains { $0.id == hide.id })
        let trash = try #require(vm.entries.first { !$0.isPinned })
        timed("deleteEntry (trash)") { vm.deleteEntry(trash) }
        #expect(vm.trashedEntries.contains { $0.id == trash.id })
        let back = try #require(vm.trashedEntries.first { $0.id == trash.id })
        timed("restoreFromTrash") { vm.restoreFromTrash(back) }
        #expect(vm.entries.contains { $0.id == trash.id })
    }

    func search() throws {
        let (root, db) = JournalScaleFixture.copy(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        defer { vm.searchText = ""; vm.refreshQuery() }
        // A visible (not hidden) entry near 42% of the journal; its unique
        // marker word must find exactly it.
        let start = count * 4_242 / 10_000
        let probe = try #require((start..<count).first { index in
            vm.entries.contains { $0.id == String(format: "w1data-%05d", index) && !$0.isHidden }
        })
        vm.searchText = "marker\(probe)x"
        timed("search keystroke (unique body word)") { vm.refreshQuery() }
        #expect(vm.searchResults?.map(\.id) == [String(format: "w1data-%05d", probe)])
        vm.searchText = "rain coffee"
        timed("search keystroke (two common words)") { vm.refreshQuery() }
        #expect((vm.searchResults?.count ?? 0) > count / 10)
        vm.searchText = "zzzznotthere"
        timed("search keystroke (no hit)") { vm.refreshQuery() }
        #expect(vm.searchResults?.isEmpty == true)
    }

    func tagRename() {
        let (root, db) = JournalScaleFixture.copy(count: count)
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let before = vm.allTags.first { $0.tag == "gratitude" }?.count ?? 0
        #expect(before > 0)
        timed("tag rename (gratitude → thanks)") { vm.renameTagTree("gratitude", to: "thanks") }
        #expect(vm.allTags.first { $0.tag == "thanks" }?.count == before)
        #expect(!vm.allTags.contains { $0.tag == "gratitude" })
    }
}

// MARK: - Default run: 500 entries, behaviour only

@Suite("Journal scale: fixture shape and mutations at 500 entries", .serialized)
@MainActor
struct JournalScaleCorrectnessTests {
    private let checks = JournalScaleChecks(count: 500, budget: { _ in nil })

    @Test("the fixture holds every scope") func fixtureShape() { checks.fixtureShape() }
    @Test("initial load matches every scope") func initialLoad() { checks.initialLoad() }
    @Test("reload and single-entry mutations") func mutations() throws { try checks.mutations() }
    @Test("search keystrokes") func search() throws { try checks.search() }
    @Test("tag rename") func tagRename() { checks.tagRename() }
}

// MARK: - Opt-in: 10,000 entries with budgets

@Suite("Journal scale: 10,000 entries stay fast", .serialized,
       .enabled(if: JournalScaleFixture.scaleTestsEnabled, "set OJ_SCALE_TESTS=1 (CI runs it as its own step)"))
@MainActor
struct JournalScaleTests {
    /// Wall-clock budgets (ms) at 10k entries. Measured 2026-12 on an M-series
    /// Mac under a parallel load at 1/6 to 1/12 of these (load 340-470, reload
    /// 100-130, one mutation 50-65, search keystroke 80-200, tag rename
    /// 570-630 ms); the slack covers slower CI runners. TSan widens them 5x.
    static let budgets: [String: Int] = [
        "VM initial load": 4_000,
        "full reload()": 1_500,
        "reload after pin": 1_500,
        "togglePin": 750,
        "toggleFavorite": 750,
        "toggleArchive": 750,
        "toggleHidden": 750,
        "deleteEntry (trash)": 750,
        "restoreFromTrash": 750,
        "search keystroke (unique body word)": 2_000,
        "search keystroke (two common words)": 2_000,
        "search keystroke (no hit)": 2_000,
        "tag rename (gratitude → thanks)": 5_000,
    ]

    private let checks = JournalScaleChecks(count: JournalScaleFixture.entryCount) { label in
        JournalScaleTests.budgets[label].map { PerfBudget.milliseconds($0) }
    }

    @Test("the fixture really holds 10k entries across every scope", .timeLimit(.minutes(5)))
    func fixtureShape() { checks.fixtureShape() }

    @Test("initial load", .timeLimit(.minutes(5)))
    func initialLoad() { checks.initialLoad() }

    @Test("reload and single-entry mutations", .timeLimit(.minutes(5)))
    func mutations() throws { try checks.mutations() }

    @Test("search keystrokes", .timeLimit(.minutes(5)))
    func search() throws { try checks.search() }

    @Test("tag rename", .timeLimit(.minutes(5)))
    func tagRename() { checks.tagRename() }
}
