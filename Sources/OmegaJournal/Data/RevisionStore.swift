import Foundation
import OmegaJournalCore

// MARK: - Entry revisions (version history)

nonisolated struct EntryRevision: Identifiable, Hashable {
    let id: String
    let entryId: String
    let createdAt: Date
    let title: String
    let wordCount: Int
    let isAuto: Bool

    var stamp: RevisionStamp { RevisionStamp(id: id, createdAt: createdAt, isAuto: isAuto) }
}

// Facade: version history lives in `RevisionRepository`; these keep every
// existing call site compiling unchanged.
extension DatabaseManager {
    var revisionRepository: RevisionRepository {
        RevisionRepository(connection: connection,
                           noteKeyError: { [weak self] in self?.noteKeyError($0) },
                           isEntryUnreadable: { [weak self] in self?.isEntryUnreadable($0) ?? false })
    }

    /// Newest first. Metadata only — bodies are decrypted on demand via `revisionBody(id:)`.
    func revisions(entryId: String) -> [EntryRevision] { revisionRepository.revisions(entryId: entryId) }

    /// nil when the read failed or stopped part-way (never a partial history).
    func revisionsChecked(entryId: String) -> [EntryRevision]? { revisionRepository.revisionsChecked(entryId: entryId) }

    /// Every revision of an entry with its decrypted body, newest first (exports).
    func revisionsWithBodies(entryId: String) -> (revisions: [(revision: EntryRevision, body: String)], failed: Int)? {
        revisionRepository.revisionsWithBodies(entryId: entryId)
    }

    func revisionCount(entryId: String) -> Int { revisionRepository.revisionCount(entryId: entryId) }

    /// Decrypted body of a revision; nil if missing or undecryptable.
    func revisionBody(id: String) -> String? { revisionRepository.revisionBody(id: id) }

    /// Takes a snapshot of `entry` following `RevisionPolicy`, then prunes.
    @discardableResult
    func snapshotRevision(of entry: JournalEntry, isAuto: Bool = true, now: Date = Date()) -> RevisionDecision {
        revisionRepository.snapshotRevision(of: entry, isAuto: isAuto, now: now)
    }

    @discardableResult
    func insertRevisionRow(id: String = UUID().uuidString, entryId: String, title: String, sealedBody: Data, wordCount: Int,
                           isAuto: Bool, createdAt: Date) -> Bool {
        revisionRepository.insertRevisionRow(id: id, entryId: entryId, title: title, sealedBody: sealedBody,
                                             wordCount: wordCount, isAuto: isAuto, createdAt: createdAt)
    }

    /// Imports a revision with its original timestamp (JSON import). Body is sealed here.
    @discardableResult
    func importRevision(entryId: String, title: String, body: String, createdAt: Date, isAuto: Bool) -> Bool {
        revisionRepository.importRevision(entryId: entryId, title: title, body: body, createdAt: createdAt, isAuto: isAuto)
    }

    /// Prunes per the retention schedule (nothing when the history can't be read).
    func pruneRevisions(entryId: String, now: Date = Date()) { revisionRepository.pruneRevisions(entryId: entryId, now: now) }
}
