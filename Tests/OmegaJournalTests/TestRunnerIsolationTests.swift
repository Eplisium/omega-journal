import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// A test process must never open the journal in Application Support.
///
/// Before `TestRunnerIsolation`, the first suite to touch a `.shared`
/// singleton decided which journal the whole run used; when that suite had not
/// set `OMEGA_JOURNAL_TEST_DATABASE_PATH`, it was the person's real one. The
/// export/import round-trip test then re-imported every real entry under a
/// fresh id (empty-bodied duplicates of a whole journal).
@Suite("Test runners never open the real journal")
struct TestRunnerIsolationTests {
    private let legacy = URL(fileURLWithPath: "/Users/someone/Library/Application Support/OmegaJournal", isDirectory: true)
    private let container = URL(fileURLWithPath: "/Users/someone/Library/Containers/app/Data/Library/Application Support/OmegaJournal", isDirectory: true)
    private let fallback = URL(fileURLWithPath: "/tmp/oj-isolation/run-1", isDirectory: true)

    private func resolve(_ environment: [String: String]) -> MASDataJournalLocation.Paths {
        MASDataJournalLocation.resolvePaths(environment: environment, isSandboxed: false,
                                            legacyDir: legacy, containerDir: container, fileExists: { _ in true })
    }

    @Test("a test runner that chose no journal is sent to a throwaway one")
    func unpinnedRunnerIsRedirected() throws {
        // The hole: with nothing set, resolution lands on the real journal.
        let before = resolve([:])
        #expect(!before.isTest)
        #expect(before.databasePath.hasPrefix(legacy.path))

        let override = try #require(TestRunnerIsolation.environmentOverride(
            isTestRunner: true, environment: [:], fallbackDirectory: fallback))
        let after = resolve(override)
        #expect(after.isTest)
        #expect(after.databasePath == "/tmp/oj-isolation/run-1/omega_journal.sqlite3")
        #expect(after.attachmentsPath == "/tmp/oj-isolation/run-1/attachments")

        // An empty value is the same as unset (the resolver ignores it too).
        #expect(TestRunnerIsolation.environmentOverride(
            isTestRunner: true, environment: [MASDataJournalLocation.testDatabaseEnvKey: ""],
            fallbackDirectory: fallback) != nil)
    }

    @Test("a run that chose its journal, and the real app, are left alone")
    func noOverrideWhenNotNeeded() {
        let chosen = [MASDataJournalLocation.testDatabaseEnvKey: "/tmp/qa/j.sqlite3"]
        #expect(TestRunnerIsolation.environmentOverride(
            isTestRunner: true, environment: chosen, fallbackDirectory: fallback) == nil)
        // The app itself (not a test runner) keeps opening the real journal.
        #expect(TestRunnerIsolation.environmentOverride(
            isTestRunner: false, environment: [:], fallbackDirectory: fallback) == nil)
    }

    @Test("the throwaway folder belongs to one process, under a parent fixed per user and checkout")
    func fallbackIsPerProcess() {
        let tmp = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
        let a = TestRunnerIsolation.fallbackDirectory(temporaryDirectory: tmp, uid: 501, pid: 10, checkout: "/src/one/.build/debug")
        let b = TestRunnerIsolation.fallbackDirectory(temporaryDirectory: tmp, uid: 501, pid: 11, checkout: "/src/one/.build/debug")
        let parent = TestRunnerIsolation.parentDirectoryName(checkout: "/src/one/.build/debug", uid: 501)
        #expect(a.path == "/tmp/x/\(parent)/run-10")
        #expect(a != b)
        #expect(a.deletingLastPathComponent() == b.deletingLastPathComponent())
        #expect(!a.path.contains("Application Support"))

        #expect(parent == TestRunnerIsolation.parentDirectoryName(checkout: "/src/one/.build/debug", uid: 501))
        #expect(parent != TestRunnerIsolation.parentDirectoryName(checkout: "/src/two/.build/debug", uid: 501))
        #expect(parent != TestRunnerIsolation.parentDirectoryName(checkout: "/src/one/.build/debug", uid: 502))
        #expect(parent.hasPrefix("oj-tests-shared-501-"))
        #expect(!parent.dropFirst("oj-tests-shared-501-".count).contains("-"), "no UUID part")
    }

    @Test("folders of finished runs are removed, live runs and this run are kept")
    func staleRunsAreRemoved() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent("oj-isolation-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: parent) }
        for name in ["run-11", "run-22", "run-33", "run-abc", "notes"] {
            try fm.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        TestRunnerIsolation.removeStaleRuns(in: parent, currentPID: 33, isAlive: { $0 == 22 })
        let left = try fm.contentsOfDirectory(atPath: parent.path).sorted()
        #expect(left == ["run-22", "run-33"])
        #expect(TestRunnerIsolation.processIsAlive(getpid()))
    }

    @Test("the shared test root is the isolation guard's folder")
    func sharedRootIsTheGuardFolder() {
        let root = TestSharedEnvironment.root
        #expect(root == TestRunnerIsolation.fallbackDirectory())
        #expect(root.lastPathComponent == "run-\(getpid())")
        #expect(root.deletingLastPathComponent().lastPathComponent.hasPrefix("oj-tests-shared-\(getuid())-"))
        let chosen = ProcessInfo.processInfo.environment[MASDataJournalLocation.testDatabaseEnvKey] ?? ""
        #expect(chosen.hasPrefix(root.path), "the .shared journal lives under the run root")
    }

    @Test("this test process resolves to a test journal whoever asks first")
    func liveProcessIsIsolated() {
        #expect(BiometricAuth.isTestRunnerProcess)
        // No pin() here on purpose: the guard alone must be enough.
        TestRunnerIsolation.ensure()
        let chosen = ProcessInfo.processInfo.environment[MASDataJournalLocation.testDatabaseEnvKey] ?? ""
        #expect(!chosen.isEmpty)
        let paths = DatabaseManager.defaultPaths()
        #expect(paths.isTest)
        #expect(!paths.db.contains("Library/Application Support/OmegaJournal"))
        #expect(!paths.attachments.contains("Library/Application Support/OmegaJournal"))
    }

    @Test("the journal location and both key lookups apply the guard first")
    func guardIsWiredIn() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OmegaJournal", isDirectory: true)
        func body(of signature: String, in file: String) throws -> String {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            let start = try #require(text.range(of: signature), "\(signature) not found in \(file)")
            return String(text[start.upperBound...].prefix(400))
        }
        let guardCall = "TestRunnerIsolation.ensure()"
        #expect(try body(of: "static func defaultPaths()", in: "Data/DatabaseManager.swift").contains(guardCall))
        #expect(try body(of: "static func key() throws -> SymmetricKey", in: "Data/Encryption.swift").contains(guardCall))
        #expect(try body(of: "static func fetchExistingAppKey()", in: "Data/Encryption.swift").contains(guardCall))
    }
}
