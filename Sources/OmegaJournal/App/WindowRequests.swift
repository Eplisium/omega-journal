import Foundation
import Observation

// MARK: - Per-window requests
//
// App-internal signals no longer go through NotificationCenter: window
// commands are `WindowRequests` on the target window's model, Quick Capture
// and Siri/Shortcuts commands go to the command-target window
// (`W2ShellQuickCaptureKeeper.deliver`, `AppCommandHandling.deliver`), hidden
// entries lock through `W2ShellWindowRegistry.lockHiddenEntriesEverywhere`,
// and quit flushes through `W2ShellWindowRegistry.flushAll`.
//
// NotificationCenter is left only at system / framework boundaries:
// - AppKit/Foundation events: NSWindow.didBecomeKey (registry key tracking),
//   NSWindow move/resize/close (OmegaHoverCard), NSCalendarDayChanged
//   (ContentView counts, GoalManager, widget publisher), NSApplication
//   willResignActive / didBecomeActive / willTerminate (widget publisher,
//   ReviewReminderScheduler, temp-file cleanup), UserDefaults.didChange
//   (QuickCapturePresence), NSUndoManager undo/redo and NSTextView TextKit 1
//   switch (editor), workspace sleep/screen-lock events (AppLockManager).
// - `.reviewRequested`: posted from the UNUserNotificationCenter delegate,
//   which runs outside SwiftUI with no window to address; the payload waits in
//   `ReviewRequestInbox`.
// - `.smartAssistSettingChanged`: an app-wide setting changed; every open
//   editor and Ask panel (any window) must re-check whether help is offered.
//   A true broadcast, not a command for one window.

/// Something one window's views should do that its model can't do alone
/// (focus a field, present a sheet, format the body's selection). Menu
/// commands, the command palette and quick actions send these to exactly one
/// window's model (`JournalViewModel.windowRequests`); the window's views
/// react with `.onChange(of: vm.windowRequests.latest)`. They replaced
/// NotificationCenter broadcasts that every window received and had to filter
/// (`W2ShellCommandRouting.accepts`).
enum WindowRequest: Equatable {
    /// Select All Entries and create an entry (views without the command object).
    case newEntry
    /// Select All Entries and open the template picker.
    case templatePicker
    case focusSearch
    /// Move the list selection by this many rows (+1 next, -1 previous).
    case step(Int)
    case askJournal
    case writingHelp
    case goDeeper
    case format(MarkdownCommand)
    /// Help ▸ Keyboard Shortcuts: open Settings on About.
    case showShortcuts
}

/// One window's request channel. Holds the latest request until a view takes
/// it; a request no view takes (Ask Journal with no presenter, Format with no
/// editor) does nothing, and is replaced by the next one. Sending is
/// synchronous; views act on their next update, with the window's current
/// state (never a value captured when they subscribed).
@MainActor
@Observable
final class WindowRequests {
    struct Delivery: Equatable {
        let serial: Int
        let request: WindowRequest
    }

    /// The request waiting for a view; nil once taken.
    private(set) var latest: Delivery?
    @ObservationIgnored private var serial = 0

    func send(_ request: WindowRequest) {
        serial += 1
        latest = Delivery(serial: serial, request: request)
    }

    /// The waiting request if `match` accepts it. Taking it marks it handled,
    /// so a request acts once even if another view observes the channel.
    func take<T>(_ match: (WindowRequest) -> T?) -> T? {
        guard let delivery = latest, let value = match(delivery.request) else { return nil }
        latest = nil
        return value
    }

    /// Takes the waiting request if it is `request`.
    func take(_ request: WindowRequest) -> Bool {
        take { $0 == request ? true : nil } ?? false
    }
}
