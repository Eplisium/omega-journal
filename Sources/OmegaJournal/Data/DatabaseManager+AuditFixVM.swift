import Foundation
import SQLite3

extension DatabaseManager {
    // MARK: - Scoped Empty Trash

    /// Permanently deletes exactly the given entries — but only rows that are
    /// still in Trash — with their attachments and search rows, in one
    /// transaction (all or nothing). A stale id that has since been restored
    /// is skipped, never destroyed. Returns how many entries were deleted, or
    /// nil if anything failed (everything rolled back).
    func hardDeleteTrashedEntries(ids: [String]) -> Int? {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return 0 }
        var deleted = 0
        let ok = inTransaction {
            let trashed = query("SELECT id FROM entries WHERE deleted_at IS NOT NULL;", context: "hardDeleteTrashedEntries") {
                $0.optionalText(0)
            }
            guard let trashed else {
                flagTransactionFailure()
                reportError("Couldn't read Trash — nothing was deleted.")
                return
            }
            let targets = trashed.filter(wanted.contains)
            for id in targets { hardDeleteEntry(id: id) }
            deleted = targets.count
        }
        return ok ? deleted : nil
    }
}
