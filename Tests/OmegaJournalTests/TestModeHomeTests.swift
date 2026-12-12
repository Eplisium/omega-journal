import Foundation
import Testing
import OmegaJournalCore
import OmegaJournalShared
@testable import OmegaJournal

/// The "is this a test or QA run?" checks have one home: Core's
/// `JournalLocation` for the env variable, `TestRunnerIsolation` for the
/// process check. Every guard routes through them.
@Suite("Test and QA mode have one home")
struct TestModeHomeTests {
    private let key = JournalStorageLocation.testDatabaseEnvKey

    @Test("an unset or empty test database variable is not test mode")
    func emptyIsNotTestMode() {
        #expect(!JournalLocation.isTestOrQAMode(environment: [:]))
        #expect(!JournalLocation.isTestOrQAMode(environment: [key: ""]))
        #expect(JournalLocation.testDatabasePath(environment: [key: ""]) == nil)
        #expect(JournalLocation.isTestOrQAMode(environment: [key: "/tmp/qa/j.sqlite3"]))
        #expect(JournalLocation.testDatabasePath(environment: [key: "/tmp/qa/j.sqlite3"]) == "/tmp/qa/j.sqlite3")
    }

    @Test("Shared uses Core's variable name, not its own copy")
    func sharedRefersToCore() {
        #expect(OmegaJournalAppGroup.testDatabaseEnvKey == JournalStorageLocation.testDatabaseEnvKey)
        // The widget publish rule and the journal resolver agree on test mode.
        let decision = OmegaJournalAppGroup.publishDecision(bundleGroup: "G", environment: [key: "/tmp/x.sqlite3"])
        if case .publish = decision { Issue.record("a test journal must not publish to the bundle group") }
        #expect(OmegaJournalAppGroup.publishDecision(bundleGroup: "G", environment: [key: ""])
                == .publish(groupIdentifier: "G"))
    }

    @Test("test runner detection: process name or XCTest configuration")
    func runnerDetection() {
        #expect(TestRunnerIsolation.isTestRunner(processName: "swiftpm-testing-helper", environment: [:]))
        #expect(TestRunnerIsolation.isTestRunner(processName: "xctest", environment: [:]))
        #expect(TestRunnerIsolation.isTestRunner(processName: "OmegaJournal",
                                                 environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(!TestRunnerIsolation.isTestRunner(processName: "OmegaJournal", environment: [:]))
        // The BiometricAuth seam forwards to the one home.
        #expect(TestRunnerIsolation.isTestRunnerProcess)
        #expect(BiometricAuth.isTestRunnerProcess == TestRunnerIsolation.isTestRunnerProcess)
    }

    @Test("diagnostics and the update checker treat a temp journal as isolated")
    func guardsUseTheHelper() {
        let env = [key: "/tmp/oj-qa/omega_journal.sqlite3"]
        let dir = W2EngDiagnosticsStore.defaultDirectory(environment: env)
        #expect(dir.path.hasPrefix("/tmp/oj-qa/"))
        #expect(OmegaLog.subsystem == "com.eplisium.omega-journal")
    }
}
