import Foundation

// MARK: - App Lock: idle auto-lock and system "away" events (pure)

/// "Lock after N minutes without using Omega Journal". Separate from
/// `AppLockTimeout`, which only measures time spent in the background: the
/// idle limit also fires while the window stays frontmost and untouched.
/// Stored as minutes in the `settings` table (`W2ShellAppLockIdle.settingKey`).
public enum W2ShellAppLockIdle: Int, CaseIterable, Sendable, Identifiable {
    case never = 0, oneMinute = 1, fiveMinutes = 5, fifteenMinutes = 15, oneHour = 60

    public static let settingKey = "appLockIdleMinutes"
    public static let defaultValue: W2ShellAppLockIdle = .never

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .never: "Never"
        case .oneMinute: "After 1 minute idle"
        case .fiveMinutes: "After 5 minutes idle"
        case .fifteenMinutes: "After 15 minutes idle"
        case .oneHour: "After 1 hour idle"
        }
    }

    /// nil = never.
    public var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue * 60) }

    /// Parses the stored setting; anything unknown falls back to `.never`.
    public init(storedValue raw: String) {
        self = Int(raw.trimmingCharacters(in: .whitespaces)).flatMap(W2ShellAppLockIdle.init(rawValue:)) ?? .defaultValue
    }
}

/// Something the system did that means "the person may have walked away".
public enum W2ShellAppLockSystemEvent: String, CaseIterable, Sendable {
    /// `com.apple.screenIsLocked` (distributed notification).
    case screenLocked
    /// `com.apple.screensaver.didstart` (distributed notification).
    case screensaverStarted
    /// `NSWorkspace.willSleepNotification`.
    case systemWillSleep
    /// `NSWorkspace.screensDidSleepNotification` (display sleep).
    case screensDidSleep
    /// `NSWorkspace.sessionDidResignActiveNotification` (fast user switching).
    case sessionResigned

    /// Distributed-notification names for the events that arrive that way.
    public var distributedName: String? {
        switch self {
        case .screenLocked: "com.apple.screenIsLocked"
        case .screensaverStarted: "com.apple.screensaver.didstart"
        default: nil
        }
    }
}

/// The idle engine shared by App Lock and the hidden-entry relock: both ask
/// these pure rules when a lock is due, each with its own limit and setting.
public enum W2ShellAppLockIdlePolicy {
    /// True once `idle` has passed since the last interaction.
    public static func isIdleExpired(lastInteraction: Date, now: Date, idle: W2ShellAppLockIdle) -> Bool {
        isIdleExpired(lastInteraction: lastInteraction, now: now, limit: idle.seconds)
    }

    /// Seconds until the idle lock is due (0 when overdue), nil when never.
    public static func secondsUntilDue(lastInteraction: Date, now: Date, idle: W2ShellAppLockIdle) -> TimeInterval? {
        secondsUntilDue(lastInteraction: lastInteraction, now: now, limit: idle.seconds)
    }

    /// True once `limit` seconds have passed since the last interaction; a nil
    /// (or non-positive) limit never expires.
    public static func isIdleExpired(lastInteraction: Date, now: Date, limit: TimeInterval?) -> Bool {
        guard let limit, limit > 0 else { return false }
        return now.timeIntervalSince(lastInteraction) >= limit
    }

    /// Seconds until a `limit`-second idle lock is due (0 when overdue), nil when never.
    public static func secondsUntilDue(lastInteraction: Date, now: Date, limit: TimeInterval?) -> TimeInterval? {
        guard let limit, limit > 0 else { return nil }
        return max(0, limit - now.timeIntervalSince(lastInteraction))
    }

    /// Whether an activity signal at `now` should re-arm an idle timer last
    /// armed at `lastArm`: signals closer together than `throttle` are one
    /// interaction, so per-keystroke input stays cheap.
    public static func shouldRearm(lastArm: Date, now: Date, throttle: TimeInterval) -> Bool {
        now.timeIntervalSince(lastArm) >= throttle
    }

    /// The hidden-entry relock limit for the stored minutes setting
    /// (`autoRelockIdleMinutes`, default 5); zero or less disables it.
    public static func hiddenRelockLimit(minutes: Int) -> TimeInterval? {
        minutes > 0 ? TimeInterval(minutes * 60) : nil
    }

    /// Screen lock, screensaver, sleep and user switching lock the app
    /// whenever App Lock is on, whatever the background timeout says: they
    /// are the moments a Mac is most likely unattended.
    public static func shouldLock(on event: W2ShellAppLockSystemEvent, enabled: Bool) -> Bool { enabled }

    /// Whether Siri / Shortcuts / App Intents must be refused right now.
    /// Locked, or due to lock: in the background past the timeout, or idle
    /// past the idle limit (the lock screen would show on return anyway).
    public static func blocksBackgroundAccess(enabled: Bool, isLocked: Bool, timeout: AppLockTimeout,
                                              lastActive: Date?, lastInteraction: Date, idle: W2ShellAppLockIdle,
                                              now: Date) -> Bool {
        guard enabled else { return false }
        if isLocked { return true }
        if let lastActive, AppLockPolicy.shouldLock(enabled: true, timeout: timeout, lastActive: lastActive, now: now) {
            return true
        }
        return isIdleExpired(lastInteraction: lastInteraction, now: now, idle: idle)
    }
}
