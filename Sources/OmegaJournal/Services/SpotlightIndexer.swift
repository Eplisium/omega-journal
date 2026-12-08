import Foundation
import CoreSpotlight
import SQLite3
import OmegaJournalCore
import os

/// Tokens keep an older in-flight purge from acknowledging a newer request.
protocol SpotlightPurgeStore: AnyObject {
    var token: String? { get set }
}

final class SpotlightMemoryPurgeStore: SpotlightPurgeStore {
    var token: String?
}

private final class SpotlightDefaultsPurgeStore: SpotlightPurgeStore {
    private let key = "spotlight.pendingPrivacyPurge"
    var token: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            if !UserDefaults.standard.synchronize() {
                Logger(subsystem: "com.eplisium.omega-journal", category: "Spotlight")
                    .error("Unable to flush Spotlight privacy-purge state")
            }
        }
    }
}

/// Only non-hidden, non-trashed titles are eligible for this opt-in index.
final class SpotlightIndexer {
    static let shared = SpotlightIndexer(purgeStore: SpotlightDefaultsPurgeStore())
    nonisolated static let enabledKey = "spotlight.indexTitles"
    nonisolated static let domain = "com.eplisium.omega-journal.entries"

    private var pending: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var generation: UInt64 = 0
    private let purgeStore: any SpotlightPurgeStore
    private let logger = Logger(subsystem: "com.eplisium.omega-journal", category: "Spotlight")
    private(set) var indexed: [String: String]?
    private(set) var purgeFailed = false
    // Keep the existing nonthrowing seam for older tests; the throwing seam
    // models partial platform failures without ever accessing CoreSpotlight.
    var applyOverride: ((W2EditSpotlightDiff) async -> Void)?
    var throwingApplyOverride: ((W2EditSpotlightDiff) async throws -> Void)?
    var delay: Duration = .seconds(2)
    var enabledOverride: Bool?

    /// Only the app singleton uses the persistent store. Fakes are installed
    /// before startup recovery is enqueued, without touching CoreSpotlight.
    init(purgeStore: (any SpotlightPurgeStore)? = nil,
         apply: ((W2EditSpotlightDiff) async throws -> Void)? = nil) {
        self.purgeStore = purgeStore ?? SpotlightMemoryPurgeStore()
        self.throwingApplyOverride = apply
        if let token = self.purgeStore.token { enqueuePurge(token: token) }
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    private var enabled: Bool { enabledOverride ?? Self.isEnabled }

    /// False while the index is off and no purge is owed: opting out queues a
    /// purge whose token stays set until it succeeds, so nothing of ours can be
    /// in Spotlight then. Journals that never opted in never reach CoreSpotlight.
    private var mayHoldIndexedTitles: Bool { enabled || purgeStore.token != nil }

    /// Chain whole operations, not individual platform calls: main actor tasks
    /// can interleave at every await. Never cancel an operation already sent to
    /// Spotlight; a later purge must wait for it to finish.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        tail = task
        return task
    }

    func scheduleReindex(db: DatabaseManager) {
        scheduleReindex { db.spotlightCandidates() }
    }

    /// Use immediately after a successful hide, trash or deletion.
    func schedulePrivacyReindex(db: DatabaseManager) {
        scheduleReindex(purgeFirst: true) { db.spotlightCandidates() }
    }

    /// Ordinary updates keep the previous index available during debounce;
    /// privacy-restricting mutations first queue a fail-closed domain purge.
    func scheduleReindex(purgeFirst: Bool = false, read: @escaping @MainActor () -> [SpotlightPolicy.Candidate]?) {
        if purgeFirst, mayHoldIndexedTitles {
            pending?.cancel()
            generation &+= 1
            markAndEnqueuePurge()
        }
        guard enabled else { return }
        pending?.cancel()
        generation &+= 1
        pending = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, enabled else { return }
            await reindexNow(read: read)
        }
    }

    func reindexNow(db: DatabaseManager) async {
        await reindexNow { db.spotlightCandidates() }
    }

    func reindexNow(read: @escaping @MainActor () -> [SpotlightPolicy.Candidate]?) async {
        let request = generation
        let task = enqueue { [self] in
            guard enabled, request == generation else { return }
            if let token = purgeStore.token {
                await purge(token: token)
                guard purgeStore.token == nil, enabled, request == generation else { return }
            }
            guard let candidates = read() else {
                // A partial read is not an empty authoritative snapshot. A
                // hidden title may already be indexed, so clear the domain.
                await purge(token: markPurge())
                return
            }
            let current = Self.indexableTitles(candidates)
            let diff = W2EditSpotlightDiff.between(previous: indexed, current: current)
            guard !diff.isEmpty else { return }
            do {
                try await perform(diff)
                // A newer request always owns the eventual correction.
                indexed = request == generation && enabled ? current : nil
            } catch {
                // The platform may have applied only part of the diff, including
                // a failed privacy deletion. Try a fail-closed domain purge now.
                // A newer queued privacy request owns its own token and purge.
                if purgeStore.token == nil { await purge(token: markPurge()) }
            }
        }
        await task.value
    }

    func invalidate() {
        generation &+= 1
        indexed = nil
        if mayHoldIndexedTitles { markAndEnqueuePurge() }
    }

    nonisolated static func indexableTitles(_ candidates: [SpotlightPolicy.Candidate]) -> [String: String] {
        var out: [String: String] = [:]
        for c in SpotlightPolicy.indexable(candidates) { out[c.id] = c.title }
        return out
    }

    private func perform(_ diff: W2EditSpotlightDiff) async throws {
        if let throwingApplyOverride { try await throwingApplyOverride(diff) }
        else if let applyOverride { await applyOverride(diff) }
        else { try await Self.apply(diff) }
    }

    @concurrent
    nonisolated static func apply(_ diff: W2EditSpotlightDiff) async throws {
        let items = diff.upserts.sorted { $0.key < $1.key }.map { id, title -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = title
            return CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain, attributeSet: attrs)
        }
        let index = CSSearchableIndex.default()
        if diff.fullRebuild {
            try await index.deleteSearchableItems(withDomainIdentifiers: [domain])
        } else if !diff.deletions.isEmpty {
            try await index.deleteSearchableItems(withIdentifiers: diff.deletions)
        }
        if !items.isEmpty { try await index.indexSearchableItems(items) }
    }

    private func markPurge() -> String {
        let token = UUID().uuidString
        purgeStore.token = token
        return token
    }

    private func purge(token: String) async {
        indexed = nil
        for _ in 0..<3 {
            do {
                try await perform(W2EditSpotlightDiff(fullRebuild: true, upserts: [:], deletions: []))
                if purgeStore.token == token {
                    purgeStore.token = nil
                    purgeFailed = false
                }
                return
            } catch {
                if purgeStore.token != token { return }
            }
        }
        purgeFailed = true
        logger.error("Spotlight privacy purge failed; recovery remains pending")
    }

    private func enqueuePurge(token: String) { _ = enqueue { [self] in await purge(token: token) } }

    private func markAndEnqueuePurge() { enqueuePurge(token: markPurge()) }

    func removeAll() {
        pending?.cancel()
        generation &+= 1
        indexed = nil
        markAndEnqueuePurge()
    }

    /// Test seam: await all operations submitted before this call.
    func waitForOperations() async { await tail?.value }
}

extension DatabaseManager {
    /// nil means a failed or partial read, never an authoritative empty list.
    func spotlightCandidates() -> [SpotlightPolicy.Candidate]? {
        guard let stmt = prepareRead("SELECT id, title, is_hidden, deleted_at IS NOT NULL FROM entries;") else { return nil }
        defer { sqlite3_finalize(stmt) }
        let failures = readFailureCount
        var out: [SpotlightPolicy.Candidate] = []
        var invalid = false
        forEachRow(stmt) {
            guard let id = sqlite3_column_text(stmt, 0), let title = sqlite3_column_text(stmt, 1) else {
                invalid = true
                return
            }
            out.append(.init(id: String(cString: id), title: String(cString: title),
                             isHidden: sqlite3_column_int(stmt, 2) != 0,
                             isTrashed: sqlite3_column_int(stmt, 3) != 0))
        }
        if invalid { noteReadFailure("spotlightCandidates invalid row") }
        return readFailureCount == failures ? out : nil
    }
}
