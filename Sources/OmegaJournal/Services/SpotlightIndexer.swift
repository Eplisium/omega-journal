import Foundation
import CoreSpotlight
import SQLite3
import OmegaJournalCore

/// Opt-in (default OFF) Spotlight indexing of NON-hidden entry titles. Bodies, tags and hidden/trashed
/// entries are never handed to Spotlight; turning the setting off removes everything we indexed.
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    nonisolated static let enabledKey = "spotlight.indexTitles"
    nonisolated static let domain = "com.eplisium.omega-journal.entries"

    private var pending: Task<Void, Never>?
    /// What Spotlight was last given (id → title), nil until the first full
    /// rebuild in this process or after `removeAll`. Later passes only send
    /// the difference instead of deleting and re-adding every title.
    private(set) var indexed: [String: String]?
    /// Test seam: receives each applied diff instead of CoreSpotlight.
    var applyOverride: ((W2EditSpotlightDiff) async -> Void)?
    /// Test seam for the debounce.
    var delay: Duration = .seconds(2)
    /// Test seam for the opt-in setting.
    var enabledOverride: Bool?

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    private var enabled: Bool { enabledOverride ?? Self.isEnabled }

    /// Debounced. The SQLite handle is main-actor only, so candidates are read here
    /// (after the debounce) and only the CoreSpotlight calls run in the background.
    func scheduleReindex(db: DatabaseManager) {
        guard enabled else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, enabled else { return }
            await reindexNow(db: db)
        }
    }

    /// Reads the candidates and applies only what changed since the last pass.
    func reindexNow(db: DatabaseManager) async {
        let current = Self.indexableTitles(db.spotlightCandidates())
        let diff = W2EditSpotlightDiff.between(previous: indexed, current: current)
        guard !diff.isEmpty else { return }
        indexed = current
        if let applyOverride { await applyOverride(diff); return }
        await Self.apply(diff)
    }

    /// Forgets what was indexed, so the next pass rebuilds the whole domain
    /// (import, restore, a changed index outside our control).
    func invalidate() { indexed = nil }

    nonisolated static func indexableTitles(_ candidates: [SpotlightPolicy.Candidate]) -> [String: String] {
        var out: [String: String] = [:]
        for c in SpotlightPolicy.indexable(candidates) { out[c.id] = c.title }
        return out
    }

    @concurrent
    nonisolated static func apply(_ diff: W2EditSpotlightDiff) async {
        let items = diff.upserts.sorted { $0.key < $1.key }.map { id, title -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = title
            return CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain, attributeSet: attrs)
        }
        let index = CSSearchableIndex.default()
        if diff.fullRebuild {
            try? await index.deleteSearchableItems(withDomainIdentifiers: [domain])
        } else if !diff.deletions.isEmpty {
            try? await index.deleteSearchableItems(withIdentifiers: diff.deletions)
        }
        guard !items.isEmpty else { return }
        try? await index.indexSearchableItems(items)
    }

    /// Full rebuild from a candidate list (kept for callers that index once).
    @concurrent
    nonisolated static func index(_ candidates: [SpotlightPolicy.Candidate]) async {
        await apply(W2EditSpotlightDiff.between(previous: nil, current: indexableTitles(candidates)))
    }

    func removeAll() {
        pending?.cancel()
        indexed = nil
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.domain]) { _ in }
    }
}

extension DatabaseManager {
    /// Id/title/flags only — no bodies are decrypted. Hidden and trashed rows are flagged so policy can drop them.
    func spotlightCandidates() -> [SpotlightPolicy.Candidate] {
        guard let stmt = try? prepare("SELECT id, title, is_hidden, deleted_at IS NOT NULL FROM entries;") else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [SpotlightPolicy.Candidate] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(.init(id: String(cString: sqlite3_column_text(stmt, 0)),
                             title: String(cString: sqlite3_column_text(stmt, 1)),
                             isHidden: sqlite3_column_int(stmt, 2) != 0,
                             isTrashed: sqlite3_column_int(stmt, 3) != 0))
        }
        return out
    }
}
