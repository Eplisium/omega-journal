import Foundation

/// Central registry of keys stored in the SQLite `settings` table. Keep new keys here
/// instead of scattering string literals. (View-only prefs backed by `@AppStorage` keep
/// their keys in `ShellPrefs` / `ReadingPreferences`.)
nonisolated enum SettingKey {
    static let themeName = "themeName"
    static let accentColor = "accentColor"
    static let backgroundColor = "backgroundColor"
    static let sidebarColor = "sidebarColor"
    static let cardColor = "cardColor"
    static let reminderEnabled = "reminderEnabled"
    static let reminderHour = "reminderHour"
    static let reminderMinute = "reminderMinute"
    static let editorFontSize = "editorFontSize"
}

/// One row of the settings-key registry: which `settings` keys exist and
/// whether each may travel in an export / be applied from an import.
nonisolated struct SettingKeyInfo: Equatable, Sendable {
    enum Match: Equatable, Sendable {
        case exact(String)
        /// A family of keys (`goal_dailyWords`, `themeAccentOverride.Ocean`, …).
        case prefix(String)
    }

    let match: Match
    /// Explicit: true only for preferences that mean the same on another Mac.
    let portable: Bool

    static func portable(_ key: String) -> SettingKeyInfo { .init(match: .exact(key), portable: true) }
    static func local(_ key: String) -> SettingKeyInfo { .init(match: .exact(key), portable: false) }

    func matches(_ key: String) -> Bool {
        switch match {
        case let .exact(name): return key == name
        case let .prefix(prefix): return key.hasPrefix(prefix)
        }
    }
}

extension SettingKey {
    /// Every key the app stores in the `settings` table. Export and archive
    /// import carry a setting only when it is listed here as portable (an
    /// allow-list: a key nobody registered never travels). Keep the literals
    /// equal to the owning constants — `SettingKeyRegistryTests` checks them.
    static let registry: [SettingKeyInfo] = [
        // Appearance
        .portable(themeName), .portable(accentColor), .portable(backgroundColor),
        .portable(sidebarColor), .portable(cardColor), .portable(editorFontSize),
        .portable("themeFollowSystem"), .portable("themeLightPreset"), .portable("themeDarkPreset"),
        SettingKeyInfo(match: .prefix("themeAccentOverride."), portable: true),
        // Reminders and reviews
        .portable(reminderEnabled), .portable(reminderHour), .portable(reminderMinute),
        .portable("reviewHour"), .portable("reviewMinute"), .portable("reviewMonthlyDay"),
        .portable("reviewMonthlyEnabled"), .portable("reviewWeeklyEnabled"), .portable("reviewWeeklyWeekday"),
        // Goals and streaks (goal_ also covers the old "goal_<Display Name>" keys)
        SettingKeyInfo(match: .prefix("goal_"), portable: true),
        .portable("streak_mode"), .portable("streak_weeklyTarget"),
        // Organisation and list state
        .portable("saved_searches_v1"), .portable("smart_folders_v1"), .portable("smart_folders_promoted_v1"),
        .portable("ui_activeJournal"), .portable("ui_sortOrder"), .portable("ui_entryFilter"),
        // Privacy preferences (the choice, never a secret)
        .portable("appLockEnabled"), .portable("appLockTimeoutSeconds"), .portable("appLockIdleMinutes"),
        .portable("autoRelockIdleMinutes"), .portable("smartAssistEnabled"), .portable("smartAssistIncludeHidden"),
        // This Mac / this file only: device paths and bookmarks, backup
        // bookkeeping, upgrade bookkeeping, text sealed with this Mac's key.
        .local("backupFolderPath"), .local("backupFolderBookmark"), .local("lastBackupDate"),
        .local("recent_searches_v1"), .local("internal_privacy_cleanup_pending_v1"),
    ]

    /// Name fragments that keep an unregistered key from travelling.
    static func looksSecret(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return ["bookmark", "password", "secret", "token", "passphrase"].contains { lowered.contains($0) }
    }

    /// The registry row for `key` (exact names win over prefix families).
    static func info(for key: String) -> SettingKeyInfo? {
        registry.first { $0.match == .exact(key) } ?? registry.first { $0.matches(key) }
    }
}

/// Typed accessors over the string-based `getSetting`/`setSetting` pair, so call sites
/// stop hand-rolling `"1"`/`"true"` and `Int(...) ?? default` parsing.
extension DatabaseManager {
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
