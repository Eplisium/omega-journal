import AppKit
import Foundation
import MetricKit
import OmegaJournalCore
import os

// MARK: - Local diagnostics (wave 2, eng)
//
// Two tools for finding hangs and slow paths in shipped builds, neither of
// which sends anything anywhere:
//
// 1. `W2EngDiagnostics`: a MetricKit subscriber. macOS hands the app a
//    payload about once a day (hangs, crashes, CPU and disk exceptions, launch
//    and responsiveness metrics from earlier sessions). Each payload is saved
//    as JSON in `Application Support/OmegaJournal/Diagnostics` (0700 folder,
//    0600 files, newest 30 kept). Payloads hold call stacks, counters and
//    version numbers; they never contain journal text. Help ▸ Reveal
//    Diagnostics opens the folder so a user can attach a file to a bug report.
// 2. `OJSignpost`: OSSignposter intervals ("launch", "save", "search", …)
//    that show up in Instruments' Points of Interest and the os_signpost
//    instrument, so a trace shows where the time went.
//
// MetricKit's MX* API is used (macOS 12+). Apple marks it "to be deprecated"
// in favour of `MetricManager` (macOS 27 SDK); CI still builds with the
// macOS 26 SDK, so the new API waits until the toolchain floor moves.

/// Where diagnostic payloads are written and how many are kept.
nonisolated struct W2EngDiagnosticsStore: Sendable {
    static let maxFiles = 30
    static let folderName = "Diagnostics"

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/OmegaJournal/Diagnostics` for this process (the
    /// container's in the App Store build). Test and QA runs (temp journal via
    /// `OMEGA_JOURNAL_TEST_DATABASE_PATH`) write next to the temp journal, so
    /// they never touch the real folder.
    static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 fileManager: FileManager = .default) -> URL {
        if let testDB = JournalLocation.testDatabasePath(environment: environment) {
            return URL(fileURLWithPath: testDB).deletingLastPathComponent()
                .appendingPathComponent(folderName, isDirectory: true)
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("OmegaJournal", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Writes one payload atomically and prunes to `maxFiles`. File names sort
    /// by time: `<kind>-20261130-142233-ab12cd34.json`.
    @discardableResult
    func save(_ data: Data, kind: String, at date: Date = Date(), keep: Int = maxFiles) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let safeKind = String(kind.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(24))
        let name = "\(safeKind.isEmpty ? "payload" : safeKind)-\(Self.stamp(date))-\(UUID().uuidString.prefix(8).lowercased()).json"
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        prune(keeping: keep)
        return url
    }

    /// Saved payloads, newest first.
    func files() -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return urls.filter { $0.pathExtension == "json" }
            .sorted { (modified($0), $0.lastPathComponent) > (modified($1), $1.lastPathComponent) }
    }

    /// Deletes all but the newest `keeping` payloads.
    func prune(keeping: Int = maxFiles) {
        for url in files().dropFirst(max(0, keeping)) { try? FileManager.default.removeItem(at: url) }
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}

/// MetricKit subscriber. Register once at launch with `start()`; callbacks
/// arrive on a background queue, so this type is nonisolated and only does
/// file I/O.
nonisolated final class W2EngDiagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = W2EngDiagnostics()
    static let log = Logger(subsystem: OmegaLog.subsystem, category: "diagnostics")

    let store: W2EngDiagnosticsStore
    private let lock = NSLock()
    private var started = false   // guarded by `lock`

    init(store: W2EngDiagnosticsStore = W2EngDiagnosticsStore(directory: W2EngDiagnosticsStore.defaultDirectory())) {
        self.store = store
        super.init()
    }

    /// Subscribes to MetricKit (idempotent). Doesn't touch the journal, so it
    /// is safe before the launch gate has the key. Skipped inside the test runner.
    func start() {
        guard !TestRunnerIsolation.isTestRunnerProcess else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
    }

    var isStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads { record(payload.jsonRepresentation(), kind: "metrics") }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { record(payload.jsonRepresentation(), kind: Self.kind(of: payload)) }
    }

    /// Saves one payload; failures are logged, never raised.
    func record(_ data: Data, kind: String, at date: Date = Date()) {
        do {
            let url = try store.save(data, kind: kind, at: date)
            Self.log.notice("Saved a \(kind, privacy: .public) diagnostics payload (\(data.count, privacy: .public) bytes): \(url.lastPathComponent, privacy: .public)")
        } catch {
            Self.log.error("Could not save a diagnostics payload: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// "hang", "crash", "cpu", "disk-write" or "diagnostics", by what the payload holds.
    static func kind(of payload: MXDiagnosticPayload) -> String {
        var kinds: [String] = []
        if !(payload.crashDiagnostics ?? []).isEmpty { kinds.append("crash") }
        if !(payload.hangDiagnostics ?? []).isEmpty { kinds.append("hang") }
        if !(payload.cpuExceptionDiagnostics ?? []).isEmpty { kinds.append("cpu") }
        if !(payload.diskWriteExceptionDiagnostics ?? []).isEmpty { kinds.append("disk-write") }
        return kinds.isEmpty ? "diagnostics" : kinds.joined(separator: "-")
    }

    /// Opens the Diagnostics folder in Finder (creating it if needed), for Help ▸ Reveal Diagnostics.
    @MainActor
    static func revealInFinder(store: W2EngDiagnosticsStore = shared.store) {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let newest = store.files().first {
            NSWorkspace.shared.activateFileViewerSelecting([newest])
        } else {
            NSWorkspace.shared.open(store.directory)
        }
    }
}

/// Signpost intervals for Instruments (Points of Interest). Names are static
/// strings by design: never put entry titles or text in a signpost.
///
///     let entries = OJSignpost.interval("search") { vm.runSearch() }
///     let id = OJSignpost.begin("launch") … OJSignpost.end("launch", id)
nonisolated enum OJSignpost {
    static let signposter = OSSignposter(subsystem: OmegaLog.subsystem, category: .pointsOfInterest)

    /// Times `body` as one interval named `name`.
    @discardableResult
    static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// Async variant (the interval spans every suspension inside `body`).
    @discardableResult
    static func interval<T>(_ name: StaticString, _ body: () async throws -> T) async rethrows -> T {
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try await body()
    }

    /// For intervals that start and end in different places (launch gate → first frame).
    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name, id: signposter.makeSignpostID())
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    /// A single point in time (e.g. "first-frame").
    static func event(_ name: StaticString) {
        signposter.emitEvent(name)
    }
}

/// The launch interval: process start (`applicationWillFinishLaunching`) to the
/// first frame of the real UI (`LaunchGateView.readyRoot` appearing). Both
/// calls are idempotent, so a second window or a relaunch of the gate doesn't
/// open or close a stray interval.
nonisolated enum OJLaunchSignpost {
    private static let state = OSAllocatedUnfairLock<(began: Bool, interval: OSSignpostIntervalState?)>(
        initialState: (false, nil))

    static func begin() {
        state.withLock { current in
            guard !current.began else { return }
            current = (true, OJSignpost.begin("launch"))
        }
    }

    /// Ends the interval once; returns whether this call ended it.
    @discardableResult
    static func end() -> Bool {
        let interval: OSSignpostIntervalState? = state.withLock { current in
            defer { current.interval = nil }
            return current.interval
        }
        guard let interval else { return false }
        OJSignpost.end("launch", interval)
        OJSignpost.event("first-frame")
        return true
    }
}
