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

    /// Test seams: the wall clock the deadline is measured on, and how the
    /// timer waits. Tests drive both by hand instead of sleeping in real time.
    var now: () -> Date = Date.init
    var sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// What a due relock does: lock hidden entries in every window (one lock
    /// path, `W2ShellWindowRegistry.lockHiddenEntriesEverywhere`). Test seam.
    var lockHiddenEntries: @MainActor () -> Void = { W2ShellWindowRegistry.shared.lockHiddenEntriesEverywhere() }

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
    /// fires and `stillUnlocked()` holds, runs `lockHiddenEntries`.
    func schedule(unlocked: Bool, now: Date? = nil, stillUnlocked: @escaping @MainActor () -> Bool) {
        cancel()
        guard unlocked, let limit = idleLimit else { return }
        let armedAt = now ?? self.now()
        lastArm = armedAt
        let clock = self.now
        let sleep = self.sleep
        let lockHiddenEntries = self.lockHiddenEntries
        timer = Task { [weak self] in
            var remaining = limit
            while true {
                await sleep(.seconds(max(0, remaining)))
                guard !Task.isCancelled else { return }
                // A sleep that ends a hair early (clock adjustments) waits out the rest.
                guard let left = W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: armedAt, now: clock(), limit: limit),
                      left > 0.001 else { break }
                remaining = left
            }
            guard self != nil, stillUnlocked() else { return }
            lockHiddenEntries()
        }
    }

    /// User activity while unlocked: pushes the deadline out. Throttled; a
    /// no-op while locked.
    func noteActivity(unlocked: Bool, now: Date? = nil, stillUnlocked: @escaping @MainActor () -> Bool) {
        let now = now ?? self.now()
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
