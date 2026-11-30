import Foundation
import OmegaJournalCore

// MARK: - Recent searches, sealed at rest

/// Recent search terms say a lot about a journal ("divorce", a name), so the
/// settings row is stored through the database's one encrypted-settings
/// mechanism (`setEncryptedSetting` / `encryptedSetting`, "enc1:" prefix),
/// which portable restore re-keys. Two older formats still load and are
/// re-stored in that format on first read:
/// - a legacy plaintext JSON row (before wave 2), and
/// - the interim editor format ("sealed1:" + base64 AES-GCM of the JSON).
/// If the key is unavailable nothing is written in plaintext: the list is
/// stored empty instead.
enum W2EditRecentSearchStore {
    /// The superseded editor-only format: read for migration, never written.
    static let legacySealedPrefix = "sealed1:"

    /// The list in a "sealed1:" row (empty if it can't be opened), or nil
    /// when the row isn't in that format.
    static func openLegacySealed(_ raw: String) -> [String]? {
        guard raw.hasPrefix(legacySealedPrefix) else { return nil }
        guard let data = Data(base64Encoded: String(raw.dropFirst(legacySealedPrefix.count))),
              let json = try? JournalCrypto.decryptString(data) else { return [] }
        return RecentSearches.decode(json)
    }
}

extension JournalViewModel {
    func loadRecentSearches() {
        let key = RecentSearches.settingKey
        let loaded: [String]
        if let legacy = W2EditRecentSearchStore.openLegacySealed(db.getSetting(key)) {
            loaded = legacy
            persistRecentSearches(legacy)
        } else {
            // A plaintext row is re-stored sealed by `encryptedSetting` itself.
            loaded = RecentSearches.decode(db.encryptedSetting(key, defaultValue: "[]"))
        }
        if loaded != recentSearches { recentSearches = loaded }
    }

    func persistRecentSearches(_ searches: [String]) {
        let key = RecentSearches.settingKey
        if !db.setEncryptedSetting(key, value: RecentSearches.encode(searches)) {
            // No key: never fall back to writing the terms in plaintext.
            db.setSetting(key, value: "[]")
        }
    }
}
