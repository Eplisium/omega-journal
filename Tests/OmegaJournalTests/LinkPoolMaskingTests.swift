import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// Every link surface reads one pool (`linkableEntries`) behind one lock gate
// (`isSessionUnlocked`), so a locked session never reveals a hidden entry
// through a link feature, and the per-model override reaches all of them.
// The sidebar badge counts are computed once per library change.

@Suite("Link pool and lock gate", .serialized, .lockState)
@MainActor
struct LinkPoolMaskingTests {
    init() {
        TestSharedEnvironment.pin()
        BiometricAuth.shared.lock()
    }

    struct Fixture {
        let root: URL
        let vm: JournalViewModel
        let target: JournalEntry
        let hiddenLinker: JournalEntry
        let hiddenMention: JournalEntry
    }

    static func makeFixture() -> Fixture {
        let (root, db) = DataSafetyTests.makeDB()
        let vm = JournalViewModel(database: db)
        let target = vm.createEntry(title: "LP Target", body: "the target")
        let linker = vm.createEntry(title: "LP Secret linker", body: "see [[LP Target]]", isHidden: true)
        let mention = vm.createEntry(title: "LP Secret mention", body: "I wrote about LP Target today", isHidden: true)
        vm.createEntry(title: "LP Visible", body: "links [[LP Target]] openly")
        vm.stopEditing()
        return Fixture(root: root, vm: vm, target: target, hiddenLinker: linker, hiddenMention: mention)
    }

    @Test("locked: no link surface shows a hidden entry")
    func lockedMasksEverySurface() throws {
        let f = Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        f.vm.sessionUnlockedOverride = false
        let hiddenIds: Set<String> = [f.hiddenLinker.id, f.hiddenMention.id]
        #expect(!f.vm.linkableEntries.contains { hiddenIds.contains($0.id) })
        #expect(f.vm.backlinks(for: f.target).map(\.title) == ["LP Visible"])
        #expect(f.vm.unlinkedMentions(for: f.target).isEmpty)
        #expect(!f.vm.linkableTitles().contains("lp secret linker"))
        #expect(!f.vm.linkCandidateTitles().contains("LP Secret linker"))
        #expect(!f.vm.linkGraph(includeIsolated: true).nodes.contains { hiddenIds.contains($0.id) })
        #expect(!f.vm.openLinkedEntry(titled: "LP Secret mention"))
        #expect(!f.vm.canViewRevisions(of: f.hiddenLinker))
    }

    @Test("unlocked for this model: every link surface includes hidden entries, once each")
    func unlockedOverrideReachesEverySurface() throws {
        let f = Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // The process-wide session stays locked: only this model is unlocked.
        #expect(!BiometricAuth.shared.isAuthenticated)
        f.vm.sessionUnlockedOverride = true
        let pool = f.vm.linkableEntries.map(\.id)
        #expect(pool.count == Set(pool).count)
        #expect(pool.contains(f.hiddenLinker.id) && pool.contains(f.hiddenMention.id))
        #expect(f.vm.backlinks(for: f.target).map(\.title).sorted() == ["LP Secret linker", "LP Visible"])
        #expect(f.vm.unlinkedMentions(for: f.target).map(\.id) == [f.hiddenMention.id])
        #expect(f.vm.linkableTitles().contains("lp secret linker"))
        let candidates = f.vm.linkCandidateTitles(excluding: f.target.id)
        #expect(candidates.contains("LP Secret linker"))
        #expect(!candidates.contains("LP Target"))
        #expect(candidates.count == Set(candidates).count)
        let nodes = f.vm.linkGraph(includeIsolated: true).nodes.map(\.id)
        #expect(nodes.contains(f.hiddenLinker.id) && nodes.count == Set(nodes).count)
        #expect(f.vm.canViewRevisions(of: f.hiddenLinker))
        #expect(f.vm.openLinkedEntry(titled: "LP Secret mention"))
        #expect(f.vm.selectedEntryId == f.hiddenMention.id)
    }

    @Test("sidebar counts follow the library and change only when a count moves")
    func libraryCounts() throws {
        let f = Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let vm = f.vm
        #expect(vm.libraryCounts == LibraryCounts(vm.entries))
        #expect(vm.entriesThisWeek == 4)
        #expect(vm.favoriteCount == 0)
        #expect(vm.moodCounts[.neutral] == 4)

        let flag = CountsChangeFlag()
        withObservationTracking { _ = vm.libraryCounts } onChange: { flag.set() }
        vm.updateBody("the target, edited", for: try #require(vm.entry(id: f.target.id)))
        #expect(!flag.fired, "a body edit moves no badge")

        vm.toggleFavorite(try #require(vm.entry(id: f.target.id)))
        #expect(flag.fired)
        #expect(vm.favoriteCount == 1)
        #expect(vm.setMood(.great, for: try #require(vm.entry(id: f.target.id))))
        #expect(vm.moodCounts[.great] == 1 && vm.moodCounts[.neutral] == 3)

        // A week later the same rows are no longer "this week".
        vm.refreshLibraryCounts(now: Date().addingTimeInterval(8 * 86_400))
        #expect(vm.entriesThisWeek == 0)
        vm.refreshLibraryCounts()
        #expect(vm.entriesThisWeek == 4)
    }
}

nonisolated private final class CountsChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var fired: Bool { lock.withLock { value } }
}
