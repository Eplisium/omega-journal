import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

// App-level shell behaviour, part 2: per-window command routing, legacy
// reminder migration, window titles, toasts. App Lock, quit and Quick
// Capture live in AppShellLockAndQuitTests.swift.

@Suite("W2Shell app shell: commands and windows", .serialized)
@MainActor
struct W2ShellAppTests {
    init() { TestHost.prepare() }

    private func tempDB() -> (DatabaseManager, URL) {
        let journal = TestJournal("w2shell")
        return (journal.db, journal.directory)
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

    // MARK: 7. Window titles

    @Test("journal window title: entry title, Hidden entry when locked, section otherwise", .lockState)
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
}
