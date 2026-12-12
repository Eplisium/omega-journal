import AppKit
import Foundation
import OmegaJournalCore

// MARK: - Other windows on the same journal

/// Every window has its own `JournalViewModel` with its own in-memory copy of
/// the lists. When one window writes, the other windows on the same database
/// (its peers, from `W2ShellWindowRegistry.peers(of:)`) re-read exactly the
/// rows that changed (`relocateEntries`), so their lists, badges, readers and
/// later metadata writes never work from a stale copy. Changes that touch
/// many rows at once (tag-wide rewrites, notebook moves, a restored backup)
/// reload the peers instead.
///
/// Fan-out is synchronous and re-entrancy safe: a peer that writes while it
/// refreshes (it persists its own queued autosave first) queues its own
/// change, which is delivered after the current one finishes.
extension JournalViewModel {
    /// Live view models of other windows on this model's database.
    var peerModels: [JournalViewModel] {
        windowRegistry?.peers(of: self) ?? []
    }

    /// Tells every peer that the rows `ids` changed in storage.
    func notifyPeers(changed ids: [String]) {
        guard !ids.isEmpty else { return }
        LibraryPeerFanOut.post(.entries(ids), from: self)
    }

    /// Reloads every peer from storage right away (notebook-wide changes,
    /// restoring a backup). The caller has already finished its write.
    func reloadPeers() {
        LibraryPeerFanOut.post(.reload, from: self)
    }

    /// Reloads every peer once the current main-actor work has finished.
    /// Used where the write happens after the call (a tag rewrite is applied
    /// to snapshots before the database rename runs). Coalesced.
    func scheduleReloadOfPeers() {
        guard !peerModels.isEmpty, !peerReloadScheduled else { return }
        peerReloadScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.peerReloadScheduled = false
            self.reloadPeers()
        }
    }

    /// Applies a change another window made.
    func applyPeerChange(_ change: LibraryPeerFanOut.Change) {
        switch change {
        case .entries(let ids): relocateEntries(ids)
        case .reload: reload()
        }
    }

    /// The peer window already editing `id`, if any.
    func peerEditing(_ id: String) -> JournalViewModel? {
        peerModels.first { $0.editingEntryId == id }
    }
}

/// Delivers peer changes one at a time, in order (see `JournalViewModel+Peers`).
@MainActor
enum LibraryPeerFanOut {
    enum Change: Equatable {
        case entries([String])
        case reload
    }

    private final class WeakModel {
        weak var vm: JournalViewModel?
        init(_ vm: JournalViewModel) { self.vm = vm }
    }

    private static var queue: [(targets: [WeakModel], change: Change)] = []
    private static var draining = false

    static func post(_ change: Change, from source: JournalViewModel) {
        let peers = source.peerModels
        guard !peers.isEmpty else { return }
        queue.append((peers.map(WeakModel.init), change))
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            for target in next.targets { target.vm?.applyPeerChange(next.change) }
        }
    }
}
