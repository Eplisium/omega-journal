import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Insights used to run its NaturalLanguage theme pass on the main thread on
/// every period change, and its mood chart crashed the packaged app on a
/// period switch. These guard the replacements.
@Suite("Insights themes: one pass, off the main thread, cached")
struct InsightsThemePerformanceTests {
    private static let texts = [
        "I went to the garden today and planted tomatoes in the garden. It was a wonderful, happy day.",
        "The garden needs water. My sister visited the garden with her dog.",
        "Worked on the project at the office. The project deadline is close and I hate this awful stress.",
        "",
    ]

    @Test("the one-pass summary gives the same numbers as the separate calls")
    func summaryMatchesSeparateCalls() throws {
        let summary = try #require(TextInsights.themeSummary(of: Self.texts, keywordLimit: 24))
        #expect(summary.keywords == TextInsights.topKeywords(in: Self.texts, limit: 24))
        #expect(summary.keywords.first?.word == "garden")

        let scores = Self.texts.compactMap { TextInsights.sentiment(of: $0) }
        #expect(summary.analyzedEntries == scores.count)
        #expect(summary.analyzedEntries == 3)   // the empty text is not scored
        #expect(summary.averageSentiment == scores.reduce(0, +) / Double(scores.count))
        #expect(summary.positiveEntries == scores.filter { TextInsights.band($0) == .positive }.count)
        #expect(summary.negativeEntries == scores.filter { TextInsights.band($0) == .negative }.count)
    }

    @Test("nothing to read gives an empty summary, not a cancelled one")
    func emptyInput() throws {
        let summary = try #require(TextInsights.themeSummary(of: []))
        #expect(summary == TextInsights.ThemeSummary())
    }

    @Test("a cancelled pass stops reading and returns nothing")
    func cancellationStopsEarly() {
        var asked = 0
        let summary = TextInsights.themeSummary(of: Self.texts, isCancelled: {
            asked += 1
            return asked > 2    // cancelled while the third text is next
        })
        #expect(summary == nil)
        #expect(asked == 3)     // the fourth text was never looked at
    }

    @Test("the async pass equals the synchronous one, and a cancelled task shows nothing")
    func asyncPass() async {
        let fresh = await ThemeSnapshot.compute(texts: Self.texts)
        #expect(fresh == TextInsights.themeSummary(of: Self.texts).map(ThemeSnapshot.init))
        #expect(fresh?.analyzedEntries == 3)

        // Created on the main actor, so it cannot start before cancel() ran.
        let cancelled = Task { await ThemeSnapshot.compute(texts: Self.texts) }
        cancelled.cancel()
        #expect(await cancelled.value == nil)
    }

    @Test("themes read title and body of the most recent entries only")
    func themeTextsAreBounded() throws {
        TestSharedEnvironment.pin()
        let vm = JournalViewModel()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let entries: [JournalEntry] = (0..<(ThemeSnapshot.entryLimit + 5)).map { index in
            var entry = JournalEntry.new()
            entry.title = "T\(index)"
            entry.body = index == 3 ? "" : "body \(index)"
            entry.createdAt = base.addingTimeInterval(Double(index) * 86_400)
            return entry
        }
        let texts = vm.themeTexts(for: entries.shuffled())
        #expect(texts.count == ThemeSnapshot.entryLimit)
        #expect(texts.first == "T\(ThemeSnapshot.entryLimit + 4). body \(ThemeSnapshot.entryLimit + 4)")   // newest first
        #expect(texts.last == "T5. body 5")     // the five oldest are left out
        #expect(vm.themeTexts(for: [entries[3]]) == ["T3"])
        #expect(vm.themeSnapshot(for: []) == ThemeSnapshot())
    }

    @Test("the cache answers for the same entries and lock state only, and stays small")
    func cacheKeysAndEviction() {
        var cache = InsightsThemeCache()
        var locked = ThemeSnapshot(); locked.analyzedEntries = 1
        var unlocked = ThemeSnapshot(); unlocked.analyzedEntries = 2
        let lockedKey = InsightsThemeCache.Key(fingerprint: 7, privateLocked: true)
        let unlockedKey = InsightsThemeCache.Key(fingerprint: 7, privateLocked: false)
        cache.store(locked, for: lockedKey)
        #expect(cache.value(for: lockedKey) == locked)
        // Same entries, other lock state: never answered from the locked result (or the reverse).
        #expect(cache.value(for: unlockedKey) == nil)
        cache.store(unlocked, for: unlockedKey)
        #expect(cache.value(for: lockedKey) == locked)
        #expect(cache.value(for: unlockedKey) == unlocked)
        #expect(cache.value(for: InsightsThemeCache.Key(fingerprint: 8, privateLocked: true)) == nil)

        // Storing again replaces in place; the oldest entries leave first.
        cache.store(unlocked, for: lockedKey)
        #expect(cache.value(for: lockedKey) == unlocked)
        for fingerprint in 100..<(100 + InsightsThemeCache.capacity - 1) {
            cache.store(locked, for: InsightsThemeCache.Key(fingerprint: fingerprint, privateLocked: true))
        }
        #expect(cache.value(for: lockedKey) == nil)       // oldest: evicted
        #expect(cache.value(for: unlockedKey) == unlocked)
        cache.store(locked, for: InsightsThemeCache.Key(fingerprint: 999, privateLocked: true))
        #expect(cache.value(for: unlockedKey) == nil)
        #expect(cache.value(for: InsightsThemeCache.Key(fingerprint: 999, privateLocked: true)) == locked)
    }

    @Test("the view model keys the cache by the current lock state")
    func cacheKeyFollowsLockState() {
        TestSharedEnvironment.pin()
        let vm = JournalViewModel()
        let key = vm.themeCacheKey(fingerprint: 42)
        #expect(key.fingerprint == 42)
        #expect(key.privateLocked == vm.hiddenLocked)
    }

    @Test("charts use shape symbols, never view symbols")
    func noViewSymbolsInCharts() throws {
        // `.symbol { view }` goes through a SwiftUI Canvas inside Charts; in the
        // packaged app (linked against the current SDK) it trapped with "child
        // view IDs must be unique" when the plotted weeks changed. Not
        // reproducible from this test binary, so the spelling is what is checked.
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.range(of: #"\.symbol\s*(\([^)]*\))?\s*\{"#, options: .regularExpression) != nil {
                offenders.append(url.lastPathComponent)
            }
        }
        #expect(scanned > 100)
        #expect(offenders.isEmpty, "view-builder chart symbols in \(offenders)")
    }
}
