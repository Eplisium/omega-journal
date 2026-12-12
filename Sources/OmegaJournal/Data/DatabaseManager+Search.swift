import Foundation
import OmegaJournalCore

// Facade: the FTS index lives in `SearchIndex`; these keep every existing
// call site compiling unchanged.
extension DatabaseManager {
    var searchIndex: SearchIndex { SearchIndex(connection: connection) }

    /// rowid of the entry's FTS row via `entries_fts_map` (V9).
    func ftsRowid(for entryId: String, create: Bool) -> Int64? { searchIndex.ftsRowid(for: entryId, create: create) }

    func removeFTS(entryId: String) { searchIndex.removeFTS(entryId: entryId) }

    func updateFTS(_ entry: JournalEntry) { searchIndex.updateFTS(entry) }

    /// Rebuilds the whole index (and the id→rowid map) from `entries`.
    /// Returns false if any step failed (caller's transaction is flagged).
    @discardableResult
    func reindexFTS() -> Bool { searchIndex.reindexFTS() }

    static var ftsSecureDeleteMinimumVersion: Int32 { SearchIndex.ftsSecureDeleteMinimumVersion }

    static var systemSupportsFTSSecureDelete: Bool { SearchIndex.systemSupportsFTSSecureDelete }

    /// True when the persistent FTS5 `secure-delete` option is on.
    var ftsSecureDeleteEnabled: Bool { searchIndex.ftsSecureDeleteEnabled }

    func enableFTSSecureDeleteIfSupported() { searchIndex.enableFTSSecureDeleteIfSupported() }
}
