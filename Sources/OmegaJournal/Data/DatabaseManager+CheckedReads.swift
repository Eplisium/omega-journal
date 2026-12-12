import Foundation

// MARK: - Checked reads
//
// "A failed read is never empty" as types instead of caller discipline:
// `fetchEntry` returns nil for both "missing" and "failed", and
// `fetchTagsForEntry` nil for both "no tags" and "failed". The checked
// variants say which. `readFailureCount` stays the counter behind the
// view model's banner; nobody should have to diff it by hand.

/// A read that failed (or stopped part-way); the details are in the log.
struct ReadFailure: Error, Equatable {
    let context: String
}

extension DatabaseManager {
    /// Runs `body` and says whether any read inside it failed.
    func trackingReads<T>(_ body: () -> T) -> (value: T, failed: Bool) {
        let before = readFailureCount
        let value = body()
        return (value, readFailureCount != before)
    }

    /// `.success(nil)` only when the entry provably doesn't exist.
    func fetchEntryChecked(id: String) -> Result<JournalEntry?, ReadFailure> {
        let read = trackingReads { fetchEntry(id: id) }
        return read.failed ? .failure(ReadFailure(context: "fetchEntry")) : .success(read.value)
    }

    /// `.success([])` only when the entry provably has no junction tags.
    func fetchTagsForEntryChecked(_ entryId: String) -> Result<[String], ReadFailure> {
        let read = trackingReads { fetchTagsForEntry(entryId) }
        return read.failed ? .failure(ReadFailure(context: "fetchTagsForEntry")) : .success(read.value ?? [])
    }
}
