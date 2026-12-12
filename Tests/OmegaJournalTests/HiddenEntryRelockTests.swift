import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// The hidden-entry idle relock runs on the same pure idle rules as App Lock,
/// with its own limit (`autoRelockIdleMinutes`, 5 minutes by default).
@Suite("Hidden-entry idle relock")
struct HiddenEntryRelockTests {
    private func tempDB() -> (DatabaseManager, URL) {
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oj-relock-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("att").path)
        return (db, root)
    }

    @Test("limit-based idle rules match the App Lock enum rules")
    func sharedPolicy() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        for idle in W2ShellAppLockIdle.allCases {
            for offset in [0.0, 59, 60, 299, 300, 900, 3600, 4000] {
                let now = t0.addingTimeInterval(offset)
                #expect(W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: now, idle: idle)
                        == W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: now, limit: idle.seconds))
                #expect(W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: now, idle: idle)
                        == W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: now, limit: idle.seconds))
            }
        }
        #expect(!W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: t0.addingTimeInterval(1e6), limit: nil))
        #expect(!W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: t0.addingTimeInterval(1e6), limit: 0))
        #expect(W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: t0.addingTimeInterval(100), limit: 300) == 200)
        #expect(W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: t0.addingTimeInterval(400), limit: 300) == 0)
    }

    @Test("hidden relock limit: 5 minutes by default, 0 or less is off")
    func hiddenLimit() {
        #expect(W2ShellAppLockIdlePolicy.hiddenRelockLimit(minutes: 5) == 300)
        #expect(W2ShellAppLockIdlePolicy.hiddenRelockLimit(minutes: 1) == 60)
        #expect(W2ShellAppLockIdlePolicy.hiddenRelockLimit(minutes: 0) == nil)
        #expect(W2ShellAppLockIdlePolicy.hiddenRelockLimit(minutes: -3) == nil)
        #expect(HiddenEntryRelock.idleMinutesKey == "autoRelockIdleMinutes")
        #expect(BiometricAuth.autoRelockIdleMinutesKey == "autoRelockIdleMinutes")
    }

    @Test("throttle: signals closer than the throttle are one interaction")
    func throttleRule() {
        let t0 = Date(timeIntervalSince1970: 5_000)
        #expect(!W2ShellAppLockIdlePolicy.shouldRearm(lastArm: t0, now: t0.addingTimeInterval(0.5), throttle: 1))
        #expect(W2ShellAppLockIdlePolicy.shouldRearm(lastArm: t0, now: t0.addingTimeInterval(1), throttle: 1))
        #expect(W2ShellAppLockIdlePolicy.shouldRearm(lastArm: .distantPast, now: t0, throttle: 1))
    }

    @Test("the setting drives the limit; never armed while locked or disabled")
    func settingDrivesTimer() {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let relock = HiddenEntryRelock(settingsDB: db)
        defer { relock.cancel() }
        #expect(relock.idleLimit == 300)                 // default 5 minutes
        relock.schedule(unlocked: false, stillUnlocked: { true })
        #expect(!relock.isArmed)
        relock.schedule(unlocked: true, stillUnlocked: { true })
        #expect(relock.isArmed)
        relock.cancel()
        #expect(!relock.isArmed)

        db.setInt(HiddenEntryRelock.idleMinutesKey, 0)
        #expect(relock.idleLimit == nil)
        relock.schedule(unlocked: true, stillUnlocked: { true })
        #expect(!relock.isArmed)

        db.setInt(HiddenEntryRelock.idleMinutesKey, 15)
        #expect(relock.idleLimit == 900)
        relock.idleSecondsOverride = 2
        #expect(relock.idleLimit == 2)
    }

    @Test("noteActivity re-arms only past the throttle")
    func activityRearmsPastThrottle() {
        let relock = HiddenEntryRelock()
        relock.idleSecondsOverride = 60
        defer { relock.cancel() }
        let t0 = Date(timeIntervalSince1970: 9_000)
        relock.schedule(unlocked: true, now: t0, stillUnlocked: { true })
        #expect(relock.lastArm == t0)
        relock.noteActivity(unlocked: true, now: t0.addingTimeInterval(0.3), stillUnlocked: { true })
        #expect(relock.lastArm == t0)
        relock.noteActivity(unlocked: true, now: t0.addingTimeInterval(1.5), stillUnlocked: { true })
        #expect(relock.lastArm == t0.addingTimeInterval(1.5))
        relock.noteActivity(unlocked: false, now: t0.addingTimeInterval(10), stillUnlocked: { true })
        #expect(relock.lastArm == t0.addingTimeInterval(1.5))
    }

    @Test("BiometricAuth forwards its seams to its relock", .lockState)
    func authForwards() {
        let auth = BiometricAuth(forTesting: ())
        auth.idleSecondsOverride = 42
        auth.activityThrottle = 0.25
        #expect(auth.idleRelock.idleSecondsOverride == 42)
        #expect(auth.idleRelock.activityThrottle == 0.25)
        auth.setAuthenticatedForTesting(true)
        auth.scheduleIdleRelock()
        #expect(auth.idleRelock.isArmed)
        auth.lock()
        #expect(!auth.idleRelock.isArmed)
    }
}
