import Foundation

// MARK: - Smart Insights statistics (pure, calendar-injectable)
//
// The maths behind Insights' "smart" sections: mood by weekday, mood vs
// check-in metrics, tags and mood, habits and streak history. It used to live
// in a JournalViewModel extension under Views/ and read `Calendar.current`
// implicitly; it is now plain functions over value records, so it is unit
// testable without the app and can run off the main actor.

/// The only fields of an entry the smart sections read. Never a title or body.
public struct SmartInsightsRecord: Equatable, Hashable, Sendable {
    public let date: Date
    /// Mood level 1…5.
    public let mood: Int
    public let tags: [String]

    public init(date: Date, mood: Int, tags: [String]) {
        self.date = date
        self.mood = mood
        self.tags = tags
    }
}

/// One check-in metric with its values (day key → value).
public struct SmartInsightsMetricSeries: Equatable, Sendable {
    public let id: String
    public let name: String
    public let values: [String: Double]

    public init(id: String, name: String, values: [String: Double]) {
        self.id = id
        self.name = name
        self.values = values
    }
}

/// One habit with the day keys it was done on.
public struct SmartInsightsHabitLog: Equatable, Sendable {
    public let id: String
    public let name: String
    public let doneDays: Set<String>

    public init(id: String, name: String, doneDays: Set<String>) {
        self.id = id
        self.name = name
        self.doneDays = doneDays
    }
}

/// Mood vs one check-in metric.
public struct CheckinCorrelationRow: Identifiable, Equatable, Sendable {
    public let id: String
    /// Lower-cased metric name, ready for `CorrelationResult.sentence(metric:)`.
    public let name: String
    public let result: CorrelationResult

    public init(id: String, name: String, result: CorrelationResult) {
        self.id = id
        self.name = name
        self.result = result
    }
}

/// One habit row: streak, 30-day completion and mood on done / not-done days.
public struct HabitInsightRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let streak: Int
    public let rate30: Double
    public let moodDone: Double?
    public let moodNotDone: Double?

    public init(id: String, name: String, streak: Int, rate30: Double, moodDone: Double?, moodNotDone: Double?) {
        self.id = id
        self.name = name
        self.streak = streak
        self.rate30 = rate30
        self.moodDone = moodDone
        self.moodNotDone = moodNotDone
    }
}

public enum SmartInsightsStats {
    /// Sleep hours at or above which a day counts as well rested.
    public static let restedSleepHours: Double = 7

    public static func moodSamples(_ records: [SmartInsightsRecord]) -> [(date: Date, mood: Int)] {
        records.map { ($0.date, $0.mood) }
    }

    /// Average mood per local day (day key → mean).
    public static func dailyMood(_ records: [SmartInsightsRecord], calendar: Calendar) -> [String: Double] {
        CheckinStats.dailyMood(moodSamples(records), calendar: calendar)
    }

    /// Average mood for each weekday (1 = Sunday … 7 = Saturday).
    public static func weekdayMood(_ records: [SmartInsightsRecord], calendar: Calendar) -> [WeekdayMood] {
        CheckinStats.moodByWeekday(moodSamples(records), calendar: calendar)
    }

    /// Tags that go with happier / lower days (tags on at least 3 entries).
    public static func tagMood(_ records: [SmartInsightsRecord]) -> [TagMood] {
        CheckinStats.moodByTag(records.map { ($0.mood, $0.tags) })
    }

    /// Mood vs each check-in metric, strongest correlation first; metrics
    /// with too few paired days are left out.
    public static func correlations(_ records: [SmartInsightsRecord], metrics: [SmartInsightsMetricSeries],
                                    calendar: Calendar) -> [CheckinCorrelationRow] {
        let mood = dailyMood(records, calendar: calendar)
        return metrics.compactMap { metric in
            guard let r = CheckinStats.correlation(metricValues: metric.values, dailyMood: mood) else { return nil }
            return CheckinCorrelationRow(id: metric.id, name: metric.name.lowercased(), result: r)
        }
        .sorted { abs($0.result.r) > abs($1.result.r) }
    }

    /// Mood on well-rested days vs the rest; nil unless both sides have data.
    public static func sleepSplit(_ records: [SmartInsightsRecord], sleepValues: [String: Double],
                                  calendar: Calendar) -> MoodSplit? {
        let split = CheckinStats.moodSplit(metricValues: sleepValues, dailyMood: dailyMood(records, calendar: calendar),
                                           threshold: restedSleepHours)
        guard split.highAverage != nil, split.lowAverage != nil else { return nil }
        return split
    }

    /// Streak, 30-day completion and mood split for each habit, in input order.
    public static func habitRows(_ records: [SmartInsightsRecord], habits: [SmartInsightsHabitLog],
                                 today: Date, calendar: Calendar) -> [HabitInsightRow] {
        let mood = dailyMood(records, calendar: calendar)
        return habits.map { habit in
            let split = HabitStats.moodWithHabit(doneDays: habit.doneDays, dailyMood: mood)
            return HabitInsightRow(
                id: habit.id, name: habit.name,
                streak: HabitStats.currentStreak(doneDays: habit.doneDays, today: today, calendar: calendar),
                rate30: HabitStats.completionRate(doneDays: habit.doneDays, days: 30, today: today, calendar: calendar),
                moodDone: split.done, moodNotDone: split.notDone
            )
        }
    }

    /// Runs of consecutive writing days, longest first.
    public static func streakRuns(_ records: [SmartInsightsRecord], calendar: Calendar) -> [StreakRun] {
        StreakHistory.runs(days: Set(records.map { calendar.startOfDay(for: $0.date) }), calendar: calendar)
    }
}

// MARK: - Snapshot

/// Everything the smart Insights sections show, derived once from value
/// inputs. Cache it under a key that covers the entries, the check-in data,
/// the privacy scope and the day — never derive it inside a view body.
public struct SmartInsightsSnapshot: Equatable, Sendable {
    /// Rows shown in "Tags and mood".
    public static let tagLimit = 6
    /// Rows shown in "Streak history".
    public static let streakLimit = 5

    public var weekdayMood: [WeekdayMood]
    /// Short weekday names, index 0 = Sunday (the calendar's own symbols).
    public var weekdaySymbols: [String]
    public var correlations: [CheckinCorrelationRow]
    public var sleepSplit: MoodSplit?
    public var tagMood: [TagMood]
    public var habits: [HabitInsightRow]
    public var streakRuns: [StreakRun]

    public init(weekdayMood: [WeekdayMood] = [], weekdaySymbols: [String] = [],
                correlations: [CheckinCorrelationRow] = [], sleepSplit: MoodSplit? = nil,
                tagMood: [TagMood] = [], habits: [HabitInsightRow] = [], streakRuns: [StreakRun] = []) {
        self.weekdayMood = weekdayMood
        self.weekdaySymbols = weekdaySymbols
        self.correlations = correlations
        self.sleepSplit = sleepSplit
        self.tagMood = tagMood
        self.habits = habits
        self.streakRuns = streakRuns
    }

    public static func make(records: [SmartInsightsRecord], metrics: [SmartInsightsMetricSeries],
                            sleepValues: [String: Double], habits: [SmartInsightsHabitLog],
                            today: Date, calendar: Calendar) -> SmartInsightsSnapshot {
        SmartInsightsSnapshot(
            weekdayMood: SmartInsightsStats.weekdayMood(records, calendar: calendar),
            weekdaySymbols: calendar.shortWeekdaySymbols,
            correlations: SmartInsightsStats.correlations(records, metrics: metrics, calendar: calendar),
            sleepSplit: SmartInsightsStats.sleepSplit(records, sleepValues: sleepValues, calendar: calendar),
            tagMood: Array(SmartInsightsStats.tagMood(records).prefix(tagLimit)),
            habits: SmartInsightsStats.habitRows(records, habits: habits, today: today, calendar: calendar),
            streakRuns: Array(SmartInsightsStats.streakRuns(records, calendar: calendar).prefix(streakLimit))
        )
    }

    /// Whether "Mood by weekday" has anything to draw.
    public var hasWeekdayMood: Bool { weekdayMood.contains { $0.averageMood != nil } }
}
