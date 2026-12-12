import Foundation

// MARK: - Test / QA mode (pure)
//
// One place decides "is this process running on a throwaway journal?". Test
// runners and QA launches point the journal at a temp folder through
// `JournalStorageLocation.testDatabaseEnvKey`; every guard that must stay away
// from the real journal, its key, the real widget group or the real
// diagnostics folder asks this helper instead of spelling the variable.

public enum JournalLocation {
    /// The temp journal path a test or QA run chose, or nil (empty counts as unset).
    public static func testDatabasePath(environment: [String: String]) -> String? {
        guard let path = environment[JournalStorageLocation.testDatabaseEnvKey], !path.isEmpty else { return nil }
        return path
    }

    /// True when the journal is a throwaway test/QA journal.
    public static func isTestOrQAMode(environment: [String: String]) -> Bool {
        testDatabasePath(environment: environment) != nil
    }
}
