import Foundation

// MARK: - Habits (pure model + statistics)

public struct Habit: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var icon: String
    public var sortOrder: Int
    public var isArchived: Bool
    public init(id: String, name: String, icon: String = "checkmark.circle", sortOrder: Int = 0, isArchived: Bool = false) {
        self.id = id; self.name = name; self.icon = icon; self.sortOrder = sortOrder; self.isArchived = isArchived
    }
}

public enum HabitStats {
    /// Consecutive completed days ending today (or yesterday, so an unchecked
    /// today does not zero the streak until the day is over).
    /// Same walk as the check-in streak (`DayStep.consecutiveDays`).
    public static func currentStreak(doneDays: Set<String>, today: Date, calendar: Calendar = .current) -> Int {
        DayStep.consecutiveDays(keys: doneDays, today: today, calendar: calendar)
    }

    /// Fraction of the last `days` days (ending today) that were completed.
    public static func completionRate(doneDays: Set<String>, days: Int, today: Date, calendar: Calendar = .current) -> Double {
        guard days > 0 else { return 0 }
        var done = 0
        for i in 0..<days {
            let d = DayStep.startOfDay(byAdding: -i, to: today, calendar: calendar)
            if doneDays.contains(DayKey.string(from: d, calendar: calendar)) { done += 1 }
        }
        return Double(done) / Double(days)
    }

    /// Per-day fraction of active habits completed (feeds the heatmap overlay).
    /// `log` maps habit id → completed day keys.
    public static func dailyCompletion(habitIds: [String], log: [String: Set<String>]) -> [String: Double] {
        guard !habitIds.isEmpty else { return [:] }
        var counts: [String: Int] = [:]
        for id in habitIds { for d in log[id] ?? [] { counts[d, default: 0] += 1 } }
        return counts.mapValues { min(1, Double($0) / Double(habitIds.count)) }
    }

    /// Mean mood on days a habit was done vs not (nil sides when no data).
    public static func moodWithHabit(doneDays: Set<String>, dailyMood: [String: Double]) -> (done: Double?, notDone: Double?) {
        var d: [Double] = [], n: [Double] = []
        for (day, m) in dailyMood { if doneDays.contains(day) { d.append(m) } else { n.append(m) } }
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
        return (avg(d), avg(n))
    }
}
