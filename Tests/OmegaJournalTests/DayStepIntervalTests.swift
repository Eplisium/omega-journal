import Foundation
import Testing
import OmegaJournalShared
@testable import OmegaJournalCore

/// `DayStep.dayInterval(containing:)` and `DayStep.consecutiveDays` replace the
/// hand-written "start of tomorrow" and streak walks. Every test uses an
/// explicit DST time zone; the process time zone is never changed.
///
/// America/Santiago skipped 00:00 → 01:00 on 2019-09-08: that day starts at
/// 01:00 and lasts 23 hours. The old inline `date(byAdding: .day, value: 1,
/// to: startOfDay)` kept the 01:00 wall time, so "today" ran until 01:00 the
/// next day.
@Suite("DayStep day intervals and streaks across DST")
nonisolated struct DayStepIntervalTests {
    static let santiago: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Santiago")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        santiago.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// What the replaced inline code computed (kept here only to show the bug).
    static func oldEndOfDay(_ date: Date, _ c: Calendar) -> Date {
        let start = c.startOfDay(for: date)
        return c.date(byAdding: .day, value: 1, to: start)!
    }

    @Test("the skipped-midnight day ends at the next midnight, not 01:00")
    func intervalOnSkippedMidnight() {
        let c = Self.santiago
        let day = DayStep.dayInterval(containing: Self.at(2019, 9, 8, 12), calendar: c)
        #expect(c.component(.hour, from: day.start) == 1)
        #expect(day.end == Self.at(2019, 9, 9, 0))
        #expect(day.duration == 23 * 3600)
        // The bug the helper fixes: the old formula ended an hour into tomorrow.
        #expect(Self.oldEndOfDay(Self.at(2019, 9, 8, 12), c) == Self.at(2019, 9, 9, 1))
        // Ordinary and 25-hour days.
        let normal = DayStep.dayInterval(containing: Self.at(2019, 9, 10, 9), calendar: c)
        #expect(normal.start == Self.at(2019, 9, 10, 0) && normal.end == Self.at(2019, 9, 11, 0))
        let fallBack = DayStep.dayInterval(containing: Self.at(2019, 4, 6, 15), calendar: c) // clocks back at 24:00
        #expect(fallBack.end == c.startOfDay(for: Self.at(2019, 4, 7, 12)))
    }

    @Test("search before:/after: day ranges stop at the next midnight on a DST day")
    func searchDayRange() throws {
        let c = Self.santiago
        let explicit = try #require(SearchQuery.parseDate("2019-09-08", calendar: c, now: Self.at(2019, 9, 20, 12)))
        #expect(explicit.end == Self.at(2019, 9, 9, 0))
        let today = try #require(SearchQuery.parseDate("today", calendar: c, now: Self.at(2019, 9, 8, 12)))
        #expect(today.end == Self.at(2019, 9, 9, 0))
        let yesterday = try #require(SearchQuery.parseDate("yesterday", calendar: c, now: Self.at(2019, 9, 9, 12)))
        #expect(yesterday.start == c.startOfDay(for: Self.at(2019, 9, 8, 12)))
        #expect(yesterday.end == Self.at(2019, 9, 9, 0))
    }

    @Test("an entry at 00:30 tomorrow is not 'today' in the row date")
    func rowDateTomorrow() {
        let c = Self.santiago
        let now = Self.at(2019, 9, 8, 12)
        let tomorrowEarly = Self.at(2019, 9, 9, 0, 30)
        let time = tomorrowEarly.formatted(Date.FormatStyle(locale: c.locale!, calendar: c, timeZone: c.timeZone).hour().minute())
        #expect(UIRowMetaFormat.dateText(for: tomorrowEarly, now: now, calendar: c, locale: c.locale!) != time)
        #expect(UIRowMetaFormat.dateText(for: Self.at(2019, 9, 8, 23, 30), now: now, calendar: c, locale: c.locale!)
                == Self.at(2019, 9, 8, 23, 30).formatted(Date.FormatStyle(locale: c.locale!, calendar: c, timeZone: c.timeZone).hour().minute()))
    }

    @Test("reflection 'through today' excludes 00:30 tomorrow on a DST day")
    func reflectionEnd() {
        let c = Self.santiago
        let records = [AnalyticsRecord(id: "today", date: Self.at(2019, 9, 8, 23), isPrivate: false),
                       AnalyticsRecord(id: "tomorrow", date: Self.at(2019, 9, 9, 0, 30), isPrivate: false)]
        let kept = OmegaAnalytics.filteredRecords(records, period: .allTime, visibility: .includePrivate,
                                                  relativeTo: Self.at(2019, 9, 8, 12), calendar: c)
        #expect(kept.map(\.id) == ["today"])
    }

    @Test("the widget's empty timeline reloads at the real next midnight")
    func widgetReloadMidnight() {
        let c = Self.santiago
        #expect(WidgetDisplay.timelineReload(for: nil, now: Self.at(2019, 9, 8, 12), calendar: c)
                == .after(Self.at(2019, 9, 9, 0)))
        #expect(WidgetDisplay.timelineReload(for: nil, now: Self.at(2019, 9, 10, 12), calendar: c)
                == .after(Self.at(2019, 9, 11, 0)))
    }

    @Test("habit and check-in streaks share one DST-safe walk")
    func streaksAgreeAcrossDST() {
        let c = Self.santiago
        let days = (1...12).map { Self.at(2019, 9, $0, 12) }
        let keys = Set(days.map { DayKey.string(from: $0, calendar: c) })
        for todayDay in [8, 9, 12, 13, 14] {
            let today = Self.at(2019, 9, todayDay, 12)
            let habit = HabitStats.currentStreak(doneDays: keys, today: today, calendar: c)
            let checkin = StreakHistory.currentLength(days: Set(days), today: today, calendar: c)
            let walk = DayStep.consecutiveDays(keys: keys, today: today, calendar: c)
            #expect(habit == walk && checkin == walk, "today 9/\(todayDay): habit \(habit) checkin \(checkin) walk \(walk)")
        }
        #expect(DayStep.consecutiveDays(keys: keys, today: Self.at(2019, 9, 12, 12), calendar: c) == 12)
        #expect(DayStep.consecutiveDays(keys: keys, today: Self.at(2019, 9, 13, 12), calendar: c) == 12) // today open
        #expect(DayStep.consecutiveDays(keys: keys, today: Self.at(2019, 9, 14, 12), calendar: c) == 0)
        #expect(DayStep.consecutiveDays(keys: keys, today: Self.at(2019, 9, 8, 1, 30), calendar: c) == 8)
        #expect(DayStep.consecutiveDays(keys: [], today: Self.at(2019, 9, 8, 12), calendar: c) == 0)
        // Completion rate across the jump counts every day once.
        #expect(HabitStats.completionRate(doneDays: keys, days: 10, today: Self.at(2019, 9, 12, 12), calendar: c) == 1)
    }
}
