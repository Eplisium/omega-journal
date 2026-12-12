import Foundation
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// `JournalMoodOption` is an AppEnum in the app target.
@Suite("Siri mood option")
struct SiriMoodOptionTests {
    @Test func moodOptionRoundTrips() {
        #expect((1...5).map { JournalMoodOption(rawMood: $0) } == [.awful, .bad, .neutral, .good, .great])
    }
}

@Suite("W1Int Siri commands", .serialized)
@MainActor
struct W1IntIntentCommandTests {
    private func makeVM() throws -> (JournalViewModel, URL) {
        let journal = TestJournal("w1int-cmd")
        let root = journal.directory
        let db = journal.db
        return (JournalViewModel(database: db), root)
    }

    @Test func appendGoesToTodaysEntryOrStartsOne() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        var selection: SidebarItem? = .calendar
        AppCommandHandling.appendToToday("First", vm: vm, selection: &selection)
        #expect(selection == .all)
        #expect(vm.entries.count == 1)
        let id = try #require(vm.entries.first?.id)
        vm.stopEditing()
        AppCommandHandling.appendToToday("Second", vm: vm, selection: &selection)
        #expect(vm.entries.count == 1)
        #expect(vm.db.fetchEntry(id: id)?.body == "First\n\nSecond")
    }

    @Test func appendWhileEditingDoesNotLoseText() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = vm.createEntry(body: "Draft")
        #expect(vm.editingEntryId == entry.id)
        var selection: SidebarItem?
        AppCommandHandling.appendToToday("Added", vm: vm, selection: &selection)
        #expect(vm.db.fetchEntry(id: entry.id)?.body == "Draft\n\nAdded")
        #expect(vm.editingEntryId == entry.id)
        #expect(vm.entry(id: entry.id)?.body == "Draft\n\nAdded")
    }

    @Test func appendNeverWritesIntoAHiddenEntry() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let hidden = vm.createEntry(body: "Secret", isHidden: true)
        vm.stopEditing()
        var selection: SidebarItem?
        AppCommandHandling.appendToToday("Public note", vm: vm, selection: &selection)
        #expect(vm.db.fetchEntry(id: hidden.id)?.body == "Secret")
        #expect(vm.db.fetchAllEntriesForExport().contains { $0.body == "Public note" && !$0.isHidden })
    }

    @Test func logMoodSetsTodaysEntryOrCreatesACheckIn() throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        var selection: SidebarItem?
        AppCommandHandling.logMood(.good, vm: vm, selection: &selection)
        let created = try #require(vm.db.fetchAllEntriesForExport().first)
        #expect(created.mood == .good)
        #expect(created.title == "Mood check-in")
        AppCommandHandling.logMood(.awful, vm: vm, selection: &selection)
        #expect(vm.db.fetchAllEntriesForExport().count == 1)
        #expect(vm.db.fetchEntry(id: created.id)?.mood == .awful)
    }

    @Test(.lockState) func bridgeAnswersOnlyWhileAttached() async throws {
        let (vm, root) = try makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        IntentJournalBridge.resolveSource = { IntentJournalBridge.source(in: registry) }
        defer { IntentJournalBridge.resolveSource = IntentJournalBridge.defaultResolveSource }
        #expect(throws: JournalIntentError.self) { try IntentJournalBridge.snapshot() }
        vm.createEntry(title: "Visible", body: "words")
        vm.createEntry(title: "Secret title", body: "secret words", tags: ["x"], isHidden: true)
        vm.stopEditing()
        registry.register(vm)
        defer { registry.unregister(vm) }
        let snap = try IntentJournalBridge.snapshot()
        let hidden = try #require(snap.records.first { $0.title == "Secret title" })
        #expect(hidden.searchText.isEmpty && hidden.tags.isEmpty)
        #expect(snap.records.first { $0.title == "Visible" }?.searchText == "words")
    }
}
