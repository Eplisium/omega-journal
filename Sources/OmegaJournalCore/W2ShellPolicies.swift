import Foundation

// MARK: - Shell policies (pure, unit-tested)

/// The pre-1.0 daily writing reminder (`reminderEnabled` + hour/minute).
/// Nothing in the UI can turn it on or off any more, yet `NotificationManager`
/// still honoured it, so people who enabled it long ago kept getting reminders
/// with no switch. On launch it is retired once: folded into the weekly review
/// reminder (which has a switch on Today) when no review reminder is on yet,
/// otherwise just turned off.
public enum W2ShellLegacyReminderPlan: Equatable, Sendable {
    /// Legacy reminder is off: nothing to do.
    case nothing
    /// Cancel and turn off; a review reminder is already on.
    case disable
    /// Cancel, turn off, and switch the weekly review reminder on at the
    /// legacy reminder's time.
    case foldIntoWeeklyReview(hour: Int, minute: Int)

    public static func plan(legacyEnabled: Bool, legacyHour: Int, legacyMinute: Int,
                            weeklyReviewEnabled: Bool, monthlyReviewEnabled: Bool) -> W2ShellLegacyReminderPlan {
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

/// App lifecycle rules the AppDelegate follows.
public enum W2ShellLifecyclePolicy {
    /// Closing the last journal window keeps the app running while the
    /// Quick Capture menu bar item is shown — otherwise the item would vanish
    /// with the window.
    public static func terminatesAfterLastWindowClosed(quickCaptureInMenuBar: Bool) -> Bool {
        !quickCaptureInMenuBar
    }

    /// Quit-time work (flush, purge, close) may touch the database only once
    /// a launch gate has adopted the key — otherwise the quit itself would
    /// open and migrate the journal (and could raise a Keychain prompt) for a
    /// launch that never unlocked it.
    public static func touchesDatabaseAtQuit(launchGatePassed: Bool) -> Bool { launchGatePassed }
}

/// VoiceOver wording for toasts. A toast is only on screen for a few seconds,
/// so it is announced when it appears; one with an Undo also says how to undo
/// from the keyboard.
public enum W2ShellToastAnnouncement {
    public static func text(message: String, actionLabel: String?, isError: Bool,
                            undoShortcut: String? = "⌘Z") -> String {
        var parts: [String] = []
        parts.append(isError ? "Error: \(message)" : message)
        if let actionLabel, !actionLabel.isEmpty {
            if let undoShortcut, actionLabel.lowercased() == "undo" {
                parts.append("\(actionLabel) available, \(spoken(undoShortcut))")
            } else {
                parts.append("\(actionLabel) available")
            }
        }
        return parts.joined(separator: ". ")
    }

    /// ⌘Z undoes the toast's action only where no text editing can own ⌘Z:
    /// no editor open in the window and no palette field.
    public static func undoShortcutActive(hasAction: Bool, isEditing: Bool, paletteOpen: Bool) -> Bool {
        hasAction && !isEditing && !paletteOpen
    }

    static func spoken(_ shortcut: String) -> String {
        shortcut.replacingOccurrences(of: "⌘", with: "Command-")
    }
}

/// TipKit configuration. At most three tips, each shown once, all behind a
/// "Show tips" preference (UserDefaults, default on).
public enum W2ShellTipsPolicy {
    public static let showTipsKey = "w2shell.showTips"
    public static let tipIDs = ["w2shell.commandPalette", "w2shell.hiddenEntries", "w2shell.askJournal"]
    public static let maxDisplayCount = 1

    public static func showsTips(storedValue: Any?) -> Bool { storedValue as? Bool ?? true }

    /// TipKit writes a datastore next to the app's data; never from the test
    /// runner or an unbundled binary.
    public static func shouldConfigure(isTestRunner: Bool, bundleIdentifier: String?) -> Bool {
        !isTestRunner && !(bundleIdentifier ?? "").isEmpty
    }
}
