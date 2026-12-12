import Darwin
import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

@Suite("VM backlinks, reviews", .serialized)
@MainActor
struct VMFeaturesTests {
    private static func isolate() throws {
        TestSharedEnvironment.pin()
    }

    @MainActor
    private func cleanup(_ vm: JournalViewModel) {
        for e in vm.db.fetchAllEntriesForExport() where e.title.hasPrefix("VMF") || e.tags.contains("vmftest") || e.tags.contains("review") {
            vm.db.hardDeleteEntry(id: e.id)
        }
        vm.db.setSetting(SavedSearchStore.settingKey, value: "")
    }

    @MainActor
    @Test("backlinks(for:) finds linking entries and excludes self")
    func backlinks() throws {
        try Self.isolate()
        let vm = JournalViewModel()
        let target = vm.createEntry(title: "VMF Garden", body: "x", tags: ["vmftest"])
        let linker = vm.createEntry(title: "VMF Monday", body: "went to [[vmf garden]]", tags: ["vmftest"])
        _ = vm.createEntry(title: "VMF Other", body: "nothing", tags: ["vmftest"])
        vm.stopEditing()
        #expect(vm.backlinks(for: target).map(\.id) == [linker.id])
        #expect(vm.backlinks(for: linker).isEmpty)
        cleanup(vm)
    }

    @MainActor
    @Test("createReviewEntry makes a tagged draft entry")
    func review() throws {
        try Self.isolate()
        let vm = JournalViewModel()
        _ = vm.createEntry(title: "VMF today", body: "hello world", tags: ["vmftest"])
        let r = vm.createReviewEntry(period: .week)
        #expect(r.title.hasPrefix("Weekly review"))
        #expect(r.tags == ["review"])
        #expect(r.body.contains("#vmftest"))
        vm.stopEditing()
        cleanup(vm)
    }
}
