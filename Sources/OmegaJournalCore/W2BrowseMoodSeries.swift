import Foundation

// MARK: - Mood over time (pure)

/// Weekly averages for the Insights "Mood over time" chart. Daily check-ins
/// alone drew a sparse row of dots; the chart now shows a weekly-average
/// line + area with the daily points underneath.
public enum W2BrowseMoodSeries {
    public struct Week: Equatable, Sendable {
        /// Start of the calendar week (the x position of the point).
        public let start: Date
        /// Mean of that week's DAILY averages (each day counts once).
        public let average: Double
        /// Days with a check-in in that week.
        public let days: Int
    }

    /// Groups daily averages by calendar week (the calendar's own first
    /// weekday), oldest first. Days are counted once each.
    public static func weekly(_ daily: [(date: Date, average: Double)], calendar: Calendar = .current) -> [Week] {
        var buckets: [Date: (sum: Double, days: Int)] = [:]
        for point in daily {
            guard let start = calendar.dateInterval(of: .weekOfYear, for: point.date)?.start else { continue }
            let current = buckets[start] ?? (0, 0)
            buckets[start] = (current.sum + point.average, current.days + 1)
        }
        return buckets
            .map { Week(start: $0.key, average: $0.value.sum / Double($0.value.days), days: $0.value.days) }
            .sorted { $0.start < $1.start }
    }

    /// Accessibility summary: "Mood over time: weekly average from Okay to
    /// Good across 4 weeks." `label` names a 1…5 level.
    public static func summary(_ weeks: [Week], label: (Int) -> String) -> String {
        guard let first = weeks.first, let last = weeks.last else { return "No mood check-ins in this period." }
        let from = label(Int(first.average.rounded()))
        let to = label(Int(last.average.rounded()))
        let span = weeks.count == 1 ? "1 week" : "\(weeks.count) weeks"
        if weeks.count == 1 { return "Mood over time: weekly average \(to) across \(span)." }
        return "Mood over time: weekly average from \(from) to \(to) across \(span)."
    }
}
