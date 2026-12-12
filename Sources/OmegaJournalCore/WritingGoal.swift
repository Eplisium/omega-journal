import Foundation

// MARK: - Writing goal (pure)

public struct WritingGoal: Identifiable, Equatable, Sendable {
    public enum GoalType: String, CaseIterable, Sendable {
        case dailyWords = "Daily Words"
        case dailyEntries = "Daily Entries"
        case weeklyEntries = "Weekly Entries"
        case weeklyWords = "Weekly Words"

        public var icon: String {
            switch self {
            case .dailyWords: "text.word.spacing"
            case .dailyEntries: "doc.plaintext"
            case .weeklyEntries: "calendar"
            case .weeklyWords: "text.badge.star"
            }
        }

        public var unit: String {
            switch self {
            case .dailyWords, .weeklyWords: "words"
            case .dailyEntries, .weeklyEntries: "entries"
            }
        }

        public var defaultValue: Int {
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
        public var storageKey: String {
            switch self {
            case .dailyWords: "goal_dailyWords"
            case .dailyEntries: "goal_dailyEntries"
            case .weeklyEntries: "goal_weeklyEntries"
            case .weeklyWords: "goal_weeklyWords"
            }
        }
    }

    public let id: String
    public let type: GoalType
    public var target: Int
    public var current: Int

    public init(id: String, type: GoalType, target: Int, current: Int) {
        self.id = id
        self.type = type
        self.target = target
        self.current = current
    }

    public var progress: Double {
        guard target > 0 else { return 0 }
        return min(1.0, Double(current) / Double(target))
    }

    public var isComplete: Bool { current >= target }

    public var displayProgress: String {
        "\(current)/\(target) \(type.unit)"
    }

    public static func goal(for type: GoalType, target: Int, current: Int) -> WritingGoal {
        WritingGoal(id: type.rawValue, type: type, target: target, current: current)
    }
}
