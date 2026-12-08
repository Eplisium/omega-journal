import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

@Suite("Spotlight privacy and synchronization")
struct SpotlightSafetyTests {
    private enum Failure: Error { case platform }

    private func candidate(_ id: String, hidden: Bool = false, trashed: Bool = false) -> SpotlightPolicy.Candidate {
        .init(id: id, title: "Synthetic \(id)", isHidden: hidden, isTrashed: trashed)
    }

    @Test("Failed or partial candidate reads purge rather than acknowledge a snapshot")
    func failedReadPurges() async {
        let indexer = SpotlightIndexer(purgeStore: SpotlightMemoryPurgeStore())
        indexer.enabledOverride = true
        var calls: [W2EditSpotlightDiff] = []
        indexer.applyOverride = { calls.append($0) }
        await indexer.reindexNow { [self.candidate("a")] }
        await indexer.reindexNow { nil }
        #expect(calls.count == 2)
        #expect(calls.last == W2EditSpotlightDiff(fullRebuild: true, upserts: [:], deletions: []))
        #expect(indexer.indexed == nil)
        await indexer.reindexNow { [self.candidate("a", hidden: true)] }
        #expect(calls.last == W2EditSpotlightDiff(fullRebuild: true, upserts: [:], deletions: []))
        #expect(indexer.indexed == [:])
    }

    @Test("A failed platform operation is never cached and is retried as a full rebuild")
    func failedApplyRetries() async {
        let indexer = SpotlightIndexer(purgeStore: SpotlightMemoryPurgeStore())
        indexer.enabledOverride = true
        var calls: [W2EditSpotlightDiff] = []
        var fail = true
        indexer.throwingApplyOverride = { diff in
            calls.append(diff)
            if fail { fail = false; throw Failure.platform }
        }
        await indexer.reindexNow { [self.candidate("a")] }
        #expect(indexer.indexed == nil)
        await indexer.reindexNow { [self.candidate("a")] }
        #expect(calls.count == 3)
        #expect(calls.filter { !$0.fullRebuild }.isEmpty)
        #expect(calls[1].upserts.isEmpty)
        #expect(indexer.indexed == ["a": "Synthetic a"])
    }

    @Test("Opt-out waits for an in-flight upsert and purges after it")
    func optOutWinsRace() async {
        let indexer = SpotlightIndexer(purgeStore: SpotlightMemoryPurgeStore())
        indexer.enabledOverride = true
        let gate = SpotlightTestGate()
        var calls: [W2EditSpotlightDiff] = []
        indexer.applyOverride = { diff in
            calls.append(diff)
            if !diff.upserts.isEmpty { await gate.pause() }
        }
        let first = Task { await indexer.reindexNow { [self.candidate("a")] } }
        await gate.waitUntilPaused()
        indexer.enabledOverride = false
        indexer.removeAll()
        gate.resume()
        await first.value
        await indexer.waitForOperations()
        #expect(calls.count == 2)
        #expect(calls.last == W2EditSpotlightDiff(fullRebuild: true, upserts: [:], deletions: []))
        #expect(indexer.indexed == nil)
    }

    @Test("Hide and trash queue a purge after an in-flight upsert", arguments: [false, true])
    func visibilityWinsRace(trashed: Bool) async {
        let indexer = SpotlightIndexer(purgeStore: SpotlightMemoryPurgeStore())
        indexer.enabledOverride = true
        indexer.delay = .seconds(3600)
        let gate = SpotlightTestGate()
        var calls: [W2EditSpotlightDiff] = []
        indexer.applyOverride = { diff in
            calls.append(diff)
            if !diff.upserts.isEmpty { await gate.pause() }
        }
        let first = Task { await indexer.reindexNow { [self.candidate("a")] } }
        await gate.waitUntilPaused()
        indexer.scheduleReindex(purgeFirst: true) { [self.candidate("a", hidden: !trashed, trashed: trashed)] }
        gate.resume()
        await first.value
        await indexer.waitForOperations()
        #expect(calls.count == 2)
        #expect(calls.last == W2EditSpotlightDiff(fullRebuild: true, upserts: [:], deletions: []))
        await indexer.reindexNow { [self.candidate("a", hidden: !trashed, trashed: trashed)] }
        #expect(indexer.indexed == [:])
        indexer.removeAll() // cancel the long debounce; the fake handles the purge
        await indexer.waitForOperations()
    }
    @Test("A failed opt-out remains pending and recovers on restart while disabled")
    func restartRecoversDisabled() async {
        let store = SpotlightMemoryPurgeStore()
        var attempts = 0
        let first = SpotlightIndexer(purgeStore: store, apply: { _ in
            attempts += 1
            throw Failure.platform
        })
        first.enabledOverride = false
        first.removeAll()
        #expect(store.token != nil)
        await first.waitForOperations()
        #expect(attempts == 3)
        #expect(first.purgeFailed)
        #expect(store.token != nil)

        var recovered = 0
        let restarted = SpotlightIndexer(purgeStore: store, apply: { diff in
            #expect(diff.fullRebuild && diff.upserts.isEmpty)
            recovered += 1
        })
        restarted.enabledOverride = false
        await restarted.waitForOperations()
        #expect(recovered == 1)
        #expect(store.token == nil)
    }

    @Test("A stale purge cannot clear a newer privacy request")
    func stalePurgeCannotAcknowledgeNewRequest() async {
        let store = SpotlightMemoryPurgeStore()
        let gate = SpotlightTestGate()
        var attempts = 0
        let indexer = SpotlightIndexer(purgeStore: store, apply: { _ in
            attempts += 1
            if attempts == 1 { await gate.pause() }
            else { throw Failure.platform }
        })
        indexer.enabledOverride = true
        indexer.removeAll()
        await gate.waitUntilPaused()
        let oldToken = store.token
        indexer.removeAll()
        #expect(store.token != oldToken)
        gate.resume()
        await indexer.waitForOperations()
        #expect(attempts == 4)
        #expect(store.token != nil)
        #expect(indexer.purgeFailed)
    }

    @Test("Restrictive scheduling persists before the purge and retries transient failures")
    func privacyRequestRetries() async {
        let store = SpotlightMemoryPurgeStore()
        var attempts = 0
        let indexer = SpotlightIndexer(purgeStore: store, apply: { diff in
            #expect(store.token != nil)
            #expect(diff.upserts.isEmpty)
            attempts += 1
            if attempts < 3 { throw Failure.platform }
        })
        indexer.enabledOverride = true
        indexer.delay = .seconds(3600)
        indexer.scheduleReindex(purgeFirst: true) { [] }
        #expect(store.token != nil)
        await indexer.waitForOperations()
        #expect(attempts == 3)
        #expect(store.token == nil)
        #expect(!indexer.purgeFailed)
        indexer.removeAll() // cancel the long debounce; the fake handles the purge
        await indexer.waitForOperations()
    }

    @Test("While the index is off and no purge is owed, hide, trash and import never reach Spotlight")
    func offMeansUntouched() async {
        let store = SpotlightMemoryPurgeStore()
        var attempts = 0
        let indexer = SpotlightIndexer(purgeStore: store, apply: { _ in attempts += 1 })
        indexer.enabledOverride = false
        indexer.scheduleReindex(purgeFirst: true) { [self.candidate("a", hidden: true)] }
        indexer.invalidate()
        #expect(store.token == nil)
        await indexer.waitForOperations()
        #expect(attempts == 0)
    }

    @Test("A purge still owed after opting out runs on the next hide or trash")
    func owedPurgeRunsWhileOff() async {
        let store = SpotlightMemoryPurgeStore()
        var fail = true
        var purges = 0
        let indexer = SpotlightIndexer(purgeStore: store, apply: { diff in
            if fail { throw Failure.platform }
            #expect(diff.fullRebuild && diff.upserts.isEmpty)
            purges += 1
        })
        indexer.enabledOverride = false
        indexer.removeAll()
        await indexer.waitForOperations()
        #expect(store.token != nil)
        fail = false
        indexer.scheduleReindex(purgeFirst: true) { [self.candidate("a", hidden: true)] }
        await indexer.waitForOperations()
        #expect(purges == 1)
        #expect(store.token == nil)
    }

    @Test("A pending failed purge blocks new index writes")
    func failedPurgeBlocksIndexing() async {
        let store = SpotlightMemoryPurgeStore()
        var calls: [W2EditSpotlightDiff] = []
        let indexer = SpotlightIndexer(purgeStore: store, apply: { diff in
            calls.append(diff)
            throw Failure.platform
        })
        indexer.enabledOverride = true
        indexer.removeAll()
        await indexer.waitForOperations()
        await indexer.reindexNow { [self.candidate("a")] }
        #expect(store.token != nil)
        #expect(calls.allSatisfy { $0.upserts.isEmpty })
        #expect(indexer.indexed == nil)
    }
}

/// Main-actor continuation gate, no timing assumptions or platform services.
private final class SpotlightTestGate {
    private var paused = false
    private var started: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            release = continuation
            paused = true
            started?.resume()
            started = nil
        }
    }

    func waitUntilPaused() async {
        if paused { return }
        await withCheckedContinuation { started = $0 }
    }

    func resume() { release?.resume(); release = nil }
}
