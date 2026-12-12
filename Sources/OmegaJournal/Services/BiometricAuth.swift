import Foundation
import LocalAuthentication

/// Manages biometric (Touch ID / Face ID) or password authentication
/// for accessing hidden journal entries.
@MainActor
@Observable
final class BiometricAuth {
    static let shared = BiometricAuth()

    /// Whether the user has successfully authenticated in this session.
    private(set) var isAuthenticated = false {
        didSet { if isAuthenticated != oldValue { notifySessionObservers() } }
    }
    /// True while the system auth dialog is on screen (the app resigns active then).
    private(set) var isAuthenticating = false

    // MARK: - Session change observers

    private struct SessionObserver {
        weak var owner: AnyObject?
        let handler: @MainActor () -> Void
    }

    @ObservationIgnored private var sessionObservers: [SessionObserver] = []

    /// Calls `handler` after every real lock-state change (never for a
    /// redundant write), asynchronously on the main queue, for as long as
    /// `owner` is alive. Replaces the `$isAuthenticated` Combine pipeline
    /// (`dropFirst().removeDuplicates().receive(on: .main)`).
    func observeSessionChanges(owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        sessionObservers.removeAll { $0.owner == nil }
        sessionObservers.append(SessionObserver(owner: owner, handler: handler))
    }

    private func notifySessionObservers() {
        sessionObservers.removeAll { $0.owner == nil }
        for observer in sessionObservers {
            let handler = observer.handler
            DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
        }
    }

    /// The hidden-entry idle relock (its setting lives in `db`, or
    /// `DatabaseManager.shared` resolved lazily).
    @ObservationIgnored let idleRelock: HiddenEntryRelock

    private init() { idleRelock = HiddenEntryRelock() }

    /// Independent instance for tests (the shared one is touched by other suites).
    init(forTesting: Void, db: DatabaseManager? = nil) { idleRelock = HiddenEntryRelock(settingsDB: db) }

    /// Returns a user-facing description of the available biometric type.
    var biometricType: String {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return "Password"
        }
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        case .none:    return "Password"
        @unknown default: return "Password"
        }
    }

    /// Forwards to `TestRunnerIsolation.isTestRunnerProcess` (the one home of
    /// the check); kept so existing call sites and tests compile unchanged.
    nonisolated static var isTestRunnerProcess: Bool { TestRunnerIsolation.isTestRunnerProcess }

    /// Test seam: replaces the system prompt.
    @ObservationIgnored var evaluateOverride: (() async -> Bool)?
    /// The single in-flight prompt. Concurrent callers await it instead of
    /// starting a second dialog, so one caller's completion cannot clear
    /// `isAuthenticating` (or flip `isAuthenticated`) under another.
    @ObservationIgnored private var inFlight: Task<Bool, Never>?

    /// Prompts the user to authenticate. Returns true on success. A failed or
    /// cancelled prompt never revokes an existing session.
    func authenticate() async -> Bool {
        if isAuthenticated { return true }
        if let inFlight { return await inFlight.value }

        isAuthenticating = true
        // Inside a test runner there is nobody to answer a system prompt, and
        // `evaluatePolicy` would block the run forever (it did, in parallel
        // `swift test` runs where another suite re-locked the shared session).
        let override = evaluateOverride ?? (Self.isTestRunnerProcess ? { false } : nil)
        let task = Task { @MainActor () -> Bool in
            if let override { return await override() }
            let context = LAContext()
            context.localizedReason = "Unlock hidden journal entries"
            context.localizedCancelTitle = "Cancel"
            do {
                return try await context.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "Unlock hidden journal entries")
            } catch {
                return false
            }
        }
        inFlight = task
        let success = await task.value
        inFlight = nil
        isAuthenticating = false
        if success {
            isAuthenticated = true
            scheduleIdleRelock()
        }
        return success
    }

    /// Locks hidden entries (e.g. when navigating away or after timeout).
    func lock() {
        isAuthenticated = false
        idleRelock.cancel()
    }

    #if DEBUG
    func setAuthenticatedForTesting(_ value: Bool) { isAuthenticated = value }
    #endif

    // MARK: - Idle auto-relock (forwarded to `HiddenEntryRelock`)

    /// Settings key of the idle relock (minutes; 0 disables the timer, the
    /// lock still happens on app resign or manually).
    static var autoRelockIdleMinutesKey: String { HiddenEntryRelock.idleMinutesKey }

    /// Test seam: overrides the idle interval (seconds) instead of the setting.
    var idleSecondsOverride: TimeInterval? {
        get { idleRelock.idleSecondsOverride }
        set { idleRelock.idleSecondsOverride = newValue }
    }

    /// Minimum spacing between re-arms from `noteActivity()`.
    var activityThrottle: TimeInterval {
        get { idleRelock.activityThrottle }
        set { idleRelock.activityThrottle = newValue }
    }

    /// Arms (or re-arms) the idle relock timer. Called on unlock and on any
    /// documented user activity signal; a no-op while locked or disabled.
    func scheduleIdleRelock() {
        idleRelock.schedule(unlocked: isAuthenticated, stillUnlocked: { [weak self] in self?.isAuthenticated == true })
    }

    /// Call on user activity (typing, clicking, scrolling) while hidden
    /// entries are unlocked: pushes the idle relock deadline out. Cheap and
    /// throttled; a no-op while locked.
    func noteActivity() {
        idleRelock.noteActivity(unlocked: isAuthenticated, stillUnlocked: { [weak self] in self?.isAuthenticated == true })
    }

    /// Cancels the pending idle relock without changing auth state (activity
    /// happened; the caller re-arms via `scheduleIdleRelock`).
    func cancelIdleRelock() {
        idleRelock.cancel()
    }
}
