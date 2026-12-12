import AppKit
import Foundation
import OmegaJournalCore
import SwiftUI

// MARK: - Whole-app lock

/// Optional launch / away lock. Settings live in the `settings` table.
///
/// Locks at launch, after `timeout` in the background, after `idleLimit`
/// without any key/mouse input (even while frontmost), and whenever the Mac
/// locks its screen, starts the screensaver, sleeps or switches user.
@MainActor
@Observable
final class AppLockManager {
    static let shared = AppLockManager()
    static let enabledKey = "appLockEnabled"
    static let timeoutKey = "appLockTimeoutSeconds"
    static let idleKey = W2ShellAppLockIdle.settingKey

    private(set) var isLocked: Bool
    var isEnabled: Bool { didSet { persistEnabled(); rescheduleIdleCheck() } }
    var timeout: AppLockTimeout { didSet { persistTimeout() } }
    var idleLimit: W2ShellAppLockIdle { didSet { persistIdle(); rescheduleIdleCheck() } }
    private(set) var failedAttempt = false

    private let db: DatabaseManager
    private let auth: BiometricAuth
    @ObservationIgnored private var lastActive: Date?
    /// Last key/mouse input in any of the app's windows (see `W2ShellActivityMonitor`).
    @ObservationIgnored private(set) var lastInteraction: Date
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var authInFlight = false
    /// Bumped by every `lock()`, so an unlock prompt that was already on
    /// screen when the Mac locked can't clear the newer lock.
    @ObservationIgnored private var lockGeneration = 0
    @ObservationIgnored private var idleTimer: Timer?
    /// Off in tests that drive `checkIdle(now:)` by hand.
    @ObservationIgnored private let schedulesIdleTimer: Bool
    /// Runs every time the app locks: removes decrypted temp copies (opened
    /// attachments, audio decoded for playback or transcription) so nothing
    /// readable is left on disk behind the lock screen. Test seam.
    private let sweepTemporaryFiles: () -> Void
    /// Runs every time the app locks: re-masks hidden entries in every window
    /// (one lock path, `W2ShellWindowRegistry.lockHiddenEntriesEverywhere`). Test seam.
    @ObservationIgnored var lockHiddenEntries: @MainActor () -> Void = {
        W2ShellWindowRegistry.shared.lockHiddenEntriesEverywhere()
    }
    var isObservingApp: Bool { !observers.isEmpty }
    var isObservingSystem: Bool { !workspaceObservers.isEmpty && !distributedObservers.isEmpty }
    var hasIdleTimer: Bool { idleTimer != nil }

    init(db: DatabaseManager? = nil, auth: BiometricAuth? = nil, observeApp: Bool = true,
         sweepTemporaryFiles: (() -> Void)? = nil, schedulesIdleTimer: Bool? = nil, now: Date = Date()) {
        let db = db ?? DatabaseManager.shared
        let auth = auth ?? BiometricAuth.shared
        self.db = db
        self.auth = auth
        // The default keeps a memo that is still being recorded (MemoTempFiles).
        // Inside the test runner the default does nothing, so lock tests can't race
        // tests that use the shared temp folder (they inject their own sweep).
        self.sweepTemporaryFiles = sweepTemporaryFiles
            ?? (TestRunnerIsolation.isTestRunnerProcess ? {} : { MemoTempFiles.sweep() })
        self.schedulesIdleTimer = schedulesIdleTimer ?? observeApp
        let enabled = db.getSetting(Self.enabledKey, defaultValue: "false") == "true"
        let raw = Int(db.getSetting(Self.timeoutKey, defaultValue: "0")) ?? 0
        let timeout = AppLockTimeout(rawValue: raw) ?? .immediately
        isEnabled = enabled
        self.timeout = timeout
        idleLimit = W2ShellAppLockIdle(storedValue: db.getSetting(Self.idleKey, defaultValue: "0"))
        lastInteraction = now
        // Fresh launch: locked whenever the feature is on.
        isLocked = AppLockPolicy.shouldLock(enabled: enabled, timeout: timeout, lastActive: nil, now: now)
        if observeApp {
            installObservers()
            installSystemObservers()
        }
        rescheduleIdleCheck(now: now)
    }

    private func persistEnabled() {
        db.setSetting(Self.enabledKey, value: isEnabled ? "true" : "false")
        if !isEnabled { isLocked = false }
    }

    private func persistTimeout() { db.setSetting(Self.timeoutKey, value: "\(timeout.rawValue)") }

    private func persistIdle() { db.setSetting(Self.idleKey, value: "\(idleLimit.rawValue)") }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appResigned() }
        })
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        })
    }

    /// Screen lock / screensaver arrive as distributed notifications; sleep,
    /// display sleep and user switching on NSWorkspace's own center.
    private func installSystemObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        let workspaceEvents: [(Notification.Name, W2ShellAppLockSystemEvent)] = [
            (NSWorkspace.willSleepNotification, .systemWillSleep),
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
        ]
        for (name, event) in workspaceEvents {
            workspaceObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSystemEvent(event) }
            })
        }
        let dnc = DistributedNotificationCenter.default()
        for event in W2ShellAppLockSystemEvent.allCases {
            guard let raw = event.distributedName else { continue }
            distributedObservers.append(dnc.addObserver(forName: Notification.Name(raw), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSystemEvent(event) }
            })
        }
    }

    func appResigned(now: Date = Date()) {
        // The system auth sheet itself resigns the app — don't count that as leaving.
        guard !authInFlight, !auth.isAuthenticating else { return }
        lastActive = now
    }

    func appBecameActive(now: Date = Date()) {
        if AppLockPolicy.shouldLock(enabled: isEnabled, timeout: timeout, lastActive: lastActive, now: now), !isLocked, lastActive != nil {
            lock()
        }
        // The idle timer may not have fired yet (timers coalesce while in the background).
        if !isLocked, W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: lastInteraction, now: now, idle: idleLimit) {
            lock()
        }
        lastActive = nil
        if isLocked && isEnabled {
            Task { await unlock() }
        } else {
            noteInteraction(now: now)
        }
    }

    /// Key or mouse input in one of the app's windows.
    func noteInteraction(now: Date = Date()) {
        lastInteraction = now
        if idleTimer == nil { rescheduleIdleCheck(now: now) }
    }

    /// The Mac locked, slept, started the screensaver or switched user.
    func handleSystemEvent(_ event: W2ShellAppLockSystemEvent) {
        guard W2ShellAppLockIdlePolicy.shouldLock(on: event, enabled: isEnabled) else { return }
        if isLocked {
            // An unlock prompt may be up: void it, so success can't unlock a
            // Mac that has since locked its screen.
            lockGeneration += 1
            return
        }
        // No unlock prompt here: nobody is at the Mac. The overlay's Unlock
        // button (default action) and the next activation ask.
        lock()
    }

    /// Locks if the idle limit has passed; otherwise re-arms for the remainder.
    func checkIdle(now: Date = Date()) {
        idleTimer?.invalidate()
        idleTimer = nil
        guard isEnabled, !isLocked else { return }
        if W2ShellAppLockIdlePolicy.isIdleExpired(lastInteraction: lastInteraction, now: now, idle: idleLimit),
           !auth.isAuthenticating, !authInFlight {
            lock()
        } else {
            rescheduleIdleCheck(now: now)
        }
    }

    private func rescheduleIdleCheck(now: Date = Date()) {
        idleTimer?.invalidate()
        idleTimer = nil
        guard schedulesIdleTimer, isEnabled, !isLocked,
              let due = W2ShellAppLockIdlePolicy.secondsUntilDue(lastInteraction: lastInteraction, now: now, idle: idleLimit)
        else { return }
        let timer = Timer(timeInterval: max(1, due), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// Siri / Shortcuts / App Intents must not read the journal now: locked,
    /// or the lock screen would show on return (background past the timeout,
    /// or idle past the idle limit).
    func blocksBackgroundAccess(now: Date = Date()) -> Bool {
        W2ShellAppLockIdlePolicy.blocksBackgroundAccess(
            enabled: isEnabled, isLocked: isLocked, timeout: timeout, lastActive: lastActive,
            lastInteraction: lastInteraction, idle: idleLimit, now: now)
    }

    func lock() {
        guard isEnabled else { return }
        isLocked = true
        lockGeneration += 1
        idleTimer?.invalidate()
        idleTimer = nil
        sweepTemporaryFiles()
        // Locking the app also re-masks hidden entries.
        lockHiddenEntries()
    }

    @discardableResult
    func unlock() async -> Bool {
        guard isLocked else { return true }
        guard !authInFlight else { return false }
        authInFlight = true
        defer { authInFlight = false }
        let generation = lockGeneration
        let ok = await auth.authenticateForAppLock()
        // Locked again (screen lock, sleep) while the prompt was up: stay locked.
        guard generation == lockGeneration else { return false }
        if ok {
            isLocked = false
            failedAttempt = false
            lastInteraction = Date()
            rescheduleIdleCheck()
        } else {
            failedAttempt = true
        }
        return ok
    }
}

/// Hides and disables the wrapped content while the app is locked, covers it
/// with `AppLockOverlay`, and asks for authentication as soon as a locked
/// window appears (the launch-time didBecomeActive fired before the gate).
struct AppLockGate: ViewModifier {
    var lock: AppLockManager
    func body(content: Content) -> some View {
        content
            .disabled(lock.isLocked)
            .accessibilityHidden(lock.isLocked)
            .overlay(AppLockOverlay(lock: lock))
            .onAppear {
                if lock.isLocked { Task { await lock.unlock() } }
            }
    }
}

/// Full-window cover shown while the app is locked.
struct AppLockOverlay: View {
    var lock: AppLockManager
    private let theme = ThemeManager.shared

    var body: some View {
        if lock.isLocked {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()
                VStack(spacing: OmegaTheme.Spacing.l) {
                    Image(systemName: "lock.fill")
                        .font(OmegaTheme.font(.display, .light))
                        .foregroundColor(theme.accentColor)
                        .accessibilityHidden(true)
                    Text("Omega Journal is locked")
                        .font(OmegaTheme.serifTitleFont)
                        .foregroundColor(theme.titleTextColor)
                    if lock.failedAttempt {
                        Text("Authentication didn't complete.")
                            .font(OmegaTheme.metaFont)
                            .foregroundColor(theme.dangerColor)
                    }
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("Unlock", systemImage: "touchid")
                            .font(OmegaTheme.font(.body, .semibold))
                            .foregroundColor(theme.onAccentColor)
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(Capsule().fill(theme.accentColor))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .transition(.opacity)
        }
    }
}

extension View {
    /// Covers the content with the lock screen while `AppLockManager` is locked.
    /// Embed once at the root: `ContentView().appLockGate()`.
    @MainActor func appLockGate(_ lock: AppLockManager? = nil) -> some View {
        modifier(AppLockGate(lock: lock ?? AppLockManager.shared))
    }
}
