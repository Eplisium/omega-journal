import Foundation
import OmegaJournalCore

// MARK: - Writing Goals

struct WritingGoal: Identifiable, Equatable {
    enum GoalType: String, CaseIterable {
        case dailyWords = "Daily Words"
        case dailyEntries = "Daily Entries"
        case weeklyEntries = "Weekly Entries"
        case weeklyWords = "Weekly Words"

        var icon: String {
            switch self {
            case .dailyWords: "text.word.spacing"
            case .dailyEntries: "doc.plaintext"
            case .weeklyEntries: "calendar"
            case .weeklyWords: "text.badge.star"
            }
        }

        var unit: String {
            switch self {
            case .dailyWords, .weeklyWords: "words"
            case .dailyEntries, .weeklyEntries: "entries"
            }
        }

        var defaultValue: Int {
            switch self {
            case .dailyWords: 250
            case .dailyEntries: 1
            case .weeklyEntries: 5
            case .weeklyWords: 1500
            }
        }

        /// Settings key where the target is saved. Must match the keys read in
        /// `GoalManager.loadGoals` — an older build wrote to "goal_\(rawValue)"
        /// (with spaces) here, which never matched the reads, so edits to goals
        /// silently didn't stick.
        var storageKey: String {
            switch self {
            case .dailyWords: "goal_dailyWords"
            case .dailyEntries: "goal_dailyEntries"
            case .weeklyEntries: "goal_weeklyEntries"
            case .weeklyWords: "goal_weeklyWords"
            }
        }
    }

    let id: String
    let type: GoalType
    var target: Int
    var current: Int

    var progress: Double {
        guard target > 0 else { return 0 }
        return min(1.0, Double(current) / Double(target))
    }

    var isComplete: Bool { current >= target }

    var displayProgress: String {
        "\(current)/\(target) \(type.unit)"
    }

    static func goal(for type: GoalType, target: Int, current: Int) -> WritingGoal {
        WritingGoal(id: type.rawValue, type: type, target: target, current: current)
    }
}

// MARK: - Goal Manager

@MainActor
@Observable
final class GoalManager {
    static let shared = GoalManager(db: .shared)

    var goals: [WritingGoal] = []
    /// How streaks are counted. Persisted; defaults to the forgiving daily mode.
    private(set) var streakMode: StreakMode = .dailyWithRest
    /// Writing days per week needed to keep a weekly streak (1...7).
    private(set) var weeklyStreakTarget: Int = 3

    static let streakModeKey = "streak_mode"
    static let weeklyStreakTargetKey = "streak_weeklyTarget"

    private let db: DatabaseManager
    /// Whose lock state decides whether hidden entries count (tests inject
    /// their own instance so the shared session stays untouched).
    private let auth: BiometricAuth
    /// Re-derives the goals at midnight; released (and unregistered) with us.
    @ObservationIgnored private var dayChangeObservation: NotificationObservation?

    init(db: DatabaseManager, auth: BiometricAuth = .shared) {
        self.db = db
        self.auth = auth
        loadGoals()
        // Locked hidden entries never contribute words, so the numbers change
        // with the session; "today" changes at midnight (and with the clock).
        auth.observeSessionChanges(owner: self) { [weak self] in self?.loadGoals() }
        dayChangeObservation = NotificationObservation(.NSCalendarDayChanged) { [weak self] in self?.loadGoals() }
    }

    func setStreakMode(_ mode: StreakMode) {
        streakMode = mode
        db.setSetting(Self.streakModeKey, value: mode.rawValue)
    }

    func setWeeklyStreakTarget(_ target: Int) {
        weeklyStreakTarget = max(1, min(target, 7))
        db.setSetting(Self.weeklyStreakTargetKey, value: "\(weeklyStreakTarget)")
    }

    func streakSummary(writingDays: Set<Date>, today: Date = Date()) -> StreakSummary {
        StreakCalculator.summary(
            writingDays: writingDays, mode: streakMode,
            weeklyTarget: weeklyStreakTarget, today: today)
    }

    func loadGoals() {
        // Runs after every autosave: skip redundant writes so readers of these
        // settings are not invalidated each time (`@Observable` notifies on
        // every set, equal or not).
        if let mode = StreakMode(rawValue: db.getSetting(Self.streakModeKey)), mode != streakMode { streakMode = mode }
        if let t = Int(db.getSetting(Self.weeklyStreakTargetKey)), max(1, min(t, 7)) != weeklyStreakTarget {
            weeklyStreakTarget = max(1, min(t, 7))
        }
        migrateLegacyGoalKeys()
        let dailyWordsTarget = savedTarget(for: .dailyWords)
        let dailyEntriesTarget = savedTarget(for: .dailyEntries)
        let weeklyEntriesTarget = savedTarget(for: .weeklyEntries)
        let weeklyWordsTarget = savedTarget(for: .weeklyWords)

        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        let weekStart = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        // Both windows end tonight: a future-dated entry is not writing done.
        let end = DatabaseManager.endOfToday(now: now, calendar: cal)
        let unlocked = auth.isAuthenticated

        // SQL-side computation — avoids loading every entry into memory just to
        // count four numbers.
        let dailyWords = db.wordCountSum(since: today, until: end, includeHidden: unlocked)
        let dailyEntryCount = db.entryCount(since: today, until: end, includeHidden: unlocked)
        let weeklyWords = db.wordCountSum(since: weekStart, until: end, includeHidden: unlocked)
        let weeklyEntryCount = db.entryCount(since: weekStart, until: end, includeHidden: unlocked)

        let next: [WritingGoal] = [
            .goal(for: .dailyWords, target: dailyWordsTarget, current: dailyWords),
            .goal(for: .dailyEntries, target: dailyEntriesTarget, current: dailyEntryCount),
            .goal(for: .weeklyEntries, target: weeklyEntriesTarget, current: weeklyEntryCount),
            .goal(for: .weeklyWords, target: weeklyWordsTarget, current: weeklyWords),
        ]
        if next != goals { goals = next }
    }

    func updateGoal(type: WritingGoal.GoalType, target: Int) {
        let clamped = max(1, min(target, 10000))
        db.setSetting(type.storageKey, value: "\(clamped)")
        loadGoals()
    }

    /// Reads a goal's saved target, falling back to its default.
    private func savedTarget(for type: WritingGoal.GoalType) -> Int {
        Int(db.getSetting(type.storageKey, defaultValue: "\(type.defaultValue)")) ?? type.defaultValue
    }

    /// An older build wrote updates to "goal_<Display Name>" (with spaces)
    /// while `loadGoals` read the camelCase `storageKey`s, so edits never
    /// stuck. Carry any value written under the legacy key over to the real
    /// one (only when the real key was never set).
    private func migrateLegacyGoalKeys() {
        let missing = "\u{1}missing"
        for type in WritingGoal.GoalType.allCases {
            let legacy = db.getSetting("goal_\(type.rawValue)", defaultValue: missing)
            guard legacy != missing,
                  db.getSetting(type.storageKey, defaultValue: missing) == missing
            else { continue }
            db.setSetting(type.storageKey, value: legacy)
        }
    }
}

/// A NotificationCenter block registration delivered on the main queue that
/// unregisters itself when released, so short-lived owners (tests build many
/// GoalManagers) leave nothing behind. `NSCalendarDayChanged` is posted from a
/// background queue; `queue: .main` hops it to the main thread first.
private nonisolated final class NotificationObservation {
    private let token: NSObjectProtocol

    init(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
        token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    deinit { NotificationCenter.default.removeObserver(token) }
}
