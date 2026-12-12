import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Tag rename / delete and drag-to-archive must be all-or-nothing and never
/// show a success toast for a change that was rolled back (data #3).
/// Failures are injected with TEMP triggers that RAISE(ABORT) on one row, so
/// every other statement in the transaction really succeeds first.
@MainActor
@Suite("Tag mutation honesty", .serialized)
struct TagMutationHonestyTests {
    private func makeVM() throws -> (JournalViewModel, URL) { try BrowseSupport.makeVM() }

    private func save(_ vm: JournalViewModel, title: String, tags: [String]) -> JournalEntry {
        var e = BrowseSupport.entry(title: title)
        e.tags = tags
        vm.db.saveEntry(e)
        return e
    }

    private func block(_ vm: JournalViewModel, column: String, entryId: String? = nil) {
        let when = entryId.map { " WHEN OLD.id = '\($0)'" } ?? ""
        #expect(vm.db.exec("""
            CREATE TEMP TRIGGER oj_test_block BEFORE UPDATE OF \(column) ON main.entries\(when)
            BEGIN SELECT RAISE(ABORT, 'blocked by test'); END;
            """))
    }

    private func unblock(_ vm: JournalViewModel) { vm.db.exec("DROP TRIGGER IF EXISTS temp.oj_test_block;") }

    @Test("a rolled-back tag tree rename shows an error, not \"Renamed\"")
    func renameRollbackIsReported() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = save(vm, title: "One", tags: ["work", "work/meetings"])
        vm.reload()
        block(vm, column: "tags")
        vm.renameTagTree("work", to: "job")
        unblock(vm)
        #expect(vm.toast?.isError == true)
        #expect(vm.toast?.message.hasPrefix("Renamed") == false)
        #expect(Set(vm.db.allTagNames()) == ["work", "work/meetings"])
        #expect(vm.db.renameTagTree(from: "work", to: "job") == 2)
        #expect(Set(vm.db.allTagNames()) == ["job", "job/meetings"])
    }

    @Test("renameTagTree returns nil when the transaction rolls back")
    func renameTreeReturnsNilOnRollback() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = save(vm, title: "One", tags: ["home"])
        block(vm, column: "tags")
        #expect(vm.db.renameTagTree(from: "home", to: "house") == nil)
        unblock(vm)
        #expect(vm.db.allTagNames() == ["home"])
    }

    @Test("deleting a tag tree is one transaction: a failure deletes none of it")
    func deleteTreeIsAtomic() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = save(vm, title: "Parent", tags: ["trip"])
        let child = save(vm, title: "Child", tags: ["trip/rome"])
        vm.reload()
        block(vm, column: "tags", entryId: child.id)
        vm.deleteTagEverywhere("trip")
        unblock(vm)
        #expect(vm.toast?.isError == true)
        #expect(vm.toast?.message.hasPrefix("Deleted") == false)
        #expect(Set(vm.db.allTagNames()) == ["trip", "trip/rome"])
        #expect(vm.db.fetchEntry(id: parent.id)?.tags == ["trip"])
        #expect(vm.db.fetchEntry(id: child.id)?.tags == ["trip/rome"])

        vm.deleteTagEverywhere("trip")
        #expect(vm.toast?.isError == false)
        #expect(vm.db.allTagNames().isEmpty)
        #expect(vm.db.fetchEntry(id: parent.id)?.tags == [])
        #expect(vm.db.fetchAllEntries(search: "trip").isEmpty)
    }

    @Test("deleteTag rewrites the text column and search index without the body")
    func deleteTagKeepsStoresInStep() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let e = save(vm, title: "Mixed", tags: ["keep", "drop"])
        #expect(vm.db.deleteTag("drop"))
        #expect(vm.db.fetchEntry(id: e.id)?.tags == ["keep"])
        #expect(vm.db.fetchTagsForEntry(e.id) == ["keep"])
        #expect(vm.db.fullTextSearch("drop").isEmpty)
        #expect(vm.db.fullTextSearch("keep").map(\.id) == [e.id])
        #expect(vm.db.deleteTag("never-existed"))
    }

    @Test("renaming a tag that has no row leaves no stray target tag behind")
    func renameMissingTagRollsBackInsert() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = save(vm, title: "Anchor", tags: ["anchor"])
        #expect(vm.db.renameTag(from: "ghost", to: "phantom") == false)
        #expect(vm.db.allTagNames() == ["anchor"])
        #expect(vm.db.renameTag(from: "anchor", to: "anchor"))
    }

    @Test("dragging entries onto Archive is all-or-nothing and reports a failure")
    func dropOnArchiveIsAtomic() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = save(vm, title: "A", tags: [])
        let b = save(vm, title: "B", tags: [])
        vm.reload()
        block(vm, column: "is_archived", entryId: b.id)
        vm.dropEntriesOnArchive(ids: [a.id, b.id])
        unblock(vm)
        #expect(vm.toast?.isError == true)
        #expect(vm.db.fetchEntry(id: a.id)?.isArchived == false)
        #expect(vm.db.fetchEntry(id: b.id)?.isArchived == false)

        vm.dropEntriesOnArchive(ids: [a.id, b.id])
        #expect(vm.toast?.isError == false)
        #expect(Set(vm.archivedEntries.map(\.id)) == [a.id, b.id])
        #expect(vm.entries.isEmpty)
    }
}
