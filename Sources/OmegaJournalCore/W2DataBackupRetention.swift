import Foundation

// MARK: - Tiered backup retention

/// Which automatic backups to keep: the newest backup of each of the last
/// `daily` days that have one, of each of the last `weekly` ISO weeks, and of
/// each of the last `monthly` months (grandfather-father-son). Counting days
/// that HAVE a backup, not calendar days, means a Mac left off for a month
/// still keeps its full history. Manual "Back up now" files live in their own
/// bucket and never push automatic history out.
public enum W2DataBackupRetention {
    public static let dailyToKeep = 7
    public static let weeklyToKeep = 4
    public static let monthlyToKeep = 12
    public static let manualToKeep = 10

    /// Ids of `items` to keep. Ties within a bucket keep the newest date, then
    /// the greatest id, so the result is fully determined.
    public static func keep<ID: Hashable & Comparable>(
        _ items: [(id: ID, date: Date)],
        daily: Int = dailyToKeep, weekly: Int = weeklyToKeep, monthly: Int = monthlyToKeep,
        calendar: Calendar = .current
    ) -> Set<ID> {
        let newestFirst = items.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        var kept = Set<ID>()
        func tier(_ limit: Int, bucket: (Date) -> [Int]) {
            guard limit > 0 else { return }
            var seen: [[Int]] = []
            for item in newestFirst {
                let key = bucket(item.date)
                guard !seen.contains(key) else { continue }
                seen.append(key)
                kept.insert(item.id)
                if seen.count >= limit { return }
            }
        }
        tier(daily) { d in
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            return [c.year ?? 0, c.month ?? 0, c.day ?? 0]
        }
        tier(weekly) { d in
            let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
            return [c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0]
        }
        tier(monthly) { d in
            let c = calendar.dateComponents([.year, .month], from: d)
            return [c.year ?? 0, c.month ?? 0]
        }
        return kept
    }
}
