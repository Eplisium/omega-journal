import Foundation
import Testing
@testable import OmegaJournalCore

/// Smart Insights maths in Core, over plain records with an injected calendar.
@Suite("Smart Insights statistics (Core)")
nonisolated struct SmartInsightsStatsTests {
    static var utc: Calendar { CheckinStatsTests.cal }
    static func d(_ y: Int, _ m: Int, _ day: Int, hour: Int = 12, calendar: Calendar = utc) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: day, hour: hour))!
    }
    static func rec(_ date: Date, _ mood: Int, _ tags: [String] = []) -> SmartInsightsRecord {
        SmartInsightsRecord(date: date, mood: mood, tags: tags)
    }

    @Test("weekday mood follows the injected calendar's first weekday and time zone")
    func weekdayCalendar() {
        // 2026-01-05 is a Monday. 23:30 UTC is already Tuesday in UTC+2.
        let records = [Self.rec(Self.d(2026, 1, 5, hour: 23), 5)]
        let utcRows = SmartInsightsStats.weekdayMood(records, calendar: Self.utc)
        #expect(utcRows.first?.weekday == 1)  // firstWeekday = Sunday
        #expect(utcRows.first { $0.weekday == 2 }?.averageMood == 5)

        var athens = Self.utc
        athens.timeZone = TimeZone(secondsFromGMT: 2 * 3600)!
        athens.firstWeekday = 2
        let local = SmartInsightsStats.weekdayMood(records, calendar: athens)
        #expect(local.first?.weekday == 2)  // Monday first
        #expect(local.first { $0.weekday == 3 }?.averageMood == 5)
        #expect(local.first { $0.weekday == 2 }?.averageMood == nil)
    }

    @Test("correlations: strongest first, names lower-cased, sparse metrics dropped")
    func correlations() {
        let days = (1...6).map { Self.d(2026, 1, $0) }
        let records = zip(days, [1, 2, 3, 4, 5, 3]).map { Self.rec($0, $1) }
        let keys = days.map { DayKey.string(from: $0, calendar: Self.utc) }
        let sleep = SmartInsightsMetricSeries(id: "sleep", name: "Sleep",
                                              values: Dictionary(uniqueKeysWithValues: zip(keys, [5.0, 6, 7, 8, 9, 7])))
        let stress = SmartInsightsMetricSeries(id: "stress", name: "Stress",
                                               values: Dictionary(uniqueKeysWithValues: zip(keys, [3.0, 1, 4, 2, 5, 1])))
        let sparse = SmartInsightsMetricSeries(id: "energy", name: "Energy", values: [keys[0]: 1, keys[1]: 2])
        let rows = SmartInsightsStats.correlations(records, metrics: [stress, sparse, sleep], calendar: Self.utc)
        #expect(rows.map(\.id) == ["sleep", "stress"])
        #expect(rows.first?.name == "sleep")
        #expect(rows.first.map { $0.result.r > 0.99 } == true)
    }

    @Test("sleep split needs both sides; habit rows use the injected today")
    func sleepAndHabits() {
        let a = Self.d(2026, 3, 1), b = Self.d(2026, 3, 2)
        let records = [Self.rec(a, 5), Self.rec(b, 2)]
        let ka = DayKey.string(from: a, calendar: Self.utc), kb = DayKey.string(from: b, calendar: Self.utc)
        #expect(SmartInsightsStats.sleepSplit(records, sleepValues: [ka: 8], calendar: Self.utc) == nil)
        let split = SmartInsightsStats.sleepSplit(records, sleepValues: [ka: 8, kb: 5], calendar: Self.utc)
        #expect(split?.highAverage == 5 && split?.lowAverage == 2)

        let walk = SmartInsightsHabitLog(id: "h", name: "Walk", doneDays: [ka, kb])
        let rows = SmartInsightsStats.habitRows(records, habits: [walk], today: b, calendar: Self.utc)
        #expect(rows.count == 1)
        #expect(rows[0].streak == 2)
        #expect(rows[0].moodDone == 3.5 && rows[0].moodNotDone == nil)
        #expect(abs(rows[0].rate30 - 2.0 / 30.0) < 1e-9)
        // A week later the streak is gone.
        let later = SmartInsightsStats.habitRows(records, habits: [walk], today: Self.d(2026, 3, 9), calendar: Self.utc)
        #expect(later[0].streak == 0)
    }

    @Test("streak runs bucket by the injected calendar's days")
    func streaks() {
        // 23:00 and 01:00 UTC on consecutive dates: two days in UTC, one day in UTC-3.
        let records = [Self.rec(Self.d(2026, 2, 1, hour: 23), 3), Self.rec(Self.d(2026, 2, 2, hour: 1), 3)]
        #expect(SmartInsightsStats.streakRuns(records, calendar: Self.utc).first?.length == 2)
        var west = Self.utc
        west.timeZone = TimeZone(secondsFromGMT: -3 * 3600)!
        #expect(SmartInsightsStats.streakRuns(records, calendar: west).first?.length == 1)
    }

    @Test("snapshot caps tags and streaks and carries the calendar's weekday names")
    func snapshot() {
        var records: [SmartInsightsRecord] = []
        for tag in 0..<8 {
            for i in 0..<3 { records.append(Self.rec(Self.d(2026, 4, 1 + tag * 3 + i), 1 + (tag % 5), ["t\(tag)"])) }
        }
        // Seven separate one-day runs (every other day in May).
        for i in 0..<7 { records.append(Self.rec(Self.d(2026, 5, 1 + i * 2), 3)) }
        let snap = SmartInsightsSnapshot.make(records: records, metrics: [], sleepValues: [:], habits: [],
                                              today: Self.d(2026, 6, 1), calendar: Self.utc)
        #expect(snap.tagMood.count == SmartInsightsSnapshot.tagLimit)
        #expect(snap.streakRuns.count == SmartInsightsSnapshot.streakLimit)
        #expect(snap.weekdaySymbols == Self.utc.shortWeekdaySymbols)
        #expect(snap.hasWeekdayMood)
        #expect(snap.correlations.isEmpty && snap.sleepSplit == nil && snap.habits.isEmpty)
        #expect(!SmartInsightsSnapshot().hasWeekdayMood)
        // Same inputs, same value: safe to cache and compare.
        #expect(snap == SmartInsightsSnapshot.make(records: records, metrics: [], sleepValues: [:], habits: [],
                                                  today: Self.d(2026, 6, 1), calendar: Self.utc))
    }
}
