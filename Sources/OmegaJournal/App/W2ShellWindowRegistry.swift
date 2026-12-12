import AppKit
import SwiftUI
import OmegaJournalCore

// MARK: - Live journal windows
//
// Several things used to be single slots that the last window to appear took
// over: the quit guard (`QuitGuard.check`), the database error hook
// (`db.onError`), the Siri/Shortcuts bridge (`IntentJournalBridge`) and the
// Settings window's model (`SettingsHost`). With two windows, closing the
// newer one left the quit guard pointing at nothing (quit stopped asking about
// unsaved text) and database errors were swallowed. Every journal window (and
// every one-entry window) registers here instead, and this is the app's one
// definition of "the window in front": quit asks all of them, errors go to the
// window in front, app-wide requests and Siri go to `commandTarget`, and the
// Settings window edits `frontJournal`.

@MainActor
@Observable
final class W2ShellWindowRegistry {
    static let shared = W2ShellWindowRegistry()

    enum Kind: Equatable { case journal, entry }

    private final class Slot {
        weak var vm: JournalViewModel?
        weak var window: NSWindow?
        weak var commands: W2ShellWindowCommands?
        let kind: Kind
        var stamp: Int
        init(vm: JournalViewModel, kind: Kind, commands: W2ShellWindowCommands?, stamp: Int) {
            self.vm = vm; self.kind = kind; self.commands = commands; self.stamp = stamp
        }
    }

    @ObservationIgnored private var slots: [Slot] = []
    /// Windows reported before their model registered (the probe view can
    /// move into its window before `onAppear`).
    @ObservationIgnored private var pendingWindows: [ObjectIdentifier: WeakWindow] = [:]
    private final class WeakWindow { weak var window: NSWindow?; init(_ w: NSWindow?) { window = w } }
    @ObservationIgnored private var clock = 0
    /// The only observed state: bumped whenever the set or order of windows
    /// changes, so views reading `frontJournal` follow it.
    private var revision = 0
    @ObservationIgnored private var keyObserver: NSObjectProtocol?
    /// Test seams: which window AppKit considers key / main.
    @ObservationIgnored var keyWindow: () -> NSWindow? = { NSApp?.keyWindow }
    @ObservationIgnored var mainWindow: () -> NSWindow? = { NSApp?.mainWindow }
    /// Test seam: how a window is brought forward (`bringForward`).
    @ObservationIgnored var orderFront: (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }

    init(observeKeyWindows: Bool = true) {
        guard observeKeyWindows else { return }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { self?.windowBecameKey(window) }
        }
    }

    // MARK: Registration

    func register(_ vm: JournalViewModel, kind: Kind = .journal, commands: W2ShellWindowCommands? = nil) {
        prune()
        clock += 1
        if let slot = slots.first(where: { $0.vm === vm }) {
            slot.stamp = clock
            if let commands { slot.commands = commands }
        } else {
            slots.append(Slot(vm: vm, kind: kind, commands: commands, stamp: clock))
        }
        revision &+= 1
        vm.windowRegistry = self
        if let pending = pendingWindows.removeValue(forKey: ObjectIdentifier(vm)), let window = pending.window {
            attach(window: window, to: vm)
        }
        installErrorRouter(on: vm.db)
    }

    func unregister(_ vm: JournalViewModel) {
        let db = vm.db
        slots.removeAll { $0.vm == nil || $0.vm === vm }
        revision &+= 1
        pendingWindows[ObjectIdentifier(vm)] = nil
        if vm.windowRegistry === self { vm.windowRegistry = nil }
        // Nobody left to show this database's errors: let it buffer them for
        // the next window (`DatabaseManager.onError` buffers while nil).
        if !slots.contains(where: { $0.vm?.db === db }) { db.onError = nil }
    }

    func attach(window: NSWindow?, to vm: JournalViewModel) {
        guard let slot = slots.first(where: { $0.vm === vm }) else {
            pendingWindows[ObjectIdentifier(vm)] = WeakWindow(window)
            return
        }
        slot.window = window
        if let window, window === keyWindow() { markActive(slot) }
    }

    func noteActivated(_ vm: JournalViewModel) {
        guard let slot = slots.first(where: { $0.vm === vm }) else { return }
        markActive(slot)
    }

    private func windowBecameKey(_ window: NSWindow?) {
        guard let window, let slot = slots.first(where: { $0.window === window }) else { return }
        markActive(slot)
    }

    private func markActive(_ slot: Slot) {
        clock += 1
        slot.stamp = clock
        revision &+= 1
    }

    private func prune() { slots.removeAll { $0.vm == nil } }

    // MARK: Queries

    /// Live models, least recently used first.
    func liveModels(kind: Kind? = nil) -> [JournalViewModel] {
        prune()
        return slots.filter { kind == nil || $0.kind == kind }.sorted { $0.stamp < $1.stamp }.compactMap(\.vm)
    }

    var hasLiveWindows: Bool { !liveModels().isEmpty }

    /// The journal window used most recently (the last one to become key, or
    /// to register). Observed: the Settings window edits this model and
    /// follows it as windows open, close and take focus.
    var frontJournal: JournalViewModel? {
        _ = revision
        return liveModels(kind: .journal).last
    }

    func isRegistered(_ vm: JournalViewModel) -> Bool { slots.contains { $0.vm === vm } }

    /// The journal window that obeys app-wide requests (menu commands with no
    /// focused window, the Dock menu, the global hotkey, Quick Capture):
    /// the key window, else the main window, else the most recently used one.
    func commandTarget(kind: Kind = .journal) -> JournalViewModel? {
        prune()
        let candidates = slots.filter { $0.kind == kind && $0.vm != nil }
        if let key = keyWindow(), let slot = candidates.first(where: { $0.window === key }) { return slot.vm }
        if let main = mainWindow(), let slot = candidates.first(where: { $0.window === main }) { return slot.vm }
        return candidates.max { $0.stamp < $1.stamp }?.vm
    }

    func commands(for vm: JournalViewModel?) -> W2ShellWindowCommands? {
        guard let vm else { return nil }
        return slots.first { $0.vm === vm }?.commands
    }

    func window(for vm: JournalViewModel) -> NSWindow? { slots.first { $0.vm === vm }?.window }

    /// The other live windows' models on `vm`'s database (journal and entry
    /// windows alike). They are told about `vm`'s writes (`JournalViewModel+Peers`).
    func peers(of vm: JournalViewModel) -> [JournalViewModel] {
        liveModels().filter { $0 !== vm && $0.db === vm.db }
    }

    /// Brings `vm`'s window to the front. False when it has no window yet.
    @discardableResult
    func bringForward(_ vm: JournalViewModel) -> Bool {
        guard let slot = slots.first(where: { $0.vm === vm }), let window = slot.window else { return false }
        orderFront(window)
        markActive(slot)
        return true
    }

    // MARK: Quit and errors

    /// Flushes and retries every window's autosave; asks only if something,
    /// in any window, is still unsaved.
    func quitDecision() -> SaveQuitDecision {
        var unsaved = 0
        for vm in liveModels() {
            if case .confirm(let count) = vm.quitDecision() { unsaved += count }
        }
        return SaveQuitDecision.decide(unsavedCount: unsaved)
    }

    func flushAll() {
        for vm in liveModels() { vm.flushPendingSave() }
    }

    /// Points `db.onError` at whichever registered window is in front. The
    /// only place the app sets the hook: models never touch it, and while no
    /// window shows a database its errors wait in `pendingErrors` (installing
    /// the router hands them over).
    func installErrorRouter(on db: DatabaseManager) {
        db.onError = { [weak self, weak db] message in
            guard let self, let db else { return }
            MainActor.assumeIsolated { self.routeError(message, from: db) }
        }
    }

    func routeError(_ message: String, from db: DatabaseManager) {
        let sameDB = liveModels().filter { $0.db === db }
        guard !sameDB.isEmpty else {
            db.pendingErrors.append(message)
            return
        }
        let target = commandTarget(kind: .journal).flatMap { t in sameDB.first { $0 === t } } ?? sameDB.last
        target?.showToast(message, isError: true)
    }

    /// The one way to lock hidden entries app-wide (Lock Hidden Entries menu
    /// command, resigning active, the idle relock, App Lock). The window in
    /// front locks the shared session (it saves and closes its own hidden
    /// editor, and shows the toast); every model then reacts once to the
    /// session change (`JournalViewModel.hiddenSessionDidLock`). With no
    /// window open nothing is locked here, as before.
    func lockHiddenEntriesEverywhere(in models: [JournalViewModel]? = nil) {
        let all = models ?? liveModels()
        (commandTarget(kind: .journal) ?? all.last)?.lockHiddenEntries()
    }
}

// MARK: - Window registration modifier

/// Registers a window's model while it is on screen and tracks its NSWindow.
struct W2ShellWindowRegistration: ViewModifier {
    let vm: JournalViewModel
    var kind: W2ShellWindowRegistry.Kind = .journal
    var commands: W2ShellWindowCommands?
    var registry: W2ShellWindowRegistry = .shared

    func body(content: Content) -> some View {
        content
            .background(W2ShellWindowAccessor { window in registry.attach(window: window, to: vm) })
            .onAppear {
                registry.register(vm, kind: kind, commands: commands)
                // Dock / hotkey New Entry asked for while no window was open.
                if kind == .journal, W2ShellAppWideRequest.takePendingNewEntry() {
                    DispatchQueue.main.async { commands?.perform(.newEntry) }
                }
            }
            .onDisappear {
                vm.flushPendingSave()
                registry.unregister(vm)
            }
    }
}

/// Reports the NSWindow hosting a SwiftUI view (nil until it is in a window).
struct W2ShellWindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> W2ShellWindowProbeView {
        let view = W2ShellWindowProbeView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: W2ShellWindowProbeView, context: Context) {
        nsView.onWindow = onWindow
    }
}

final class W2ShellWindowProbeView: NSView {
    var onWindow: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

// MARK: - Launch state

/// Process-wide facts the AppDelegate may read without touching the database.
@MainActor
enum W2ShellLaunchState {
    /// A launch gate adopted the key and built a journal window, so the
    /// database may be opened. Quit-time work checks this first.
    private(set) static var gatePassed = false

    static func markGatePassed() {
        guard !gatePassed else { return }
        gatePassed = true
        // Services that read the database (App Lock settings) start only now.
        guard !BiometricAuth.isTestRunnerProcess else { return }
        W2ShellActivityMonitor.install()
    }

    #if DEBUG
    static func resetForTesting(_ value: Bool) { gatePassed = value }
    #endif
}

// MARK: - Quit

/// What `applicationWillTerminate` does, as a testable unit.
@MainActor
enum W2ShellQuitWork {
    /// - Returns: true when the database was touched.
    @discardableResult
    static func run(gatePassed: Bool = W2ShellLaunchState.gatePassed,
                    registry: W2ShellWindowRegistry = .shared,
                    drainQuickCaptures: () -> Void = { W2ShellQuickCaptureKeeper.drainWithoutWindow() },
                    finishDatabase: () -> Void = {
                        DatabaseManager.shared.purgeExpiredTrash()
                        // Stops the backup timer, refreshes planner stats,
                        // checkpoints the WAL and closes the connection.
                        DatabaseManager.shared.shutdown()
                    }) -> Bool {
        guard W2ShellLifecyclePolicy.touchesDatabaseAtQuit(launchGatePassed: gatePassed) else { return false }
        registry.flushAll()
        if QuickCaptureInbox.pendingCount > 0 { drainQuickCaptures() }
        finishDatabase()
        return true
    }
}

// MARK: - Quick Capture with no window open

/// Where a capture goes once it is queued (`QuickCaptureInbox.submit`): the
/// command-target journal window saves it. With the menu bar item on, the app
/// stays running after its last window closes; a capture made then has no
/// window to save it, so a short-lived model saves it (the key is already
/// adopted — a window existed before). Before the launch gate it stays
/// queued; the first journal window drains it when it appears.
@MainActor
enum W2ShellQuickCaptureKeeper {
    static func deliver(registry: W2ShellWindowRegistry = .shared,
                        gatePassed: Bool = W2ShellLaunchState.gatePassed) {
        if let vm = registry.commandTarget(kind: .journal) {
            vm.drainQuickCaptureInbox()
        } else {
            drainIfNoWindow(registry: registry, gatePassed: gatePassed)
        }
    }

    static func drainIfNoWindow(registry: W2ShellWindowRegistry = .shared,
                                gatePassed: Bool = W2ShellLaunchState.gatePassed) {
        guard QuickCaptureInbox.pendingCount > 0, gatePassed, !registry.hasLiveWindows else { return }
        drainWithoutWindow()
    }

    /// Saves queued captures through a temporary model on the shared journal.
    /// The temporary model never registers, so a failure here waits in
    /// `pendingErrors` for the next window (or reaches a live one's router).
    static func drainWithoutWindow(makeModel: () -> JournalViewModel = { .forApp() }) {
        guard QuickCaptureInbox.pendingCount > 0 else { return }
        let vm = makeModel()
        vm.drainQuickCaptureInbox()
        vm.flushPendingSave()
    }
}
