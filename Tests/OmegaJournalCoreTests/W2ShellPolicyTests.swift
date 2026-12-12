import Foundation
import SwiftUI
import Testing
@testable import OmegaJournalCore

// Pure shell policies (Core): shortcut map, command state, window titles,
// App Lock idle / system events, legacy reminder plan, toasts, tips.

@Suite("W2Shell shortcut map")
struct W2ShellShortcutMapTests {
    @Test("no menu or in-view shortcut collides with another or with a standard macOS shortcut")
    func mapIsConflictFree() {
        #expect(ShortcutMap.conflicts() == [])
    }

    @Test("the three audited conflicts are remapped")
    func auditedConflictsRemapped() {
        let all = Set(ShortcutMap.menu.values)
        // ⌃⌘F Enter Full Screen, ⌘E Use Selection for Find, ⇧⌘S Save As.
        #expect(!all.contains(.ctrlCmd("f")))
        #expect(!all.contains(.cmd("e")))
        #expect(!all.contains(.shiftCmd("s")))
        #expect(ShortcutMap.display(for: .zenMode) == "⇧⌘↩")
        #expect(ShortcutMap.display(for: .editEntry) == "⌘↩")
        #expect(ShortcutMap.display(for: .toggleFavorite) == "⌃⌘L")
        #expect(ShortcutMap.display(for: .togglePin) == "⌃⌘P")
        #expect(ShortcutMap.display(for: .duplicate) == "⌘D")
        #expect(ShortcutMap.display(for: .askJournal) == "⌥⌘A")
        #expect(ShortcutMap.display(for: .openInNewWindow) == "⌥⌘O")
        #expect(ShortcutMap.display(for: .suggestTitleAndTags) == "")
    }

    @Test("the pre-wave-2 bindings are all flagged by the checker (RED evidence)")
    func oldBindingsWouldConflict() {
        let old: [KeyShortcut] = [.ctrlCmd("f"), .cmd("e"), .shiftCmd("s"), .shiftCmd("p"), .ctrlCmd("d"), .shiftCmd("a")]
        for shortcut in old {
            #expect(ShortcutMap.systemReserved.contains(shortcut), "\(shortcut.display)")
        }
    }

    @Test("identity is case-insensitive and display uses HIG modifier order")
    func identityAndDisplay() {
        #expect(KeyShortcut.cmd("E") == KeyShortcut.cmd("e"))
        #expect(Set([KeyShortcut.cmd("E"), .cmd("e")]).count == 1)
        #expect(KeyShortcut(.character("f"), shift: true, option: true, control: true).display == "⌃⌥⇧⌘F")
        #expect(KeyShortcut(.returnKey, shift: true).display == "⇧⌘↩")
    }

    @Test("the Settings shortcut list comes from the map")
    func helpRows() {
        let rows = ShortcutHelp.rows
        #expect(rows.contains { $0.keys == "⇧⌘↩" && $0.label == "Zen mode" })
        #expect(rows.contains { $0.keys == "⌘↩" })
        #expect(rows.contains { $0.keys == "⌥⌘A" && $0.label == "Ask your journal" })
        #expect(rows.contains { $0.keys == "⌃⌘A" })
        // An even count keeps the two-column grid without a ragged last row.
        #expect(rows.count % 2 == 0)
        #expect(!rows.contains { $0.keys.contains("⌃⌘F") || $0.keys == "⌘E" })
        #expect(rows.allSatisfy { !$0.keys.isEmpty })
    }

    @Test("every command has a title and every menu shortcut is unique")
    func uniqueness() {
        let values = Array(ShortcutMap.menu.values)
        #expect(Set(values).count == values.count)
        for id in MenuCommandID.allCases {
            #expect(!EntryCommandState.none.title(for: id).isEmpty)
        }
    }
}

@Suite("W2Shell command state")
struct W2ShellCommandStateTests {
    @Test("titles follow the entry's state")
    func stateAwareTitles() {
        var s = EntryCommandState(hasEntry: true)
        #expect(s.title(for: .togglePin) == "Pin")
        #expect(s.title(for: .toggleFavorite) == "Favorite")
        #expect(s.title(for: .toggleArchive) == "Archive")
        s.isPinned = true; s.isFavorite = true; s.isArchived = true; s.isZenMode = true
        #expect(s.title(for: .togglePin) == "Unpin")
        #expect(s.title(for: .toggleFavorite) == "Unfavorite")
        #expect(s.title(for: .toggleArchive) == "Unarchive")
        #expect(s.title(for: .zenMode) == "Exit Zen Mode")
    }

    @Test("entry commands need an entry that isn't in the Trash")
    func entryCommandsNeedAnEntry() {
        let none = EntryCommandState(showsEntryList: true)
        for id in [MenuCommandID.togglePin, .toggleFavorite, .toggleArchive, .duplicate, .editEntry, .exportEntry, .openInNewWindow] {
            #expect(!none.isEnabled(id), "\(id)")
        }
        let trashed = EntryCommandState(hasEntry: true, isTrashed: true)
        #expect(!trashed.isEnabled(.togglePin))
        #expect(!trashed.isEnabled(.openInNewWindow))
        #expect(trashed.isEnabled(.exportEntry))
        let ok = EntryCommandState(hasEntry: true)
        #expect(ok.isEnabled(.togglePin) && ok.isEnabled(.editEntry) && ok.isEnabled(.openInNewWindow))
    }

    @Test("⌘↩ Edit Entry steps aside while editing or while the palette is open")
    func editEntryYieldsCommandReturn() {
        #expect(!EntryCommandState(hasEntry: true, isEditing: true).isEnabled(.editEntry))
        #expect(!EntryCommandState(hasEntry: true, isPaletteOpen: true).isEnabled(.editEntry))
        // Zen mode (⇧⌘↩) only applies to an open editor.
        #expect(!EntryCommandState(hasEntry: true).isEnabled(.zenMode))
        #expect(EntryCommandState(hasEntry: true, isEditing: true).isEnabled(.zenMode))
    }

    @Test("Format menu applies only to an open editor")
    func formatNeedsEditor() {
        #expect(!EntryCommandState(hasEntry: true).isEnabled(.formatBold))
        #expect(EntryCommandState(hasEntry: true, isEditing: true).isEnabled(.formatBold))
    }

    @Test("next/previous need the entry list and no editor")
    func navigation() {
        #expect(EntryCommandState(showsEntryList: true).isEnabled(.nextEntry))
        #expect(!EntryCommandState(showsEntryList: false).isEnabled(.nextEntry))
        #expect(!EntryCommandState(isEditing: true, showsEntryList: true).isEnabled(.previousEntry))
    }

    @Test("a one-entry window keeps entry commands, hands app-wide ones to a journal window")
    func entryWindow() {
        let s = EntryCommandState(hasEntry: true, isEntryWindow: true)
        #expect(s.isEnabled(.togglePin))
        #expect(!s.isEnabled(.openInNewWindow))
        #expect(!s.isEnabled(.commandPalette))
        #expect(!s.isEnabled(.showCalendar))
        #expect(s.isEnabled(.newEntry))
        #expect(EntryCommandState.isAppWide(.newEntry))
        #expect(!EntryCommandState.isAppWide(.togglePin))
    }

    @Test("writing help needs availability, an editor, and an unlocked entry")
    func assist() {
        #expect(!EntryCommandState(hasEntry: true, isEditing: true).isEnabled(.goDeeper))
        #expect(EntryCommandState(hasEntry: true, isEditing: true, assistAvailable: true).isEnabled(.goDeeper))
        #expect(!EntryCommandState(hasEntry: true, isLockedHidden: true, isEditing: true, assistAvailable: true)
            .isEnabled(.suggestTitleAndTags))
    }
}

@Suite("W2Shell window title")
struct W2ShellWindowTitleTests {
    @Test("shows the entry title with the section as subtitle")
    func entryTitle() {
        let t = WindowTitleFormat.compute(section: "All Entries", entryTitle: "  Morning pages ", entryIsHidden: false,
                                           hiddenLocked: true, isEditing: false, appLocked: false)
        #expect(t == WindowTitleFormat(title: "Morning pages", subtitle: "All Entries"))
        let editing = WindowTitleFormat.compute(section: "All Entries", entryTitle: "", entryIsHidden: false,
                                                 hiddenLocked: true, isEditing: true, appLocked: false)
        #expect(editing == WindowTitleFormat(title: "Untitled", subtitle: "Editing · All Entries"))
    }

    @Test("a locked hidden entry never shows its title")
    func hiddenMasked() {
        let t = WindowTitleFormat.compute(section: "Hidden", entryTitle: "Therapy notes", entryIsHidden: true,
                                           hiddenLocked: true, isEditing: false, appLocked: false)
        #expect(t.title == "Hidden entry")
        let unlocked = WindowTitleFormat.compute(section: "Hidden", entryTitle: "Therapy notes", entryIsHidden: true,
                                                  hiddenLocked: false, isEditing: false, appLocked: false)
        #expect(unlocked.title == "Therapy notes")
    }

    @Test("App Lock hides every title, and no entry shows the section")
    func appLockedAndSections() {
        let locked = WindowTitleFormat.compute(section: "All Entries", entryTitle: "Anything", entryIsHidden: false,
                                                hiddenLocked: false, isEditing: true, appLocked: true)
        #expect(locked == WindowTitleFormat(title: "Omega Journal", subtitle: "Locked"))
        let today = WindowTitleFormat.compute(section: "Today", entryTitle: nil, entryIsHidden: false,
                                               hiddenLocked: true, isEditing: false, appLocked: false)
        #expect(today == WindowTitleFormat(title: "Today", subtitle: ""))
    }
}

@Suite("W2Shell App Lock idle policy")
struct W2ShellAppLockIdlePolicyTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("settings values and parsing")
    func values() {
        #expect(AppLockIdle.allCases.map(\.rawValue) == [0, 1, 5, 15, 60])
        #expect(AppLockIdle(storedValue: "15") == .fifteenMinutes)
        #expect(AppLockIdle(storedValue: "7") == .never)
        #expect(AppLockIdle(storedValue: "") == .never)
        #expect(AppLockIdle.never.seconds == nil)
        #expect(AppLockIdle.oneHour.seconds == 3600)
    }

    @Test("idle expiry and time left")
    func expiry() {
        #expect(!AppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: t0.addingTimeInterval(299), idle: .fiveMinutes))
        #expect(AppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: t0.addingTimeInterval(300), idle: .fiveMinutes))
        #expect(!AppLockIdlePolicy.isIdleExpired(lastInteraction: t0, now: t0.addingTimeInterval(1e6), idle: .never))
        #expect(AppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: t0.addingTimeInterval(60), idle: .fiveMinutes) == 240)
        #expect(AppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: t0.addingTimeInterval(900), idle: .fiveMinutes) == 0)
        #expect(AppLockIdlePolicy.secondsUntilDue(lastInteraction: t0, now: t0, idle: .never) == nil)
    }

    @Test("every 'away' system event locks when App Lock is on, none when off")
    func systemEvents() {
        for event in AppLockSystemEvent.allCases {
            #expect(AppLockIdlePolicy.shouldLock(on: event, enabled: true))
            #expect(!AppLockIdlePolicy.shouldLock(on: event, enabled: false))
        }
        #expect(AppLockSystemEvent.screenLocked.distributedName == "com.apple.screenIsLocked")
        #expect(AppLockSystemEvent.screensaverStarted.distributedName == "com.apple.screensaver.didstart")
    }

    @Test("Siri/Shortcuts are refused while locked or due to lock")
    func backgroundAccess() {
        func blocks(enabled: Bool = true, locked: Bool = false, timeout: AppLockTimeout = .fiveMinutes,
                    lastActive: Date? = nil, idle: AppLockIdle = .never, after: TimeInterval) -> Bool {
            AppLockIdlePolicy.blocksBackgroundAccess(enabled: enabled, isLocked: locked, timeout: timeout,
                                                           lastActive: lastActive, lastInteraction: t0, idle: idle,
                                                           now: t0.addingTimeInterval(after))
        }
        #expect(!blocks(enabled: false, locked: true, after: 0))
        #expect(blocks(locked: true, after: 0))
        #expect(!blocks(lastActive: t0, after: 60))
        #expect(blocks(lastActive: t0, after: 301))
        #expect(blocks(timeout: .immediately, lastActive: t0, after: 1))
        #expect(!blocks(timeout: .never, lastActive: t0, after: 1e6))
        #expect(blocks(idle: .oneMinute, after: 61))
        #expect(!blocks(idle: .oneMinute, after: 30))
    }

    @Test("background-timeout label no longer claims launch-only")
    func neverLabel() {
        #expect(AppLockTimeout.never.label == "At launch and when the Mac locks")
    }
}

@Suite("W2Shell lifecycle, reminders, toasts, tips")
struct W2ShellPolicyTests {
    @Test("legacy daily reminder: off → nothing; with a review reminder → disable; else fold into weekly")
    func legacyPlan() {
        #expect(LegacyReminderPlan.plan(legacyEnabled: false, legacyHour: 9, legacyMinute: 0,
                                               weeklyReviewEnabled: false, monthlyReviewEnabled: false) == .nothing)
        #expect(LegacyReminderPlan.plan(legacyEnabled: true, legacyHour: 9, legacyMinute: 0,
                                               weeklyReviewEnabled: false, monthlyReviewEnabled: true) == .disable)
        #expect(LegacyReminderPlan.plan(legacyEnabled: true, legacyHour: 7, legacyMinute: 45,
                                               weeklyReviewEnabled: false, monthlyReviewEnabled: false)
                == .foldIntoWeeklyReview(hour: 7, minute: 45))
        #expect(LegacyReminderPlan.plan(legacyEnabled: true, legacyHour: 99, legacyMinute: -3,
                                               weeklyReviewEnabled: false, monthlyReviewEnabled: false)
                == .foldIntoWeeklyReview(hour: 20, minute: 0))
        #expect(LegacyReminderPlan.nothing.userMessage == nil)
        #expect(LegacyReminderPlan.disable.userMessage != nil)
    }

    @Test("menu bar Quick Capture keeps the app alive; quit touches the DB only after the gate")
    func lifecycle() {
        #expect(!AppLifecyclePolicy.terminatesAfterLastWindowClosed(quickCaptureInMenuBar: true))
        #expect(AppLifecyclePolicy.terminatesAfterLastWindowClosed(quickCaptureInMenuBar: false))
        #expect(!AppLifecyclePolicy.touchesDatabaseAtQuit(launchGatePassed: false))
        #expect(AppLifecyclePolicy.touchesDatabaseAtQuit(launchGatePassed: true))
    }

    @Test("toast announcements")
    func toastText() {
        #expect(ToastAnnouncement.text(message: "Moved to Trash", actionLabel: "Undo", isError: false)
                == "Moved to Trash. Undo available, Command-Z")
        #expect(ToastAnnouncement.text(message: "Save failed", actionLabel: nil, isError: true) == "Error: Save failed")
        #expect(ToastAnnouncement.text(message: "Done", actionLabel: "Undo", isError: false, undoShortcut: nil)
                == "Done. Undo available")
        #expect(ToastAnnouncement.undoShortcutActive(hasAction: true, isEditing: false, paletteOpen: false))
        #expect(!ToastAnnouncement.undoShortcutActive(hasAction: true, isEditing: true, paletteOpen: false))
        #expect(!ToastAnnouncement.undoShortcutActive(hasAction: true, isEditing: false, paletteOpen: true))
        #expect(!ToastAnnouncement.undoShortcutActive(hasAction: false, isEditing: false, paletteOpen: false))
    }

    @Test("tips: three, once each, default on, never in the test runner")
    func tips() {
        #expect(TipsPolicy.tipIDs.count == 3)
        #expect(Set(TipsPolicy.tipIDs).count == 3)
        #expect(TipsPolicy.maxDisplayCount == 1)
        #expect(TipsPolicy.showsTips(storedValue: nil))
        #expect(!TipsPolicy.showsTips(storedValue: false))
        #expect(!TipsPolicy.shouldConfigure(isTestRunner: true, bundleIdentifier: "x"))
        #expect(!TipsPolicy.shouldConfigure(isTestRunner: false, bundleIdentifier: nil))
        #expect(TipsPolicy.shouldConfigure(isTestRunner: false, bundleIdentifier: "net.example.app"))
    }
}
