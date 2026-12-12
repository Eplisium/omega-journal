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
///
/// It also memoises the page's derived values (the VM's only Insights cache
/// slot, `@ObservationIgnored`): the last few `InsightsSnapshot`s and
/// `SmartInsightsSnapshot`s and the heatmap habit overlay, each under a key
/// that covers everything it reads plus the lock state. Unrelated VM changes
/// and period switches back to a period already shown reuse the same values.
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

    // MARK: Derived-value memo

    var snapshots = InsightsMemo<InsightsSnapshotKey, InsightsSnapshot>(capacity: 4)
    var smart = InsightsMemo<SmartInsightsKey, SmartInsightsSnapshot>(capacity: 4)
    var habitCompletion = InsightsMemo<Int, [Date: Double]>(capacity: 1)
    /// The snapshot most recently handed to the page. Drill-through and hover
    /// callbacks read it, so a section that skipped a redraw never acts on
    /// the values it captured earlier.
    var latestSnapshot: InsightsSnapshot?
}

/// A tiny least-recently-stored memo.
struct InsightsMemo<Key: Hashable, Value> {
    let capacity: Int
    private var values: [Key: Value] = [:]
    /// Oldest first.
    private var order: [Key] = []
    /// How many values were computed (not served from the memo); a test seam.
    private(set) var misses = 0

    init(capacity: Int) { self.capacity = max(1, capacity) }

    mutating func value(for key: Key, orMake make: () -> Value) -> Value {
        if let hit = values[key] { return hit }
        let made = make()
        misses += 1
        if values.updateValue(made, forKey: key) == nil { order.append(key) }
        while order.count > capacity { values[order.removeFirst()] = nil }
        return made
    }
}

/// Everything an `InsightsSnapshot` reads from the ViewModel.
struct InsightsSnapshotKey: Hashable {
    let period: AnalyticsPeriod
    /// Effective (auth-gated) visibility, not the stored preference.
    let visibility: AnalyticsVisibility
    let privateLocked: Bool
    /// Start of the reference day: periods, streaks and "today" are day-based.
    let day: Date
    /// Ids, dates, privacy flags, moods, titles and edit times of the whole
    /// active journal.
    let journal: Int
}

/// Everything a `SmartInsightsSnapshot` reads.
struct SmartInsightsKey: Hashable {
    /// `InsightsSnapshot.contentFingerprint` of the scoped entries.
    let content: Int
    let visibility: AnalyticsVisibility
    let privateLocked: Bool
    let day: Date
    let checkins: Int
}

extension CheckinStore {
    /// Every metric with its loaded values, for `SmartInsightsStats`.
    var smartInsightsMetrics: [SmartInsightsMetricSeries] {
        metrics.map { SmartInsightsMetricSeries(id: $0.id, name: $0.name, values: series($0.id)) }
    }

    /// Every habit with the days it was done, for `SmartInsightsStats`.
    var smartInsightsHabits: [SmartInsightsHabitLog] {
        habits.map { SmartInsightsHabitLog(id: $0.id, name: $0.name, doneDays: habitLog[$0.id] ?? []) }
    }

    /// Changes whenever a metric, habit, value or habit tick changes. Reading
    /// it in a view body also makes that view follow check-in edits.
    var smartInsightsFingerprint: Int {
        var hasher = Hasher()
        hasher.combine(metrics)
        hasher.combine(habits)
        hasher.combine(values)
        hasher.combine(habitLog)
        return hasher.finalize()
    }
}

extension JournalViewModel {
    // Thin wrappers over `SmartInsightsStats` (OmegaJournalCore) in the
    // user's current calendar. The maths lives in Core.

    /// The fields the smart sections read (date, mood, tags), never text.
    nonisolated static func smartInsightsRecords(_ source: [JournalEntry]) -> [SmartInsightsRecord] {
        source.map { SmartInsightsRecord(date: $0.createdAt, mood: $0.mood.rawValue, tags: $0.tags) }
    }

    func moodSamples(_ source: [JournalEntry]) -> [(date: Date, mood: Int)] {
        SmartInsightsStats.moodSamples(Self.smartInsightsRecords(source))
    }

    /// Average mood per weekday for the scoped entries.
    func weekdayMood(for source: [JournalEntry]) -> [WeekdayMood] {
        SmartInsightsStats.weekdayMood(Self.smartInsightsRecords(source), calendar: .current)
    }

    /// Tags that go with happier / lower days.
    func tagMood(for source: [JournalEntry]) -> [TagMood] {
        SmartInsightsStats.tagMood(Self.smartInsightsRecords(source))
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
        SmartInsightsStats.correlations(Self.smartInsightsRecords(source), metrics: store.smartInsightsMetrics,
                                        calendar: .current)
    }

    func habitInsights(for source: [JournalEntry], store: CheckinStore) -> [HabitInsightRow] {
        SmartInsightsStats.habitRows(Self.smartInsightsRecords(source), habits: store.smartInsightsHabits,
                                     today: Date(), calendar: .current)
    }

    func streakRuns(for source: [JournalEntry]) -> [StreakRun] {
        SmartInsightsStats.streakRuns(Self.smartInsightsRecords(source), calendar: .current)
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
