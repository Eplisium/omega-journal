import Foundation
import OmegaJournalCore

// MARK: - Test runners never open the real journal

/// Keeps `swift test` / XCTest processes away from the person's real journal
/// and its Keychain key.
///
/// The suites point the journal at a temp folder by setting
/// `OMEGA_JOURNAL_TEST_DATABASE_PATH`. Nothing forced that to happen first: a
/// suite that touched a `.shared` singleton before setting it (or a filtered
/// run of a suite that never sets it) opened the journal in Application
/// Support. An export/import round-trip test once re-imported every real
/// entry under a fresh id that way, leaving empty-bodied duplicates behind.
///
/// Inside a test runner an unset override is now replaced by a throwaway
/// folder BEFORE the journal location or the key is resolved, so every
/// existing "is this a test run?" check (paths, key, diagnostics, widget
/// snapshot) agrees without knowing about test runners itself.
nonisolated enum TestRunnerIsolation {
    /// True inside `swift test` / XCTest. Not true for QA builds of the app,
    /// which use the test database but still need the real unlock prompt.
    static let isTestRunnerProcess: Bool = isTestRunner(processName: ProcessInfo.processInfo.processName,
                                                         environment: ProcessInfo.processInfo.environment)

    /// Pure form of `isTestRunnerProcess`.
    static func isTestRunner(processName: String, environment: [String: String]) -> Bool {
        ["swiftpm-testing-helper", "xctest"].contains(processName)
            || environment["XCTestConfigurationFilePath"] != nil
    }

    /// The two variables to set, or nil when nothing needs doing: not a test
    /// runner, or the run already chose its own test journal. Pure.
    static func environmentOverride(isTestRunner: Bool, environment: [String: String],
                                    fallbackDirectory: URL) -> [String: String]? {
        guard isTestRunner else { return nil }
        guard !JournalLocation.isTestOrQAMode(environment: environment) else { return nil }
        return [
            MASDataJournalLocation.testDatabaseEnvKey:
                fallbackDirectory.appendingPathComponent(MASDataJournalLocation.databaseFileName).path,
            MASDataJournalLocation.testAttachmentsEnvKey:
                fallbackDirectory.appendingPathComponent(MASDataJournalLocation.attachmentsFolderName, isDirectory: true).path,
        ]
    }

    /// `<tmp>/oj-test-runner-unpinned-<uid>/run-<pid>`: one folder per test
    /// process, so two runs never share (or delete) each other's journal.
    static func fallbackDirectory(temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                                  uid: uid_t = getuid(), pid: pid_t = getpid()) -> URL {
        temporaryDirectory
            .appendingPathComponent("oj-test-runner-unpinned-\(uid)", isDirectory: true)
            .appendingPathComponent("run-\(pid)", isDirectory: true)
    }

    /// Call before anything resolves the journal location or the key. Does
    /// nothing outside a test runner; inside one it runs once.
    static func ensure() { _ = applied }

    private static let applied: Void = {
        let fallback = fallbackDirectory()
        guard let override = environmentOverride(isTestRunner: isTestRunnerProcess,
                                                 environment: ProcessInfo.processInfo.environment,
                                                 fallbackDirectory: fallback) else { return }
        removeStaleRuns(in: fallback.deletingLastPathComponent())
        // A recycled pid must not inherit an older run's journal.
        try? FileManager.default.removeItem(at: fallback)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        for (key, value) in override { setenv(key, value, 1) }
    }()

    /// Removes `run-<pid>` folders whose process has exited.
    static func removeStaleRuns(in parent: URL, isAlive: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names where name.hasPrefix("run-") {
            guard let pid = pid_t(name.dropFirst(4)), !isAlive(pid) else { continue }
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }
}
