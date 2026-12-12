import Foundation

/// The pre-1.0 daily writing reminder (`reminderEnabled` + hour/minute).
/// Nothing in the UI can turn it on or off any more, yet `NotificationManager`
/// still honoured it, so people who enabled it long ago kept getting reminders
/// with no switch. On launch it is retired once: folded into the weekly review
/// reminder (which has a switch on Today) when no review reminder is on yet,
/// otherwise just turned off.
public enum LegacyReminderPlan: Equatable, Sendable {
    /// Legacy reminder is off: nothing to do.
    case nothing
    /// Cancel and turn off; a review reminder is already on.
    case disable
    /// Cancel, turn off, and switch the weekly review reminder on at the
    /// legacy reminder's time.
    case foldIntoWeeklyReview(hour: Int, minute: Int)

    public static func plan(legacyEnabled: Bool, legacyHour: Int, legacyMinute: Int,
                            weeklyReviewEnabled: Bool, monthlyReviewEnabled: Bool) -> LegacyReminderPlan {
        guard legacyEnabled else { return .nothing }
        if weeklyReviewEnabled || monthlyReviewEnabled { return .disable }
        let hour = (0...23).contains(legacyHour) ? legacyHour : 20
        let minute = (0...59).contains(legacyMinute) ? legacyMinute : 0
        return .foldIntoWeeklyReview(hour: hour, minute: minute)
    }

    /// One-time note shown after the migration, nil when nothing changed.
    public var userMessage: String? {
        switch self {
        case .nothing: nil
        case .disable: "The old daily reminder is off. Review reminders are on Today."
        case .foldIntoWeeklyReview: "Your daily reminder is now a weekly review reminder. Change it on Today."
        }
    }
}
