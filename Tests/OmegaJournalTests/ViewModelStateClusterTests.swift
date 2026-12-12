import Foundation
import Observation
import SwiftUI
import Testing
@testable import OmegaJournal

/// `JournalViewModel` keeps every member's spelling while its state lives in
/// clusters (`WindowUIState`, `SearchSession`, `ReflectionScope`): views must
/// still observe exactly what they read through the facade.
@Suite("View model state clusters", .serialized)
@MainActor
struct ViewModelStateClusterTests {
    final class SelectionBox { var value: SidebarItem? }

    /// Runs `read` under observation tracking, applies `change`, and reports
    /// whether the tracked reads were invalidated.
    private static func invalidates(_ read: () -> Void, by change: () -> Void) -> Bool {
        let flag = TestFlag()
        withObservationTracking(read, onChange: { @Sendable in flag.set() })
        change()
        return flag.value
    }

    @Test("the entry list re-renders for a filter change, not for another cluster's change")
    func listObservesOnlyWhatItReads() {
        TestHost.prepare()
        withTestJournal("clusters-list") { journal in
            let vm = JournalViewModel(database: journal.db)
            vm.createEntry(title: "One", body: "body")
            vm.stopEditing()
            let box = SelectionBox(); box.value = .all
            let view = EntryListView(vm: vm, selection: Binding(get: { box.value }, set: { box.value = $0 }))
            @MainActor func renders(after change: () -> Void) -> Bool {
                EntryListView.displayedEvaluations = 0
                let invalidated = Self.invalidates({ _ = view.body }, by: change)
                #expect(EntryListView.displayedEvaluations == 1, "one body evaluation was tracked")
                return invalidated
            }
            let filterChange = renders { vm.filter.favoritesOnly = true }
            #expect(filterChange, "a filter change re-evaluates the list")
            let unrelated: [(String, () -> Void)] = [
                ("window UI: toast", { vm.toast = .init(message: "Saved") }),
                ("window UI: palette", { vm.showCommandPalette = true }),
                ("reflection scope", { vm.analyticsPeriod = .sevenDays }),
                ("search session: recent searches", { vm.recentSearches = ["moon"] }),
            ]
            for (name, change) in unrelated {
                let rerendered = renders(after: change)
                #expect(!rerendered, "\(name) must not re-render the list")
            }
        }
    }

    @Test("every forwarded member is still observed through the facade")
    func forwardersAreObserved() {
        withTestJournal("clusters-observed") { journal in
            let vm = JournalViewModel(database: journal.db)
            let observed: [(String, () -> Void, () -> Void)] = [
                ("toast", { _ = vm.toast }, { vm.toast = .init(message: "x") }),
                ("selectedEntryId", { _ = vm.selectedEntryId }, { vm.selectedEntryId = "id" }),
                ("showCommandPalette", { _ = vm.showCommandPalette }, { vm.showCommandPalette = true }),
                ("bulkSelection", { _ = vm.bulkSelection }, { vm.bulkSelection = ["a"] }),
                ("isBulkSelecting", { _ = vm.isBulkSelecting }, { vm.isBulkSelecting = true }),
                ("searchText", { _ = vm.searchText }, { vm.searchText = "moon" }),
                ("searchResults", { _ = vm.searchResults }, { vm.searchResults = [] }),
                ("recentSearches", { _ = vm.recentSearches }, { vm.recentSearches = ["sun"] }),
                ("analyticsPeriod", { _ = vm.analyticsPeriod }, { vm.analyticsPeriod = .sevenDays }),
                ("analyticsVisibility", { _ = vm.analyticsVisibility }, { vm.analyticsVisibility = .includePrivate }),
            ]
            for (name, read, change) in observed {
                let invalidated = Self.invalidates(read, by: change)
                #expect(invalidated, "\(name) is observed")
            }
            // Bookkeeping and caches stay untracked, as before the split.
            let untracked: [(String, () -> Void, () -> Void)] = [
                ("searchGeneration", { _ = vm.searchGeneration }, { vm.searchGeneration += 1 }),
                ("searchDerivedLocked", { _ = vm.searchDerivedLocked }, { vm.searchDerivedLocked = true }),
                ("writingDaysCache", { _ = vm.writingDaysCache?.days }, { vm.writingDaysCache = ([], []) }),
            ]
            for (name, read, change) in untracked {
                let invalidated = Self.invalidates(read, by: change)
                #expect(!invalidated, "\(name) stays untracked")
            }
            // The storage really is the cluster's.
            vm.toast = .init(message: "routed")
            #expect(vm.windowUI.toast?.message == "routed")
            vm.searchText = "query"
            #expect(vm.searchSession.searchText == "query")
            vm.analyticsPeriod = .sevenDays
            #expect(vm.reflectionScope.analyticsPeriod == .sevenDays)
        }
    }
}
