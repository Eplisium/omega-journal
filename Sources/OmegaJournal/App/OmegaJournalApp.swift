import SwiftUI
import OmegaJournalCore
import AppKit

// MARK: - App Entry Point

@main
struct OmegaJournalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // Not @AppStorage: see QuickCapturePresence for the launch hang this caused.
    @State private var quickCapture = QuickCapturePresence()

    var body: some Scene {
        WindowGroup(id: AppScenes.journalID) {
            LaunchGateView()
                .frame(minWidth: 940, minHeight: 620)
                .modifier(AppURLHandling()) // omegajournal:// links (widget); queued until unlocked
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1200, height: 780)
        // Menus read the focused window's commands (MenuCommands), so
        // each command runs once, in the window in front.
        .commands { MenuCommands() }

        // One entry per window (File ▸ Open in New Window, ⌥⌘O).
        WindowGroup("Entry", id: EntryWindow.sceneID, for: String.self) { $entryId in
            EntryWindow(entryId: entryId)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 760, height: 720)

        // Native Settings window (⌘, via the standard app-menu item). Shows a
        // placeholder until a journal window — and so the unlocked database —
        // exists; see `SettingsWindowRoot`.
        Settings {
            SettingsWindowRoot()
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra("Quick Capture", systemImage: "square.and.pencil", isInserted: quickCapture.binding) {
            QuickCaptureView()
        }
        .menuBarExtraStyle(.window)
    }
}

enum AppScenes {
    static let journalID = "journal"
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Opens the "launch" signpost interval; the first real frame closes it.
        OJLaunchSignpost.begin()
        // Before launch finishes, or a review-reminder click that launched the app is dropped.
        NotificationDelegateInstaller.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Only a raw `.build` binary run from a shell needs this; a bundled
        // app launched in the background (Shortcuts/Siri intents) must not
        // steal focus. See `LaunchActivation`.
        if LaunchActivation.shouldForceActivateThisLaunch {
            NSApp.activate(ignoringOtherApps: true)
        }
        GlobalHotkey.shared.syncRegistration()
        // MetricKit payloads + crash reports into the local diagnostics folder.
        MetricDiagnostics.shared.start()
        // Direct (DMG) build only; a no-op in the App Store build.
        UpdateChecker.shared.startAutomaticChecks()
    }

    /// Dock right-click menu.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "New Entry", action: #selector(dockNewEntry), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func dockNewEntry() {
        NSApp.activate(ignoringOtherApps: true)
        MainActor.assumeIsolated { AppWideRequest.newEntry() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Touch ID / password dialogs resign the app — don't lock mid-prompt.
        guard !BiometricAuth.shared.isAuthenticating else { return }
        // Default ON (preserves the original behaviour); Settings can disable it.
        let lockOnResign = UserDefaults.standard.object(forKey: ShellPrefs.lockOnResignKey) as? Bool ?? true
        guard lockOnResign else { return }
        WindowRegistry.shared.lockHiddenEntriesEverywhere()
    }

    /// With the Quick Capture menu bar item shown, closing the last window
    /// keeps the app (and the item) running. Reads the setting directly —
    /// never through an observed App property (see `QuickCapturePresence`).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        AppLifecyclePolicy.terminatesAfterLastWindowClosed(
            quickCaptureInMenuBar: QuickCapturePresence.read(.standard))
    }

    /// Warn before quitting while a save has failed. Every window flushes and
    /// retries first, so this only asks when text is genuinely unsaved.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            // Before the launch gate nothing can be unsaved, and asking would open the database.
            guard LaunchState.gatePassed,
                  case .confirm(let count) = QuitGuard.decision() else { return .terminateNow }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = SaveUnsavedPresentation.quitAlertTitle
            alert.informativeText = SaveUnsavedPresentation.quitAlertMessage(unsavedCount: count)
            alert.addButton(withTitle: SaveUnsavedPresentation.quitCancelButton)
            alert.addButton(withTitle: SaveUnsavedPresentation.quitAnywayButton)
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Flush every window's debounced autosave, save Quick Captures that
        // had no window, purge expired Trash — but only if a launch gate
        // adopted the key. Quitting at the gate (or from the menu bar item
        // before unlocking) must not open, migrate or prompt for the journal.
        MainActor.assumeIsolated {
            UpdateChecker.shared.stopAutomaticChecks()
            _ = QuitWork.run()
        }
    }
}

/// Global hotkey / Dock "New Entry": the front journal window makes the
/// entry; with no journal window (the app stays alive for the menu bar
/// item), a new window opens and makes it.
@MainActor
enum AppWideRequest {
    /// Set when New Entry is asked for with no window; the next journal
    /// window to appear runs it.
    private(set) static var pendingNewEntry = false

    static func newEntry(registry: WindowRegistry = .shared) {
        if registry.commandTarget(kind: .journal) != nil {
            WindowCommandRouting.performAppWide(.newEntry, registry: registry)
            return
        }
        pendingNewEntry = true
        // A WindowGroup window reopens on the standard reopen path.
        if let open = WindowOpener.openWindow {
            open(id: AppScenes.journalID)
        } else {
            NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
        }
    }

    /// Called by a journal window once it is registered.
    static func takePendingNewEntry() -> Bool {
        defer { pendingNewEntry = false }
        return pendingNewEntry
    }

    #if DEBUG
    static func setPendingForTesting(_ value: Bool) { pendingNewEntry = value }
    #endif
}

/// The last `openWindow` action a SwiftUI view saw, for AppKit callers.
@MainActor
enum WindowOpener {
    static var openWindow: OpenWindowAction?
}

/// Bridge from the AppDelegate to the view-owned models. `check` stays as a
/// test/compat override; by default every live window is asked.
@MainActor enum QuitGuard {
    static var check: (() -> SaveQuitDecision)?

    static func decision(registry: WindowRegistry = .shared) -> SaveQuitDecision {
        check?() ?? registry.quitDecision()
    }
}

enum ShellPrefs {
    static let lockOnResignKey = "shell.lockHiddenOnResignActive"
    // Sidebar disclosure state (@AppStorage).
    static let sidebarCollapsedTags = "shell.sidebar.collapsedTags"
    static let sidebarLibraryExpanded = "shell.sidebar.libraryExpanded"
    static let sidebarMoodsExpanded = "shell.sidebar.moodsExpanded"
    static let sidebarNotebooksExpanded = "shell.sidebar.notebooksExpanded"
    static let sidebarReflectExpanded = "shell.sidebar.reflectExpanded"
    static let sidebarSmartExpanded = "shell.sidebar.smartExpanded"
    static let sidebarStorageExpanded = "shell.sidebar.storageExpanded"
    static let sidebarTagsExpanded = "shell.sidebar.tagsExpanded"
}
