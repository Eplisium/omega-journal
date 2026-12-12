import Foundation
import OmegaJournalCore

// MARK: - Spotlight candidates (read side of SpotlightIndexer)

extension DatabaseManager {
    /// nil means a failed or partial read, never an authoritative empty list.
    func spotlightCandidates() -> [SpotlightPolicy.Candidate]? {
        var invalid = false
        let rows = query("SELECT id, title, is_hidden, deleted_at IS NOT NULL FROM entries;", context: "spotlightCandidates") { row -> SpotlightPolicy.Candidate? in
            guard let id = row.optionalText(0), let title = row.optionalText(1) else {
                invalid = true
                return nil
            }
            return .init(id: id, title: title, isHidden: row.bool(2), isTrashed: row.bool(3))
        }
        guard !invalid else {
            noteReadFailure("spotlightCandidates invalid row")
            return nil
        }
        return rows
    }
}
