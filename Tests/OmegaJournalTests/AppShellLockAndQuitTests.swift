import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

// App-level shell behaviour, part 1: App Lock idle / system events, intents
// refusal, the window registry (quit, errors), quit work, Quick Capture with
// no window. Commands, windows, legacy reminders and toasts live in
// W2ShellAppTests.swift.
//
// App Lock here runs on private BiometricAuth instances, so only the tests
// that flip BiometricAuth.shared carry .lockState (not the whole suite).

private struct W2ShellInjectedSaveError: Error, CustomStringConvertible {
    var description: String { "Save failed: disk I/O error" }
}

/// Stand-in for a journal window, for the Siri/Shortcuts bridge.
@MainActor
private final class W2ShellFakeIntentSource: IntentJournalSource {
    var locked: Bool
    init(locked: Bool) { self.locked = locked }
    func intentEntryRecords() -> [IntentEntryRecord] {
        [IntentEntryRecord(id: "a", title: "Morning", searchText: "words", createdAt: Date(), mood: 3,
                           moodName: "okay", tags: [], journalId: "J1")]
    }
    func intentNotebooks() -> [(id: String, name: String)] { [] }
    var intentHiddenLocked: Bool { true }
    var intentAppLocked: Bool { locked }
}

@Suite("App shell: App Lock, quit and capture survival", .serialized)
@MainActor
struct AppShellLockAndQuitTests {
    init() { TestHost.prepare() }

    private func tempDB() -> (DatabaseManager, URL) {
        let journal = TestJournal("w2shell")
        let root = journal.directory
        let db = journal.db
        return (db, root)
    }

    private func makeLock(_ db: DatabaseManager, idle: W2ShellAppLockIdle = .fiveMinutes,
                          allow: @escaping () -> Bool = { true }, now: Date) -> AppLockManager {
        db.setSetting(AppLockManager.enabledKey, value: "true")
        db.setSetting(AppLockManager.timeoutKey, value: "\(AppLockTimeout.fiveMinutes.rawValue)")
        db.setSetting(AppLockManager.idleKey, value: "\(idle.rawValue)")
        let auth = BiometricAuth(forTesting: ())
        auth.evaluateOverride = { allow() }
        return AppLockManager(db: db, auth: auth, observeApp: false, sweepTemporaryFiles: {}, now: now)
    }

    // MARK: 1. App Lock idle + system events

    @Test("idle lock fires after the limit, and input pushes it out")
    func idleLock() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let t0 = Date()
        let lock = makeLock(db, now: t0)
        #expect(lock.idleLimit == .fiveMinutes)
        #expect(await lock.unlock())
        lock.noteInteraction(now: t0)
        lock.checkIdle(now: t0.addingTimeInterval(299))
        #expect(!lock.isLocked)
        lock.noteInteraction(now: t0.addingTimeInterval(200))
        lock.checkIdle(now: t0.addingTimeInterval(301))
        #expect(!lock.isLocked, "input at +200s moves the deadline to +500s")
        lock.checkIdle(now: t0.addingTimeInterval(501))
        #expect(lock.isLocked)
    }

    @Test("idle setting persists; Never disables the idle lock")
    func idleSettingPersists() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let t0 = Date()
        let lock = makeLock(db, idle: .never, now: t0)
        #expect(await lock.unlock())
        lock.checkIdle(now: t0.addingTimeInterval(86_400))
        #expect(!lock.isLocked)
        lock.idleLimit = .fifteenMinutes
        #expect(db.getSetting(AppLockManager.idleKey, defaultValue: "") == "15")
        let reread = AppLockManager(db: db, auth: BiometricAuth(forTesting: ()), observeApp: false, sweepTemporaryFiles: {})
        #expect(reread.idleLimit == .fifteenMinutes)
    }

    @Test("screen lock, screensaver, sleep and user switching lock the app")
    func systemEventsLock() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = makeLock(db, idle: .never, now: Date())
        for event in W2ShellAppLockSystemEvent.allCases {
            #expect(await lock.unlock())
            lock.handleSystemEvent(event)
            #expect(lock.isLocked, "\(event)")
        }
        lock.isEnabled = false
        lock.handleSystemEvent(.screenLocked)
        #expect(!lock.isLocked)
    }

    @Test("the real screen-lock distributed notification drives the lock")
    func observesDistributedScreenLock() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        db.setSetting(AppLockManager.enabledKey, value: "true")
        let auth = BiometricAuth(forTesting: ())
        auth.evaluateOverride = { true }
        let lock = AppLockManager(db: db, auth: auth, observeApp: true, sweepTemporaryFiles: {}, schedulesIdleTimer: false)
        #expect(lock.isObservingSystem)
        #expect(await lock.unlock())
        // NSWorkspace notifications are posted on NSWorkspace's own center.
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(lock.isLocked)
    }

    @Test("a lock that lands while the unlock prompt is up wins")
    func lockDuringPromptStaysLocked() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        var lockRef: AppLockManager?
        let lock = makeLock(db, idle: .never, allow: {
            // The Mac locks while Touch ID is on screen.
            lockRef?.handleSystemEvent(.screenLocked)
            return true
        }, now: Date())
        lockRef = lock
        lock.isEnabled = true
        #expect(lock.isLocked)
        lock.lock()
        let ok = await lock.unlock()
        #expect(!ok)
        #expect(lock.isLocked)
    }

    @Test("intents are refused while backgrounded past the timeout, before the lock screen shows")
    func blocksWhileDueToLock() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let t0 = Date()
        let lock = makeLock(db, idle: .never, now: t0)
        #expect(await lock.unlock())
        #expect(!lock.blocksBackgroundAccess(now: t0))
        lock.appResigned(now: t0)
        #expect(!lock.blocksBackgroundAccess(now: t0.addingTimeInterval(60)))
        #expect(lock.blocksBackgroundAccess(now: t0.addingTimeInterval(301)))
        #expect(!lock.isLocked, "the lock itself still waits for the app to come back")
    }

    // MARK: 1b. Intents bridge

    @Test("bridge: no window → not open; locked window → Unlock Omega Journal; multi-window safe")
    func bridgeRefusesWhileLocked() throws {
        IntentJournalBridge.resolveSource = { nil }
        defer { IntentJournalBridge.resolveSource = IntentJournalBridge.defaultResolveSource }
        #expect(throws: JournalIntentError.journalNotOpen) { try IntentJournalBridge.snapshot() }

        let locked = W2ShellFakeIntentSource(locked: true)
        IntentJournalBridge.resolveSource = { locked }
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.snapshot() }
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.notebooks() }
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.tags() }
        locked.locked = false
        #expect(try IntentJournalBridge.snapshot().records.count == 1)

        // Two windows (the registry answers): closing the newer one must not cut Siri off.
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        registry.keyWindow = { nil }
        registry.mainWindow = { nil }
        IntentJournalBridge.resolveSource = { IntentJournalBridge.source(in: registry) }
        #expect(!IntentJournalBridge.isAttached)
        let first = JournalViewModel(database: db)
        let second = JournalViewModel(database: db)
        let entryWindow = JournalViewModel(database: db)
        registry.register(entryWindow, kind: .entry)
        #expect(IntentJournalBridge.source(in: registry) === entryWindow, "only a one-entry window open: it answers")
        registry.register(first)
        registry.register(second)
        #expect(IntentJournalBridge.source(in: registry) === second, "the front journal window answers")
        registry.unregister(second)
        #expect(IntentJournalBridge.source(in: registry) === first)
        #expect(IntentJournalBridge.isAttached)
        registry.unregister(first)
        registry.unregister(entryWindow)
        #expect(!IntentJournalBridge.isAttached)
    }

    @Test("the refusal message tells the person to unlock")
    func appLockedMessage() {
        let text = String(localized: JournalIntentError.appLocked.localizedStringResource)
        #expect(text.contains("Unlock Omega Journal"))
    }

    // MARK: 2b. Registry: quit, errors

    @Test("quit asks every window, not just the newest")
    func quitChecksAllWindows() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        let older = JournalViewModel(database: db)
        let newer = JournalViewModel(database: db)
        registry.register(older)
        registry.register(newer)
        #expect(registry.quitDecision() == .terminate)
        let id = older.createEntry(title: "Q", body: "q").id
        older.saveWriterOverride = { _ in throw W2ShellInjectedSaveError() }
        var e = try #require(older.entry(id: id))
        e.body = "unsaved"
        older.autoSave(e)
        // The old single slot only asked the newest window (`newer`).
        #expect(newer.quitDecision() == .terminate)
        #expect(registry.quitDecision() == .confirm(unsavedCount: 1))
        older.saveWriterOverride = nil
        #expect(registry.quitDecision() == .terminate)
        registry.unregister(older)
        registry.unregister(newer)
        #expect(!registry.hasLiveWindows)
    }

    @Test("database errors go to the window in front, and buffer when none is left")
    func errorsRouteToFrontWindow() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        registry.keyWindow = { nil }
        registry.mainWindow = { nil }
        let a = JournalViewModel(database: db)
        let b = JournalViewModel(database: db)
        registry.register(a)
        registry.register(b)
        registry.noteActivated(a)
        db.onError?("Couldn't save")
        #expect(a.toast?.message == "Couldn't save")
        #expect(b.toast == nil)
        registry.unregister(a)
        registry.unregister(b)
        #expect(db.onError == nil)
        db.pendingErrors.removeAll()
    }

    @Test("closing a hidden editor in another window when the session locks", .lockState)
    func hiddenEditorClosesEverywhere() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        vm.sessionUnlockedOverride = true
        let entry = vm.createEntry(title: "Secret", body: "x", isHidden: true)
        #expect(vm.editingEntryId == entry.id)
        vm.hiddenSessionDidLock()
        #expect(vm.editingEntryId == entry.id, "still unlocked: nothing closes")
        vm.sessionUnlockedOverride = false
        vm.sessionDidChange()
        #expect(vm.editingEntryId == nil)
        let visible = vm.createEntry(title: "Plain", body: "y")
        vm.sessionDidChange()
        #expect(vm.editingEntryId == visible.id, "non-hidden editors stay open")
        vm.stopEditing()
    }

    // MARK: 4. Quit

    @Test("quit before the launch gate never touches the database")
    func quitBeforeGate() {
        var finished = 0
        var drained = 0
        let touched = W2ShellQuitWork.run(gatePassed: false, registry: W2ShellWindowRegistry(observeKeyWindows: false),
                                          drainQuickCaptures: { drained += 1 }, finishDatabase: { finished += 1 })
        #expect(!touched)
        #expect(finished == 0 && drained == 0)
    }

    @Test("quit after the gate flushes every window, saves window-less captures, finishes the DB")
    func quitAfterGate() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        QuickCaptureInbox.removeAll()
        defer { QuickCaptureInbox.removeAll() }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        let vm = JournalViewModel(database: db)
        registry.register(vm)
        let id = vm.createEntry(title: "T", body: "a").id
        var e = try #require(vm.entry(id: id))
        e.body = "typed just before quit"
        vm.autoSave(e)
        QuickCaptureInbox.submit(QuickCaptureItem(body: "late capture", mood: .neutral, tags: []))
        var finished = 0
        let touched = W2ShellQuitWork.run(gatePassed: true, registry: registry,
                                          drainQuickCaptures: {
                                              W2ShellQuickCaptureKeeper.drainWithoutWindow(
                                                  makeModel: { JournalViewModel(database: db) })
                                          },
                                          finishDatabase: { finished += 1 })
        #expect(touched && finished == 1)
        #expect(db.fetchEntry(id: id)?.body.contains("typed just before quit") == true)
        #expect(db.fetchAllEntriesForExport().contains { $0.body.contains("late capture") })
        #expect(QuickCaptureInbox.pendingCount == 0)
        registry.unregister(vm)
    }

    // MARK: 6. Quick Capture survival

    @Test("a capture with no window open is saved once the gate has passed, never before")
    func quickCaptureWithoutWindow() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        QuickCaptureInbox.removeAll()
        defer { QuickCaptureInbox.removeAll() }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        QuickCaptureInbox.submit(QuickCaptureItem(body: "menu bar thought", mood: .good, tags: ["idea"]))
        // Before the gate: stays queued (nothing may open the database).
        W2ShellQuickCaptureKeeper.drainIfNoWindow(registry: registry, gatePassed: false)
        #expect(QuickCaptureInbox.pendingCount == 1)
        // A window is open: it drains its own captures.
        let vm = JournalViewModel(database: db)
        registry.register(vm)
        W2ShellQuickCaptureKeeper.drainIfNoWindow(registry: registry, gatePassed: true)
        #expect(QuickCaptureInbox.pendingCount == 1)
        registry.unregister(vm)
        // No window, gate passed: a temporary model saves it.
        W2ShellQuickCaptureKeeper.drainWithoutWindow(makeModel: { JournalViewModel(database: db) })
        #expect(QuickCaptureInbox.pendingCount == 0)
        #expect(db.fetchAllEntriesForExport().contains { $0.body.contains("menu bar thought") })
        #expect(db.onError == nil, "the temporary model doesn't keep the error hook")
    }

    @Test("Dock/hotkey New Entry with no window waits for the next journal window")
    func pendingNewEntry() {
        W2ShellAppWideRequest.setPendingForTesting(true)
        #expect(W2ShellAppWideRequest.takePendingNewEntry())
        #expect(!W2ShellAppWideRequest.takePendingNewEntry())
    }

    // MARK: Activity

    @Test("input is throttled before it reaches App Lock")
    func activityThrottle() async throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let t0 = Date()
        let lock = makeLock(db, now: t0.addingTimeInterval(-1000))
        let auth = BiometricAuth(forTesting: ())
        W2ShellActivityMonitor.resetThrottleForTesting()
        W2ShellActivityMonitor.noteActivity(now: t0, lock: lock, auth: auth)
        #expect(lock.lastInteraction == t0)
        W2ShellActivityMonitor.noteActivity(now: t0.addingTimeInterval(0.2), lock: lock, auth: auth)
        #expect(lock.lastInteraction == t0)
        W2ShellActivityMonitor.noteActivity(now: t0.addingTimeInterval(2), lock: lock, auth: auth)
        #expect(lock.lastInteraction == t0.addingTimeInterval(2))
        W2ShellActivityMonitor.resetThrottleForTesting()
    }
}
