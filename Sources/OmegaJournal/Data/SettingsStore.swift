import Foundation

// MARK: - Settings store
//
// The `settings` key/value table and its typed accessors. Holds only the
// shared connection; `DatabaseManager` forwards `getSetting`/`setSetting`
// and the typed helpers here. Keys are persisted: never rename one.

struct SettingsStore: ConnectionBacked {
    let connection: DatabaseConnection

    func getSetting(_ key: String, defaultValue: String = "") -> String {
        scalarText("SELECT value FROM settings WHERE key = ?;", context: "getSetting",
                   bind: { self.bindText($0, index: 1, value: key) }) ?? defaultValue
    }

    /// Stores a setting. Returns whether the write landed (callers may ignore).
    @discardableResult
    func setSetting(_ key: String, value: String) -> Bool {
        execChecked("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;",
                    context: "Saving setting '\(key)' failed") { stmt in
            bindText(stmt, index: 1, value: key)
            bindText(stmt, index: 2, value: value)
        }
    }

    /// Accepts both `"true"` and `"1"` as true (older code used either spelling).
    func bool(_ key: String, default fallback: Bool = false) -> Bool {
        let raw = getSetting(key, defaultValue: "")
        if raw.isEmpty { return fallback }
        return raw == "true" || raw == "1"
    }

    @discardableResult
    func setBool(_ key: String, _ value: Bool, asDigit: Bool = false) -> Bool {
        setSetting(key, value: asDigit ? (value ? "1" : "0") : (value ? "true" : "false"))
    }

    func int(_ key: String, default fallback: Int) -> Int {
        Int(getSetting(key, defaultValue: "\(fallback)")) ?? fallback
    }

    @discardableResult
    func setInt(_ key: String, _ value: Int) -> Bool {
        setSetting(key, value: "\(value)")
    }
}
