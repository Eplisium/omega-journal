import Foundation

/// TipKit configuration. At most three tips, each shown once, all behind a
/// "Show tips" preference (UserDefaults, default on).
public enum TipsPolicy {
    public static let showTipsKey = "w2shell.showTips"
    public static let tipIDs = ["w2shell.commandPalette", "w2shell.hiddenEntries", "w2shell.askJournal"]
    public static let maxDisplayCount = 1

    public static func showsTips(storedValue: Any?) -> Bool { storedValue as? Bool ?? true }

    /// TipKit writes a datastore next to the app's data; never from the test
    /// runner or an unbundled binary.
    public static func shouldConfigure(isTestRunner: Bool, bundleIdentifier: String?) -> Bool {
        !isTestRunner && !(bundleIdentifier ?? "").isEmpty
    }
}
