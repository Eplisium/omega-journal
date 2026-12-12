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
            JournalStorageLocation.testDatabaseEnvKey:
                fallbackDirectory.appendingPathComponent(JournalStorageLocation.databaseFileName).path,
            JournalStorageLocation.testAttachmentsEnvKey:
                fallbackDirectory.appendingPathComponent(JournalStorageLocation.attachmentsFolderName, isDirectory: true).path,
        ]
    }

    /// `<tmp>/oj-tests-shared-<uid>-<checkout hash>/run-<pid>`: the one
    /// throwaway journal root of a test run (the tests' `TestSharedEnvironment.root`
    /// is this folder). One folder per test process, so two runs never share
    /// (or delete) each other's journal; the parent is fixed per user and per
    /// checkout, so finished runs' folders are swept instead of piling up.
    static func fallbackDirectory(temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                                  uid: uid_t = getuid(), pid: pid_t = getpid(),
                                  checkout: String = checkoutIdentity) -> URL {
        temporaryDirectory
            .appendingPathComponent(parentDirectoryName(checkout: checkout, uid: uid), isDirectory: true)
            .appendingPathComponent("run-\(pid)", isDirectory: true)
    }

    /// `oj-tests-shared-<uid>-<FNV-1a of checkout>`: stable across runs. Pure.
    static func parentDirectoryName(checkout: String, uid: uid_t = getuid()) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in checkout.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "oj-tests-shared-\(uid)-\(String(hash, radix: 16))"
    }

    /// The folder holding the loaded test bundle (`.build/<triple>/debug` of
    /// this checkout), so git worktrees and scratch paths get separate parents.
    /// Only read inside a test runner; never a source path baked into the app.
    static var checkoutIdentity: String {
        Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent().path
    }

    private nonisolated final class BundleAnchor {}

    /// Call before anything resolves the journal location or the key. Does
    /// nothing outside a test runner; inside one it runs once.
    static func ensure() { _ = applied }

    private static let applied: Void = {
        guard isTestRunnerProcess else { return }
        let fallback = fallbackDirectory()
        removeStaleRuns(in: fallback.deletingLastPathComponent())
        // A recycled pid must not inherit an older run's journal.
        try? FileManager.default.removeItem(at: fallback)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        guard let override = environmentOverride(isTestRunner: true,
                                                 environment: ProcessInfo.processInfo.environment,
                                                 fallbackDirectory: fallback) else { return }
        for (key, value) in override { setenv(key, value, 1) }
    }()

    /// Removes everything in `parent` except the folders of live runs
    /// (`run-<pid>` whose process still exists) and this process's own.
    static func removeStaleRuns(in parent: URL, currentPID: pid_t = getpid(),
                                isAlive: (pid_t) -> Bool = processIsAlive) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names {
            if name == "run-\(currentPID)" { continue }
            if name.hasPrefix("run-"), let pid = pid_t(name.dropFirst(4)), isAlive(pid) { continue }
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    static func processIsAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
