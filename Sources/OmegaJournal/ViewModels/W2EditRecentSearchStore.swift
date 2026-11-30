import Foundation
import OmegaJournalCore

// MARK: - Recent searches, sealed at rest

/// Recent search terms say a lot about a journal ("divorce", a name), so the
/// settings row holds them sealed with the journal key (AES-GCM via
/// `JournalCrypto`), never as plaintext JSON. A legacy plaintext row is still
/// read and is re-saved sealed on load. If the key is unavailable nothing is
/// written in plaintext: the list is stored empty instead.
enum W2EditRecentSearchStore {
    static let sealedPrefix = "sealed1:"

    /// Sealed text for the settings row.
    static func seal(_ searches: [String]) -> String {
        let json = RecentSearches.encode(searches)
        guard !searches.isEmpty else { return json }
        guard let sealed = try? JournalCrypto.encryptString(json) else { return "[]" }
        return sealedPrefix + sealed.base64EncodedString()
    }

    /// The stored list, and whether the row was legacy plaintext that
    /// should be re-saved sealed.
    static func open(_ raw: String) -> (searches: [String], isLegacyPlaintext: Bool) {
        guard raw.hasPrefix(sealedPrefix) else {
            let list = RecentSearches.decode(raw)
            return (list, !list.isEmpty)
        }
        guard let data = Data(base64Encoded: String(raw.dropFirst(sealedPrefix.count))),
              let json = try? JournalCrypto.decryptString(data) else { return ([], false) }
        return (RecentSearches.decode(json), false)
    }
}

extension JournalViewModel {
    func loadRecentSearches() {
        let stored = W2EditRecentSearchStore.open(db.getSetting(RecentSearches.settingKey))
        if stored.searches != recentSearches { recentSearches = stored.searches }
        if stored.isLegacyPlaintext {
            db.setSetting(RecentSearches.settingKey, value: W2EditRecentSearchStore.seal(stored.searches))
        }
    }

    func persistRecentSearches(_ searches: [String]) {
        db.setSetting(RecentSearches.settingKey, value: W2EditRecentSearchStore.seal(searches))
    }
}
