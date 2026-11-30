import AppKit
import Foundation
import Observation
import OmegaJournalCore
import SwiftUI

/// Update checks for the direct (GitHub / DMG) channel, with no third-party
/// code: one HTTPS GET to the GitHub Releases API, at most once a day and
/// only when the user turned automatic checks on, plus a manual
/// "Check for Updates…" command. The App Store build never checks (the App
/// Store updates it) and never shows the command or the setting.
///
/// What leaves the Mac: the request itself (your IP address and a
/// `User-Agent: OmegaJournal/<version>` header) to api.github.com. Nothing
/// from the journal, no identifier, no cookies (ephemeral session).
///
/// Version rules, parsing and trusted links live in Core
/// (`W2EngUpdatePolicy`) and are unit tested; this type only does I/O,
/// remembers state in UserDefaults (not the journal database, so a check
/// never waits for the encryption key) and shows the result.
@Observable
final class W2EngUpdateChecker {
    enum State: Equatable {
        case idle
        case checking
        case finished(W2EngUpdateDecision)
        case failed(String)
    }

    /// Who asked: the user (always show the answer) or the daily timer
    /// (only speak up when there is something new).
    enum Trigger: Equatable { case user, automatic }

    /// What the presenter is asked to show.
    enum Presentation: Equatable {
        case available(W2EngReleaseInfo, current: String)
        case upToDate(current: String)
        case unknownVersion
        case failed(String)
    }

    /// What the user picked in the "update available" prompt.
    enum Choice: Equatable { case download, releaseNotes, skipVersion, later }

    typealias Fetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let automaticChecksKey = "updates.checkAutomatically"
    static let lastCheckKey = "updates.lastCheck"
    static let skippedVersionKey = "updates.skippedVersion"

    static let shared = W2EngUpdateChecker()

    private(set) var state: State = .idle
    /// Mirrors UserDefaults so SwiftUI toggles observe it. Off by default:
    /// the app makes no network request the user didn't turn on.
    var automaticChecks: Bool {
        didSet {
            guard automaticChecks != oldValue else { return }
            defaults.set(automaticChecks, forKey: Self.automaticChecksKey)
        }
    }

    @ObservationIgnored let channel: AppEnvironment.Channel
    @ObservationIgnored let currentVersion: String?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetcher: Fetcher
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let environment: [String: String]
    /// Shows a result and returns the user's choice (`.later` for non-prompts).
    /// Tests inject a recorder; the default uses NSAlert.
    @ObservationIgnored var presenter: (Presentation) -> Choice
    /// Opens a link (tests record instead).
    @ObservationIgnored var openURL: (URL) -> Void

    init(defaults: UserDefaults = .standard,
         channel: AppEnvironment.Channel = AppEnvironment.channel,
         currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         fetcher: @escaping Fetcher = W2EngUpdateChecker.liveFetch,
         now: @escaping () -> Date = Date.init,
         presenter: ((Presentation) -> Choice)? = nil,
         openURL: ((URL) -> Void)? = nil) {
        self.defaults = defaults
        self.channel = channel
        self.currentVersion = currentVersion
        self.environment = environment
        self.fetcher = fetcher
        self.now = now
        self.presenter = presenter ?? W2EngUpdateChecker.alertPresenter
        self.openURL = openURL ?? { NSWorkspace.shared.open($0) }
        automaticChecks = defaults.bool(forKey: Self.automaticChecksKey)
    }

    /// Only the direct channel checks; the App Store handles its own updates.
    var isSupported: Bool { channel == .direct }

    /// Test and QA runs (temp journal via the test env vars, or the test
    /// runner) never check on their own.
    var isIsolatedRun: Bool {
        if let path = environment["OMEGA_JOURNAL_TEST_DATABASE_PATH"], !path.isEmpty { return true }
        return BiometricAuth.isTestRunnerProcess
    }

    var lastCheck: Date? { defaults.object(forKey: Self.lastCheckKey) as? Date }
    var skippedVersion: String? { defaults.string(forKey: Self.skippedVersionKey) }

    /// Call once after launch (and e.g. on wake): checks when automatic
    /// checks are on and the last check is a day old. Never throws, never
    /// prompts unless a new version is available.
    @discardableResult
    func checkIfDue() async -> W2EngUpdateDecision? {
        guard isSupported, automaticChecks, !isIsolatedRun, state != .checking,
              W2EngUpdatePolicy.isCheckDue(lastCheck: lastCheck, now: now()) else { return nil }
        return await check(trigger: .automatic)
    }

    @ObservationIgnored private var scheduler: Task<Void, Never>?

    /// Starts the background schedule (idempotent): a first look shortly
    /// after launch, so a prompt never lands on top of the launch, then one
    /// every few hours. Each look only checks when `checkIfDue()` says so
    /// (automatic checks on, last check a day old), so this costs nothing
    /// while the setting is off.
    func startAutomaticChecks(initialDelay: Duration = .seconds(30), every interval: Duration = .seconds(6 * 60 * 60)) {
        guard isSupported, !isIsolatedRun, scheduler == nil else { return }
        scheduler = Task { [weak self] in
            try? await Task.sleep(for: initialDelay)
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkIfDue()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stopAutomaticChecks() {
        scheduler?.cancel()
        scheduler = nil
    }

    /// Help ▸ Check for Updates… (always answers).
    @discardableResult
    func checkNow() async -> W2EngUpdateDecision? {
        guard isSupported, state != .checking else { return nil }
        return await check(trigger: .user)
    }

    /// Runs one check and shows the outcome according to `trigger`.
    @discardableResult
    func check(trigger: Trigger) async -> W2EngUpdateDecision? {
        state = .checking
        let outcome = await fetchDecision()
        defaults.set(now(), forKey: Self.lastCheckKey)
        switch outcome {
        case .failure(let message):
            state = .failed(message)
            if trigger == .user { _ = presenter(.failed(message)) }
            return nil
        case .success(let decision):
            state = .finished(decision)
            present(decision, trigger: trigger)
            return decision
        }
    }

    private func present(_ decision: W2EngUpdateDecision, trigger: Trigger) {
        let current = currentVersion ?? "unknown"
        switch decision {
        case .available(let release):
            handle(presenter(.available(release, current: current)), for: release)
        case .skipped(let release):
            // A skipped version only comes back when the user asks.
            guard trigger == .user else { return }
            handle(presenter(.available(release, current: current)), for: release)
        case .upToDate:
            if trigger == .user { _ = presenter(.upToDate(current: current)) }
        case .unknownCurrentVersion:
            if trigger == .user { _ = presenter(.unknownVersion) }
        }
    }

    private func handle(_ choice: Choice, for release: W2EngReleaseInfo) {
        switch choice {
        case .download: openURL(release.bestDownloadURL)
        case .releaseNotes: openURL(release.pageURL)
        case .skipVersion: defaults.set(release.version.description, forKey: Self.skippedVersionKey)
        case .later: break
        }
    }

    private enum Outcome { case success(W2EngUpdateDecision), failure(String) }

    private func fetchDecision() async -> Outcome {
        var request = URLRequest(url: W2EngUpdatePolicy.latestReleaseAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("OmegaJournal/\(currentVersion ?? "dev")", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetcher(request)
        } catch {
            return .failure("Omega Journal couldn't reach GitHub. Check your internet connection and try again.")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            return .failure(Self.message(forStatus: http.statusCode))
        }
        do {
            let release = try W2EngUpdatePolicy.parseLatestRelease(data)
            return .success(W2EngUpdatePolicy.decision(currentVersion: currentVersion, release: release, skippedVersion: skippedVersion))
        } catch {
            return .failure("GitHub sent an answer Omega Journal couldn't read. You can check the releases page instead.")
        }
    }

    static func message(forStatus status: Int) -> String {
        switch status {
        case 404: "No release has been published yet."
        case 403, 429: "GitHub is limiting update checks right now. Try again in an hour."
        default: "GitHub couldn't answer the update check (HTTP \(status)). Try again later."
        }
    }

    // MARK: Live I/O

    nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    nonisolated static let liveFetch: Fetcher = { request in
        try await session.data(for: request)
    }

    static func alertPresenter(_ presentation: Presentation) -> Choice {
        let alert = NSAlert()
        switch presentation {
        case .available(let release, let current):
            alert.messageText = "Omega Journal \(release.version) is available"
            let notes = W2EngUpdatePolicy.plainNotes(release.notes, limit: 900)
            alert.informativeText = "You have \(current)."
                + (notes.isEmpty ? "" : "\n\n" + notes)
                + "\n\nYour journal stays where it is. Quit Omega Journal before replacing the app."
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Release Notes")
            alert.addButton(withTitle: "Skip This Version")
            // NSAlert numbers buttons from alertFirstButtonReturn upwards.
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            let choices: [Choice] = [.download, .later, .releaseNotes, .skipVersion]
            return choices.indices.contains(index) ? choices[index] : .later
        case .upToDate(let current):
            alert.messageText = "You're up to date"
            alert.informativeText = "Omega Journal \(current) is the newest version."
        case .unknownVersion:
            alert.messageText = "Can't tell which version this is"
            alert.informativeText = "This copy was built from source without a version number. Releases are listed on GitHub."
        case .failed(let message):
            alert.messageText = "Couldn't check for updates"
            alert.informativeText = message
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
        return .later
    }
}

// MARK: - Ready-made UI (wired by the shell/settings owners)

/// Help-menu item. Shows nothing in the App Store build.
///
///     CommandGroup(replacing: .help) { …existing items…; W2EngUpdateMenuItems() }
struct W2EngUpdateMenuItems: View {
    var checker: W2EngUpdateChecker = .shared

    var body: some View {
        if checker.isSupported {
            Divider()
            Button("Check for Updates…") {
                Task { await checker.checkNow() }
            }
            .disabled(checker.state == .checking)
        }
    }
}

/// Settings row: automatic daily check toggle + "Check Now". Empty in the
/// App Store build.
struct W2EngUpdateSettingsRow: View {
    @Bindable var checker: W2EngUpdateChecker = .shared

    var body: some View {
        if checker.isSupported {
            // Same shape as the other Settings rows: title and detail on the
            // left, the switch on the right, then the manual check.
            SettingsRow(title: "Check for updates automatically",
                        subtitle: "Asks GitHub once a day whether a newer version is out. Only the request itself is sent; nothing from your journal.") {
                Toggle("Check for updates automatically", isOn: $checker.automaticChecks)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityHint("Once a day, asks GitHub whether a newer version of Omega Journal is out. Nothing from your journal is sent.")
            }
            SettingsRowDivider()
            SettingsRow(title: "Check now", subtitle: "Works even when automatic checks are off") {
                HStack(spacing: 8) {
                    if checker.state == .checking { ProgressView().controlSize(.small) }
                    Button("Check Now") { Task { await checker.checkNow() } }
                        .disabled(checker.state == .checking)
                }
            }
        }
    }
}
