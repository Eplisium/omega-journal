import Foundation

// MARK: - Incremental Spotlight

/// The minimal change between what Spotlight was given last and what it
/// should hold now (both id → title, already filtered by `SpotlightPolicy`).
public struct SpotlightDiff: Equatable, Sendable {
    /// Rebuild the whole domain (first run in this process, or after a clear).
    public var fullRebuild: Bool
    /// Ids to (re)index with their titles: new or retitled.
    public var upserts: [String: String]
    /// Ids to remove: deleted, trashed, hidden or untitled since last time.
    public var deletions: [String]

    public var isEmpty: Bool { !fullRebuild && upserts.isEmpty && deletions.isEmpty }

    public init(fullRebuild: Bool, upserts: [String: String], deletions: [String]) {
        self.fullRebuild = fullRebuild; self.upserts = upserts; self.deletions = deletions
    }

    /// `previous == nil` means nothing is known about the index yet.
    public static func between(previous: [String: String]?, current: [String: String]) -> SpotlightDiff {
        guard let previous else { return SpotlightDiff(fullRebuild: true, upserts: current, deletions: []) }
        var upserts: [String: String] = [:]
        for (id, title) in current where previous[id] != title { upserts[id] = title }
        let deletions = previous.keys.filter { current[$0] == nil }.sorted()
        return SpotlightDiff(fullRebuild: false, upserts: upserts, deletions: deletions)
    }
}
