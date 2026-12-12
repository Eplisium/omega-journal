import Foundation
import SwiftUI
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Stats

    var moodThisWeek: [Mood: Int] {
        let w = Date().addingTimeInterval(-7 * 24 * 3600)
        var c: [Mood: Int] = [:]
        for e in entries where e.createdAt >= w { c[e.mood, default: 0] += 1 }
        return c
    }
    /// Entries whose body-derived stats (words, reading time) may be shown:
    /// while hidden entries are locked they contribute title/mood/date only.
    var bodyStatsEntries: [JournalEntry] {
        isSessionUnlocked ? entries : entries.filter { !$0.isHidden }
    }
    var totalWordCount: Int { bodyStatsEntries.reduce(0) { $0 + $1.wordCount } }
    var averageMood: Double { entries.isEmpty ? 0 : Double(entries.reduce(0) { $0 + $1.mood.rawValue }) / Double(entries.count) }
    var entriesThisWeek: Int { libraryCounts.thisWeek }

    /// "This Week" = the last 7 days up to the end of today. Future-dated
    /// entries are excluded so they never count as recent writing; the list
    /// (`EntryListView.displayed`) and the sidebar badge share this predicate.
    nonisolated static func isInThisWeekWindow(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        thisWeekWindow(now: now, calendar: calendar).contains(date)
    }

    nonisolated static func thisWeekWindow(now: Date = Date(), calendar: Calendar = .current) -> Range<Date> {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(24 * 3600)
        return now.addingTimeInterval(-7 * 24 * 3600)..<endOfToday
    }
    var favoriteCount: Int { libraryCounts.favorites }
    /// Per-mood counts of active entries (sidebar badges).
    var moodCounts: [Mood: Int] { libraryCounts.moods }

    /// Recomputes the sidebar badge counts; assigns only when one changed.
    /// Runs on every change of `entries` and at midnight ("This Week").
    func refreshLibraryCounts(now: Date = Date()) {
        let counts = LibraryCounts(entries, now: now)
        if counts != libraryCounts { libraryCounts = counts }
    }
    var hiddenCount: Int { hiddenEntries.count }

    /// Distinct calendar days with an active entry (cache: `writingDaysCache`).
    var writingDays: Set<Date> {
        let key = [Double(entries.count), entries.reduce(0) { $0 + $1.createdAt.timeIntervalSince1970 }]
        if let cache = writingDaysCache, cache.key == key { return cache.days }
        let cal = Calendar.current
        let days = Set(entries.map { cal.startOfDay(for: $0.createdAt) })
        writingDaysCache = (key, days)
        return days
    }

    /// Non-punitive streak: see `StreakCalculator` (one rest day per 7 is
    /// forgiven; weekly-goal mode counts weeks that hit the target).
    /// Writing days up to and including `reference`'s day. Future-dated entries
    /// are planned, not written, so they must never extend a streak record.
    nonisolated static func pastWritingDays(_ days: Set<Date>, relativeTo reference: Date = Date(),
                                            calendar: Calendar = .current) -> Set<Date> {
        let today = calendar.startOfDay(for: reference)
        return Set(days.map { calendar.startOfDay(for: $0) }.filter { $0 <= today })
    }

    /// Streak math over past writing days only (see `pastWritingDays`).
    nonisolated static func reflectiveStreakSummary(writingDays: Set<Date>, mode: StreakMode, weeklyTarget: Int = 3,
                                                    relativeTo reference: Date = Date(),
                                                    calendar: Calendar = .current) -> StreakSummary {
        StreakCalculator.summary(writingDays: pastWritingDays(writingDays, relativeTo: reference, calendar: calendar),
                                 mode: mode, weeklyTarget: weeklyTarget, today: reference, calendar: calendar)
    }

    var streakSummary: StreakSummary {
        GoalManager.shared.streakSummary(writingDays: Self.pastWritingDays(writingDays))
    }
    var writingStreak: Int { streakSummary.current }
    var longestStreak: Int { streakSummary.longest }
    var streakUnit: String { streakSummary.unit }
    /// Gentle "welcome back" copy, owned by Core so all views share one voice.
    var welcomeBackMessage: String { StreakCopy.welcomeBack(daysAway: streakSummary.daysSinceLastEntry) }

    var entriesThisMonth: Int {
        let cal = Calendar.current
        let now = Date()
        guard let start = cal.dateInterval(of: .month, for: now)?.start,
              let endOfToday = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) else { return 0 }
        return entries.filter { $0.createdAt >= start && $0.createdAt < endOfToday }.count
    }

    var averageWordsPerEntry: Int {
        let source = bodyStatsEntries
        return source.isEmpty ? 0 : source.reduce(0) { $0 + $1.wordCount } / source.count
    }

    var totalReadingTime: String {
        let total = bodyStatsEntries.reduce(0) { $0 + $1.readingMinutes }
        if total < 60 { return "\(total) min" }
        return "\(total / 60)h \(total % 60)m"
    }

    /// Locked hidden entries keep their date (they still count as a writing
    /// day / weekday) but never reveal their word count.
    private var activitySamples: [ActivitySample] {
        let unlocked = isSessionUnlocked
        return entries.map { ActivitySample(date: $0.createdAt, words: unlocked || !$0.isHidden ? $0.wordCount : 0) }
    }

    /// The weekday the user journals on most, e.g. "Sunday".
    var mostProductiveDay: String {
        ActivityStats.mostProductiveWeekday(activitySamples) ?? "—"
    }

    /// The hour of day the user writes most often, e.g. "9 PM".
    var mostProductiveHour: String {
        ActivityStats.mostProductiveHour(activitySamples).map(ActivityStats.hourLabel) ?? "—"
    }

    /// Words written per day over the last `days`, for the writing-volume chart.
    func wordsPerDay(days: Int = 30) -> [WordPoint] {
        ActivityStats.wordsPerDay(activitySamples, days: days).map { WordPoint(date: $0.date, words: $0.words) }
    }

    /// Entry counts per weekday (Sun…Sat) for the weekday-rhythm chart.
    var entriesByWeekday: [WeekdayCount] {
        let cal = Calendar.current
        let counts = ActivityStats.countsByWeekday(activitySamples, calendar: cal)
        return (1...7).map { WeekdayCount(weekday: $0, symbol: cal.shortWeekdaySymbols[$0 - 1], count: counts[$0] ?? 0) }
    }
}

/// Sidebar badge counts of the active entries (`JournalViewModel.libraryCounts`).
struct LibraryCounts: Equatable {
    var moods: [Mood: Int] = [:]
    var favorites = 0
    var thisWeek = 0

    init() {}

    init(_ entries: [JournalEntry], now: Date = Date()) {
        let week = JournalViewModel.thisWeekWindow(now: now)
        for e in entries {
            moods[e.mood, default: 0] += 1
            if e.isFavorite { favorites += 1 }
            if week.contains(e.createdAt) { thisWeek += 1 }
        }
    }
}
