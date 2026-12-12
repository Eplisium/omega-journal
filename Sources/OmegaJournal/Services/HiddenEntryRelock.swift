import Foundation
import OmegaJournalCore

// MARK: - Hidden-entry idle relock

/// Re-locks hidden entries after a stretch without input once they are
/// unlocked. Runs on the same pure idle rules as App Lock
/// (`W2ShellAppLockIdlePolicy`), with its own limit: the
/// `autoRelockIdleMinutes` setting, 5 minutes by default, 0 = off (hidden
/// entries still lock on resign-active and by hand).
///
/// `BiometricAuth` owns one instance and forwards its public relock API
/// (`scheduleIdleRelock`, `noteActivity`, `cancelIdleRelock` and the test
/// seams) here, so the auth type is only about authenticating.
@MainActor
final class HiddenEntryRelock {
    /// Settings key of the idle limit in minutes.
    static let idleMinutesKey = "autoRelockIdleMinutes"
    static let defaultIdleMinutes = 5

    /// Where the setting lives; `nil` means `DatabaseManager.shared` (resolved lazily).
    private let settingsDB: DatabaseManager?

    /// Test seam: the idle interval in seconds instead of the setting.
    var idleSecondsOverride: TimeInterval?
    /// Minimum spacing between re-arms from `noteActivity` so per-keystroke
    /// signals don't churn tasks and settings reads.
    var activityThrottle: TimeInterval = 1.0

    private var timer: Task<Void, Never>?
    private(set) var lastArm = Date.distantPast

    init(settingsDB: DatabaseManager? = nil) {
        self.settingsDB = settingsDB
    }

    /// The idle limit right now, in seconds; nil when the relock is off.
    var idleLimit: TimeInterval? {
        if let idleSecondsOverride { return idleSecondsOverride > 0 ? idleSecondsOverride : nil }
        let minutes = (settingsDB ?? .shared).int(Self.idleMinutesKey, default: Self.defaultIdleMinutes)
        return W2ShellAppLockIdlePolicy.hiddenRelockLimit(minutes: minutes)
    }

    var isArmed: Bool { timer != nil }

    /// Arms (or re-arms) the timer. A no-op while locked or disabled. When it
    /// fires and `stillUnlocked()` holds, posts `.lockHiddenEntries`.
    func schedule(unlocked: Bool, now: Date = Date(), stillUnlocked: @escaping @MainActor () -> Bool) {
        cancel()
        guard unlocked, let limit = idleLimit else { return }
        lastArm = now
        let armedAt = now
        timer = Task { [weak self] in
            var remaining = limit
            while true {
                try? await Task.sleep(nanoseconds: UInt64(max(0, remaining) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                // A sleep that ends a hair early (clock adjustments) waits out the rest.
                guard let left = W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: armedAt, now: Date(), limit: limit),
                      left > 0.001 else { break }
                remaining = left
            }
            guard self != nil, stillUnlocked() else { return }
            NotificationCenter.default.post(name: .lockHiddenEntries, object: nil)
        }
    }

    /// User activity while unlocked: pushes the deadline out. Throttled; a
    /// no-op while locked.
    func noteActivity(unlocked: Bool, now: Date = Date(), stillUnlocked: @escaping @MainActor () -> Bool) {
        guard unlocked,
              W2ShellAppLockIdlePolicy.shouldRearm(lastArm: lastArm, now: now, throttle: activityThrottle) else { return }
        schedule(unlocked: unlocked, now: now, stillUnlocked: stillUnlocked)
    }

    /// Drops the pending relock without posting anything.
    func cancel() {
        timer?.cancel()
        timer = nil
    }
}
