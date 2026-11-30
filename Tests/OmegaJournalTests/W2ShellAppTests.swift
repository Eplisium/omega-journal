import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

// App-level shell behaviour: App Lock idle / system events, intents refusal,
// per-window command routing, the window registry (quit, errors), legacy
// reminder migration, quit work, Quick Capture with no window, toasts.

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

@Suite("W2Shell app shell", .serialized, .lockState)
@MainActor
struct W2ShellAppTests {
    init() { _ = NSApplication.shared }

    private func tempDB() -> (DatabaseManager, URL) {
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("w2shell-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("att").path)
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
        IntentJournalBridge.detach()
        defer { IntentJournalBridge.detach() }
        #expect(throws: JournalIntentError.journalNotOpen) { try IntentJournalBridge.snapshot() }

        let locked = W2ShellFakeIntentSource(locked: true)
        IntentJournalBridge.attach(locked)
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.snapshot() }
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.notebooks() }
        #expect(throws: JournalIntentError.appLocked) { try IntentJournalBridge.tags() }
        locked.locked = false
        #expect(try IntentJournalBridge.snapshot().records.count == 1)

        // Two windows: closing the newer one must not cut Siri off.
        let second = W2ShellFakeIntentSource(locked: false)
        IntentJournalBridge.attach(second)
        IntentJournalBridge.attach(second)
        #expect(IntentJournalBridge.attachedCount == 2)
        IntentJournalBridge.detach(second)
        #expect(IntentJournalBridge.isAttached)
        #expect(try IntentJournalBridge.snapshot().records.first?.title == "Morning")
        IntentJournalBridge.detach(locked)
        #expect(!IntentJournalBridge.isAttached)
    }

    @Test("the refusal message tells the person to unlock")
    func appLockedMessage() {
        let text = String(localized: JournalIntentError.appLocked.localizedStringResource)
        #expect(text.contains("Unlock Omega Journal"))
    }

    // MARK: 2. Per-window commands

    @Test("a menu command runs once, in its own window (two windows, one Pin)")
    func commandRunsInOneWindow() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = JournalViewModel(database: db)
        let b = JournalViewModel(database: db)
        let entry = a.createEntry(title: "Shared", body: "x")
        a.stopEditing()
        b.reload()
        a.select(entry)
        b.select(try #require(b.entry(id: entry.id)))

        let ca = W2ShellWindowCommands(); ca.vm = a
        let cb = W2ShellWindowCommands(); cb.vm = b
        #expect(ca.state(assistAvailable: false).title(for: .togglePin) == "Pin")
        ca.perform(.togglePin)
        #expect(db.fetchEntry(id: entry.id)?.isPinned == true, "toggled exactly once")
        #expect(ca.state(assistAvailable: false).title(for: .togglePin) == "Unpin")
        #expect(b.entry(id: entry.id)?.isPinned == false, "the other window's model was not driven")

        var selection: SidebarItem? = .today
        ca.selection = Binding(get: { selection }, set: { selection = $0 })
        let before = db.fetchAllEntriesForExport().count
        ca.perform(.newEntry)
        #expect(db.fetchAllEntriesForExport().count == before + 1)
        #expect(selection == .all)
        ca.perform(.showCalendar)
        #expect(selection == .calendar)
    }

    @Test("view broadcasts are obeyed by the target window only")
    func routingAccepts() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = JournalViewModel(database: db)
        let b = JournalViewModel(database: db)
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        registry.keyWindow = { nil }
        registry.mainWindow = { nil }
        registry.register(a)
        registry.register(b)
        let targeted = Notification(name: .newEntry, object: nil, userInfo: [W2ShellCommandRouting.targetKey: a])
        #expect(W2ShellCommandRouting.accepts(targeted, vm: a, registry: registry))
        #expect(!W2ShellCommandRouting.accepts(targeted, vm: b, registry: registry))
        // An untargeted broadcast goes to the most recently used window only.
        let broadcast = Notification(name: .newEntry)
        #expect(W2ShellCommandRouting.accepts(broadcast, vm: b, registry: registry))
        #expect(!W2ShellCommandRouting.accepts(broadcast, vm: a, registry: registry))
        registry.noteActivated(a)
        #expect(W2ShellCommandRouting.accepts(broadcast, vm: a, registry: registry))
        // A model that never registered keeps the old behaviour.
        let loose = JournalViewModel(database: db)
        #expect(W2ShellCommandRouting.accepts(broadcast, vm: loose, registry: registry))
    }

    @Test("the key window is the command target, even when its window was reported before registering")
    func keyWindowTarget() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = JournalViewModel(database: db)
        let b = JournalViewModel(database: db)
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        let w1 = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
        let w2 = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
        registry.attach(window: w1, to: a)   // probe view ran before onAppear
        registry.register(a)
        registry.register(b)
        registry.attach(window: w2, to: b)
        #expect(registry.window(for: a) === w1)
        registry.keyWindow = { w1 }
        registry.mainWindow = { nil }
        #expect(registry.commandTarget() === a)
        registry.keyWindow = { nil }
        registry.mainWindow = { w2 }
        #expect(registry.commandTarget() === b)
        registry.unregister(a)
        registry.unregister(b)
    }

    @Test("every Format command maps to a Markdown command; shortcuts convert to SwiftUI")
    func formatAndShortcutBridging() {
        let format: [W2ShellMenuCommandID] = [.formatBold, .formatItalic, .formatStrikethrough, .formatCode,
                                              .formatHeading1, .formatHeading2, .formatHeading3, .formatBulletList,
                                              .formatNumberedList, .formatChecklist, .formatToggleTask, .formatQuote,
                                              .formatLink, .formatCodeBlock, .formatDivider]
        for id in format { #expect(W2ShellWindowCommands.markdownCommand(for: id) != nil, "\(id)") }
        #expect(W2ShellWindowCommands.markdownCommand(for: .togglePin) == nil)
        let zen = W2ShellShortcut(.returnKey, shift: true).keyboardShortcut
        #expect(zen.key == .return)
        #expect(zen.modifiers == [.command, .shift])
        let fav = W2ShellShortcut.ctrlCmd("l").keyboardShortcut
        #expect(fav.key == KeyEquivalent("l") && fav.modifiers == [.command, .control])
    }

    @Test("with no journal window focused only app-wide commands are offered")
    func unfocusedMenu() {
        let registry = W2ShellWindowRegistry.shared
        let hasTarget = registry.commandTarget(kind: .journal) != nil
        #expect(!W2ShellMenuCommands.isEnabled(.togglePin, focused: nil))
        #expect(W2ShellMenuCommands.isEnabled(.newEntry, focused: nil) == hasTarget)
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
        registry.register(b)   // b's init took db.onError; registering puts the router back
        registry.noteActivated(a)
        db.onError?("Couldn't save")
        #expect(a.toast?.message == "Couldn't save")
        #expect(b.toast == nil)
        registry.unregister(a)
        registry.unregister(b)
        #expect(db.onError == nil)
        db.pendingErrors.removeAll()
    }

    @Test("closing a hidden editor in another window when the session locks")
    func hiddenEditorClosesEverywhere() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        BiometricAuth.shared.setAuthenticatedForTesting(true)
        defer { BiometricAuth.shared.setAuthenticatedForTesting(false) }
        let vm = JournalViewModel(database: db)
        let entry = vm.createEntry(title: "Secret", body: "x", isHidden: true)
        #expect(vm.editingEntryId == entry.id)
        W2ShellWindowRegistry.closeHiddenEditor(vm)
        #expect(vm.editingEntryId == nil)
        let visible = vm.createEntry(title: "Plain", body: "y")
        W2ShellWindowRegistry.closeHiddenEditor(vm)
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
                                                  makeModel: { JournalViewModel(database: db) }, registry: registry)
                                          },
                                          finishDatabase: { finished += 1 })
        #expect(touched && finished == 1)
        #expect(db.fetchEntry(id: id)?.body.contains("typed just before quit") == true)
        #expect(db.fetchAllEntriesForExport().contains { $0.body.contains("late capture") })
        #expect(QuickCaptureInbox.pendingCount == 0)
        registry.unregister(vm)
    }

    // MARK: 5. Legacy reminder

    @Test("legacy daily reminder folds into the weekly review once, then stays off")
    func legacyReminderMigration() {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        db.setBool(SettingKey.reminderEnabled, true)
        db.setInt(SettingKey.reminderHour, 7)
        db.setInt(SettingKey.reminderMinute, 30)
        #expect(NotificationManager.migrateLegacyReminder(db: db) == .foldIntoWeeklyReview(hour: 7, minute: 30))
        #expect(!db.bool(SettingKey.reminderEnabled))
        #expect(db.getSetting("reviewWeeklyEnabled", defaultValue: "") == "true")
        #expect(db.getSetting("reviewHour", defaultValue: "") == "7")
        #expect(NotificationManager.pendingMigrationNotice != nil)
        NotificationManager.pendingMigrationNotice = nil
        #expect(NotificationManager.migrateLegacyReminder(db: db) == .nothing)
        let n = NotificationManager(db: db)
        #expect(!n.reminderEnabled)
        #expect(n.reviewSchedule.weeklyEnabled && n.reviewSchedule.hour == 7 && n.reviewSchedule.minute == 30)
    }

    @Test("legacy reminder is only switched off when a review reminder is already on")
    func legacyReminderWithReviewOn() {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        db.setBool(SettingKey.reminderEnabled, true)
        db.setSetting("reviewMonthlyEnabled", value: "true")
        db.setSetting("reviewHour", value: "18")
        #expect(NotificationManager.migrateLegacyReminder(db: db) == .disable)
        #expect(!db.bool(SettingKey.reminderEnabled))
        #expect(db.getSetting("reviewWeeklyEnabled", defaultValue: "false") == "false")
        #expect(db.getSetting("reviewHour", defaultValue: "") == "18")
        NotificationManager.pendingMigrationNotice = nil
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
        W2ShellQuickCaptureKeeper.drainWithoutWindow(makeModel: { JournalViewModel(database: db) }, registry: registry)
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

    // MARK: 7. Window titles

    @Test("journal window title: entry title, Hidden entry when locked, section otherwise")
    func mainWindowTitle() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        BiometricAuth.shared.setAuthenticatedForTesting(false)
        let vm = JournalViewModel(database: db)
        let entry = vm.createEntry(title: "Lake walk", body: "x")
        vm.stopEditing()
        vm.select(entry)
        #expect(W2ShellMainWindowTitle.title(vm: vm, selection: .all, appLocked: false)
                == W2ShellWindowTitle(title: "Lake walk", subtitle: "All Entries"))
        #expect(W2ShellMainWindowTitle.title(vm: vm, selection: .today, appLocked: false).title == "Today")
        #expect(W2ShellMainWindowTitle.title(vm: vm, selection: .all, appLocked: true).title == "Omega Journal")
        var hidden = entry
        hidden.isHidden = true
        vm.updateEntry(hidden)
        #expect(W2ShellMainWindowTitle.title(vm: vm, selection: .all, appLocked: false).title == "Hidden entry")
    }

    @Test("entry window builds behind its own launch gate and the App Lock cover")
    func entryWindowIsGated() {
        let view = W2ShellEntryWindow(entryId: "x")
        let name = String(describing: type(of: view.body))
        #expect(name.contains("W2ShellEntryWindowContent"))
        #expect(name.contains("AppLockGate"))
        #expect(W2ShellEntryWindow.sceneID == "entry")
    }

    // MARK: 8. Toasts

    @Test("toasts are announced with an Undo hint")
    func toastAnnouncement() {
        let toast = JournalViewModel.Toast(message: "Moved to Trash", actionLabel: "Undo")
        #expect(WindowToastHost.announcement(for: toast) == "Moved to Trash. Undo available, Command-Z")
        let error = JournalViewModel.Toast(message: "Couldn't export", actionLabel: nil, isError: true)
        #expect(WindowToastHost.announcement(for: error) == "Error: Couldn't export")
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
