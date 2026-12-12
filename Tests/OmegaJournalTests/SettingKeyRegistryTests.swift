import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// SettingKey registry (data #9): an explicit portable flag per key; the
/// exported key set is identical to the old deny-list's for every key the
/// app writes.
@MainActor
@Suite("Setting key registry", .serialized)
struct SettingKeyRegistryTests {
    /// `isPortableSetting` exactly as it shipped at 28ec265 (deny-list).
    private static func oldIsPortable(key: String, value: String) -> Bool {
        let nonPortable: Set<String> = ["backupFolderPath", "backupFolderBookmark", "lastBackupDate",
                                        "recent_searches_v1", "internal_privacy_cleanup_pending_v1"]
        if nonPortable.contains(key) || value.hasPrefix("enc1:") { return false }
        let lowered = key.lowercased()
        return !["bookmark", "password", "secret", "token", "passphrase"].contains { lowered.contains($0) }
    }

    /// Every key the app writes to the settings table, from the owning constants.
    private static var appKeys: [String] {
        [
            SettingKey.themeName, SettingKey.accentColor, SettingKey.backgroundColor, SettingKey.sidebarColor,
            SettingKey.cardColor, SettingKey.reminderEnabled, SettingKey.reminderHour, SettingKey.reminderMinute,
            SettingKey.editorFontSize,
            ThemeManager.followSystemKey, ThemeManager.lightPresetKey, ThemeManager.darkPresetKey,
            ThemeManager.accentOverrideKey("Ocean"), ThemeManager.accentOverrideKey("Paper Light"),
            "reviewHour", "reviewMinute", "reviewMonthlyDay", "reviewMonthlyEnabled", "reviewWeeklyEnabled", "reviewWeeklyWeekday",
            "goal_dailyWords", "goal_dailyEntries", "goal_weeklyEntries", "goal_weeklyWords", "goal_Daily Words",
            GoalManager.streakModeKey, GoalManager.weeklyStreakTargetKey,
            SavedSearchStore.settingKey, SmartFolderStore.settingKey, JournalViewModel.promotedSavedSearchesKey,
            JournalViewModel.activeJournalSettingKey, JournalViewModel.sortOrderSettingKey, JournalViewModel.filterSettingKey,
            AppLockManager.enabledKey, AppLockManager.timeoutKey, AppLockManager.idleKey,
            BiometricAuth.autoRelockIdleMinutesKey, SmartAssist.enabledKey, W2EditAssistPrivacy.includeHiddenKey,
            DatabaseManager.backupFolderKey, DatabaseManager.backupFolderBookmarkKey, DatabaseManager.lastBackupDateKey,
            RecentSearches.settingKey, DatabaseManager.migrationCleanupKey,
        ]
    }

    @Test("every key the app writes is registered")
    func everyAppKeyIsRegistered() {
        for key in Self.appKeys {
            #expect(SettingKey.info(for: key) != nil, "unregistered settings key \(key)")
        }
        for type in WritingGoal.GoalType.allCases {
            #expect(SettingKey.info(for: type.storageKey)?.portable == true)
        }
    }

    @Test("the export key set is identical to the old deny-list's on a fixture with all keys")
    func exportSetIsIdentical() {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        var fixture: [String: String] = [:]
        for key in Self.appKeys { fixture[key] = "v-\(key)" }
        // Values sealed with this Mac's key never travel, whatever the key.
        fixture[SettingKey.themeName] = DatabaseManager.encryptedSettingPrefix + "AAAA"
        // Keys no current code writes (older / newer builds), secret-looking or not.
        for key in ["w2PortableProbe", "someFutureKey", "apiToken", "cloudPassword", "folderBookmarkV2"] { fixture[key] = "x" }
        for (key, value) in fixture { #expect(db.setSetting(key, value: value)) }

        let old = Set(fixture.filter { Self.oldIsPortable(key: $0.key, value: $0.value) }.keys)
        let new = Set(db.archiveSnapshot().settings.keys)
        #expect(new == old)
        #expect(!new.isEmpty)
        #expect(!new.contains(SettingKey.themeName))
        #expect(!new.contains(DatabaseManager.backupFolderKey))
    }

    @Test("portable entries never look like secrets; local entries stay local")
    func portableFlagsAreExplicit() {
        for info in SettingKey.registry where info.portable {
            let name: String
            switch info.match {
            case let .exact(n): name = n
            case let .prefix(p): name = p
            }
            #expect(!["bookmark", "password", "secret", "token", "passphrase"].contains { name.lowercased().contains($0) })
        }
        #expect(SettingKey.info(for: "goal_dailyWords")?.match == .prefix("goal_"))
        #expect(SettingKey.info(for: RecentSearches.settingKey)?.portable == false)
    }

    @Test("an unregistered key keeps the legacy rule (identical export)")
    func unknownKeysKeepLegacyRule() {
        #expect(DatabaseManager.isPortableSetting(key: "someFutureKey", value: "1"))
        #expect(!DatabaseManager.isPortableSetting(key: "apiToken", value: "1"))
        #expect(!DatabaseManager.isPortableSetting(key: "someFutureKey", value: DatabaseManager.encryptedSettingPrefix + "A"))
    }
}
