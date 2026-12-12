import Foundation
import OmegaJournalCore

// Facade: check-ins live in `CheckinRepository`; these keep every existing
// call site compiling unchanged.
extension DatabaseManager {
    var checkins: CheckinRepository { CheckinRepository(connection: connection) }

    func fetchMetrics(includeArchived: Bool = false) -> [CheckinMetric] { checkins.fetchMetrics(includeArchived: includeArchived) }

    @discardableResult
    func addMetric(name: String, kind: CheckinMetricKind, unit: String) -> CheckinMetric? {
        checkins.addMetric(name: name, kind: kind, unit: unit)
    }

    /// Built-in metrics are archived (hidden), custom ones deleted with their values.
    @discardableResult
    func removeMetric(id: String) -> Bool { checkins.removeMetric(id: id) }

    /// Sets (or with `nil` clears) one metric on one day.
    @discardableResult
    func setCheckinValue(day: String, metricId: String, value: Double?) -> Bool {
        checkins.setCheckinValue(day: day, metricId: metricId, value: value)
    }

    func fetchCheckinValues(fromDay: String? = nil) -> [CheckinValue] { checkins.fetchCheckinValues(fromDay: fromDay) }

    func fetchHabits(includeArchived: Bool = false) -> [Habit] { checkins.fetchHabits(includeArchived: includeArchived) }

    @discardableResult
    func addHabit(name: String, icon: String = "checkmark.circle") -> Habit? { checkins.addHabit(name: name, icon: icon) }

    @discardableResult
    func deleteHabit(id: String) -> Bool { checkins.deleteHabit(id: id) }

    @discardableResult
    func setHabitDone(habitId: String, day: String, done: Bool) -> Bool {
        checkins.setHabitDone(habitId: habitId, day: day, done: done)
    }

    /// habit id → completed day keys.
    func fetchHabitLog(fromDay: String? = nil) -> [String: Set<String>] { checkins.fetchHabitLog(fromDay: fromDay) }
}
