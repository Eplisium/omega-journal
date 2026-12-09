import Foundation
import SwiftUI
import OmegaJournalCore

// MARK: - Reflection data for Insights (privacy-scoped)
//
// Every function here reads `scopedAnalyticsEntries` / `reflectionEntries`, which already exclude
// hidden entries unless the user opted in AND is biometrically unlocked.

nonisolated struct ThemeSnapshot: Equatable, Sendable {
    var keywords: [KeywordCount] = []
    /// -1…1 average NLTagger sentiment, nil when nothing could be scored.
    var averageSentiment: Double?
    var positiveDays = 0
    var negativeDays = 0
    var analyzedEntries = 0

    init() {}

    init(_ summary: TextInsights.ThemeSummary) {
        keywords = summary.keywords
        averageSentiment = summary.averageSentiment
        positiveDays = summary.positiveEntries
        negativeDays = summary.negativeEntries
        analyzedEntries = summary.analyzedEntries
    }

    /// Entries read for themes: the most recent ones.
    static let entryLimit = 300

    /// Runs the NaturalLanguage pass OFF the main actor. It costs about 2 ms
    /// per entry, and Insights used to run it on the main thread every time
    /// the period changed: a visible stall that grew with the journal.
    /// Returns nil when the surrounding task was cancelled (the period or the
    /// entries changed again), so a stale answer is never shown.
    @concurrent static func compute(texts: [String]) async -> ThemeSnapshot? {
        TextInsights.themeSummary(of: texts, isCancelled: { Task.isCancelled }).map(ThemeSnapshot.init)
    }
}

/// The last few theme results, so returning to Insights or to a period
/// already looked at shows its themes at once instead of re-reading every
/// entry. Keyed by the content fingerprint of the included entries AND by
/// whether private entries were readable, so a result derived while unlocked
/// can never answer for the locked scope.
struct InsightsThemeCache {
    struct Key: Hashable {
        let fingerprint: Int
        let privateLocked: Bool
    }

    static let capacity = 6
    private var values: [Key: ThemeSnapshot] = [:]
    /// Oldest first.
    private var order: [Key] = []

    func value(for key: Key) -> ThemeSnapshot? { values[key] }

    mutating func store(_ snapshot: ThemeSnapshot, for key: Key) {
        if values.updateValue(snapshot, forKey: key) == nil { order.append(key) }
        while order.count > Self.capacity { values[order.removeFirst()] = nil }
    }
}

struct CheckinCorrelationRow: Identifiable, Equatable {
    let id: String
    let name: String
    let result: CorrelationResult
}

struct HabitInsightRow: Identifiable, Equatable {
    let id: String
    let name: String
    let streak: Int
    let rate30: Double
    let moodDone: Double?
    let moodNotDone: Double?
}

extension JournalViewModel {
    func moodSamples(_ source: [JournalEntry]) -> [(date: Date, mood: Int)] {
        source.map { ($0.createdAt, $0.mood.rawValue) }
    }

    /// Average mood per weekday for the scoped entries.
    func weekdayMood(for source: [JournalEntry]) -> [WeekdayMood] {
        CheckinStats.moodByWeekday(moodSamples(source))
    }

    /// Tags that go with happier / lower days.
    func tagMood(for source: [JournalEntry]) -> [TagMood] {
        CheckinStats.moodByTag(source.map { ($0.mood.rawValue, $0.tags) })
    }

    /// What the theme pass reads: title + body of the most recent entries.
    func themeTexts(for source: [JournalEntry]) -> [String] {
        source.sorted { $0.createdAt > $1.createdAt }.prefix(ThemeSnapshot.entryLimit)
            .map { [$0.title, $0.body].filter { !$0.isEmpty }.joined(separator: ". ") }
    }

    /// On-device NaturalLanguage themes + sentiment, synchronously (tests,
    /// tools). Views use `ThemeSnapshot.compute(texts:)`, which runs off the
    /// main actor.
    func themeSnapshot(for source: [JournalEntry]) -> ThemeSnapshot {
        TextInsights.themeSummary(of: themeTexts(for: source)).map(ThemeSnapshot.init) ?? ThemeSnapshot()
    }

    func themeCacheKey(fingerprint: Int) -> InsightsThemeCache.Key {
        InsightsThemeCache.Key(fingerprint: fingerprint, privateLocked: hiddenLocked)
    }

    /// Mood vs each check-in metric (sleep, energy, stress, custom).
    func checkinCorrelations(for source: [JournalEntry], store: CheckinStore) -> [CheckinCorrelationRow] {
        let mood = CheckinStats.dailyMood(moodSamples(source))
        return store.metrics.compactMap { m in
            guard let r = CheckinStats.correlation(metricValues: store.series(m.id), dailyMood: mood) else { return nil }
            return CheckinCorrelationRow(id: m.id, name: m.name.lowercased(), result: r)
        }
        .sorted { abs($0.result.r) > abs($1.result.r) }
    }

    func habitInsights(for source: [JournalEntry], store: CheckinStore) -> [HabitInsightRow] {
        let mood = CheckinStats.dailyMood(moodSamples(source))
        return store.habits.map { h in
            let done = store.habitLog[h.id] ?? []
            let split = HabitStats.moodWithHabit(doneDays: done, dailyMood: mood)
            return HabitInsightRow(id: h.id, name: h.name, streak: store.streak(h.id),
                                   rate30: HabitStats.completionRate(doneDays: done, days: 30, today: Date()),
                                   moodDone: split.done, moodNotDone: split.notDone)
        }
    }

    func streakRuns(for source: [JournalEntry]) -> [StreakRun] {
        StreakHistory.runs(days: Set(source.map { Calendar.current.startOfDay(for: $0.createdAt) }))
    }

    // MARK: Year in review

    func yearReview(year: Int) -> YearReview {
        // Year in review follows the same privacy scope as every other reflective surface.
        let src = reflectionEntries(period: .allTime)
        return YearReviewBuilder.build(year: year, entries: src.map {
            YearReviewEntry(title: $0.title, wordCount: $0.wordCount, mood: $0.mood.rawValue, tags: $0.tags,
                            createdAt: $0.createdAt, isFavorite: $0.isFavorite)
        })
    }

    var yearReviewYears: [Int] {
        YearReviewBuilder.availableYears(reflectionEntries(period: .allTime).map {
            YearReviewEntry(title: $0.title, wordCount: $0.wordCount, mood: $0.mood.rawValue, tags: $0.tags, createdAt: $0.createdAt)
        })
    }

    // MARK: On This Day v2

    /// Memories from this month/day, grouped by year (newest first). Respects the hidden-entry scope.
    var onThisDayByYear: [OnThisDayYear<JournalEntry>] {
        OnThisDayGrouping.group(reflectiveEntries(), date: { $0.createdAt })
    }

    // MARK: Weekly / monthly review → entry

    func reviewDraft(_ period: ReviewPeriod, reference: Date = Date()) -> ReviewDraft {
        // Hidden entries never feed a review draft; reviews are saved as normal (visible) entries.
        let src = entries.filter { !$0.isHidden }.map {
            ReviewEntry(title: $0.title, body: $0.body, mood: $0.mood.rawValue, tags: $0.tags,
                        createdAt: $0.createdAt, isFavorite: $0.isFavorite, isPinned: $0.isPinned, isHidden: false)
        }
        return ReviewGenerator.draft(period: period, entries: src, reference: reference)
    }

    /// One click: creates (and opens) an entry containing the generated review. Idempotent per
    /// period: a review with the same title is opened instead of duplicated.
    @discardableResult
    func saveReviewAsEntry(_ period: ReviewPeriod, reference: Date = Date()) -> JournalEntry {
        let draft = reviewDraft(period, reference: reference)
        let bare = draft.body.hasPrefix("# \(draft.title)") ? String(draft.body.dropFirst(draft.title.count + 2)).trimmingCharacters(in: .whitespacesAndNewlines) : draft.body
        if let existing = entries.first(where: { $0.title == draft.title && $0.tags.contains("review") }) {
            select(existing)
            showToast("Opened your existing \(period == .week ? "weekly" : "monthly") review")
            return existing
        }
        let entry = createEntry(title: draft.title, body: bare, tags: ["review"])
        showToast("Saved \(draft.title)")
        return entry
    }
}
