import Foundation
import OmegaJournalCore

// Facade: tags live in `TagRepository`; these keep every existing call site
// compiling unchanged.
extension DatabaseManager {
    var tagRepository: TagRepository { TagRepository(connection: connection) }

    /// Heals drift between the junction tables and the `entries.tags` text
    /// column (see `TagRepository.reconcileTagStorage`). Runs at every launch.
    func reconcileTagStorage() { tagRepository.reconcileTagStorage() }

    func syncTagsForEntry(_ entryId: String, tags: [String]) { tagRepository.syncTagsForEntry(entryId, tags: tags) }

    func fetchTagsForEntry(_ entryId: String) -> [String]? { tagRepository.fetchTagsForEntry(entryId) }

    /// One query for every entry's tags, grouped by entry id.
    func allTagsByEntry() -> [String: [String]] { tagRepository.allTagsByEntry() }

    /// Source-compatible default (`includeHidden: true`) for existing callers;
    /// every app call site passes it explicitly and the repository requires it.
    func tagsWithCounts(includeHidden: Bool = true, journalId: String? = nil) -> [(tag: String, count: Int)] {
        tagRepository.tagsWithCounts(includeHidden: includeHidden, journalId: journalId)
    }

    /// One transaction; false (rolled back) when any step failed.
    @discardableResult
    func renameTag(from oldName: String, to newName: String, reindex: Bool = true) -> Bool {
        tagRepository.renameTag(from: oldName, to: newName, reindex: reindex)
    }

    /// Deletes one tag from every entry in one transaction.
    @discardableResult
    func deleteTag(_ name: String) -> Bool { tagRepository.deleteTag(name) }

    func applyTagDelete(_ name: String) -> Bool { tagRepository.applyTagDelete(name) }

    /// The fields `updateFTS` reads (id, title, tags); the body is never needed.
    static func ftsProbe(id: String, title: String, tags: [String]) -> JournalEntry {
        TagRepository.ftsProbe(id: id, title: title, tags: tags)
    }

    /// Rebuilds the FTS index inside a transaction.
    @discardableResult
    func rebuildFTS() -> Bool { searchIndex.reindexFTS() }
}
