import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// The sidebar destination table (`SidebarItem.descriptor`) replaced five
/// parallel switches in ContentView plus copies in the list, palette, sidebar
/// and View menu. These tests pin today's values so the table can't drift.
@MainActor
@Suite("Sidebar destination table")
struct SidebarDestinationTableTests {
    /// Every case, the families with a sample parameter. The switch is
    /// exhaustive on purpose: a new case doesn't compile until it is listed.
    static func sample(_ item: SidebarItem) -> Bool {
        switch item {
        case .today, .all, .favorites, .thisWeek, .insights, .calendar, .map, .onThisDay,
             .archive, .hidden, .trash: true
        case .mood, .tag, .smartFolder: false
        }
    }

    static let everyCase: [SidebarItem] = SidebarItem.fixedCases
        + Mood.allCases.map { .mood($0) } + [.tag("work/notes"), .smartFolder("F1")]

    /// The values the old ContentView switches returned (title, icon, storage key, workspace).
    static let legacy: [(SidebarItem, String, String, String, JournalWorkspace)] = [
        (.today, "Today", "sun.max", "today", .today),
        (.all, "All Entries", "tray.full", "all", .journal),
        (.favorites, "Favorites", "star", "favorites", .journal),
        (.thisWeek, "This Week", "calendar.badge.clock", "thisWeek", .journal),
        (.insights, "Insights", "chart.line.uptrend.xyaxis", "insights", .insights),
        (.calendar, "Calendar", "calendar", "calendar", .calendar),
        (.map, "Map", "map", "map", .map),
        (.onThisDay, "On This Day", "clock.arrow.circlepath", "onThisDay", .onThisDay),
        (.archive, "Archive", "archivebox", "archive", .journal),
        (.hidden, "Hidden", "lock.fill", "hidden", .journal),
        (.trash, "Trash", "trash", "trash", .journal),
        (.tag("a/b"), "#a/b", "number", "tag:a/b", .journal),
        (.smartFolder("X"), "Smart Folder", "folder.badge.gearshape", "smart:X", .journal),
    ]

    @Test("every case has a row; every parameterless case is in fixedCases")
    func everyCaseHasARow() {
        for item in Self.everyCase {
            let row = item.descriptor
            #expect(!row.title.isEmpty && !row.icon.isEmpty && !row.storageKey.isEmpty, "\(item)")
            #expect(Self.sample(item) == SidebarItem.fixedCases.contains(item), "\(item)")
        }
        #expect(Set(SidebarItem.fixedCases).count == SidebarItem.fixedCases.count)
        #expect(SidebarItem.fixedCases.count == 11)
    }

    @Test("title, icon, storage key and workspace are unchanged")
    func legacyValues() {
        for (item, title, icon, key, workspace) in Self.legacy {
            #expect(item.title == title)
            #expect(item.icon == icon)
            #expect(item.storageKey == key)
            #expect(item.workspace == workspace)
        }
        for mood in Mood.allCases {
            let item = SidebarItem.mood(mood)
            #expect(item.title == mood.label && item.icon == mood.icon)
            #expect(item.storageKey == "mood:\(mood.rawValue)" && item.workspace == .journal)
        }
    }

    @Test("every destination round-trips through its storage key, except Hidden")
    func storageRoundTrip() {
        for item in Self.everyCase where item != .hidden {
            #expect(SidebarItem(storageKey: item.storageKey) == item, "\(item)")
        }
        // Privacy: a relaunch never opens straight onto private entries.
        #expect(SidebarItem(storageKey: "hidden") == .all)
        #expect(SidebarItem.hidden.descriptor.restoresAs == .all)
        #expect(SidebarItem(storageKey: "tag:") == nil)
        #expect(SidebarItem(storageKey: "smart:") == nil)
        #expect(SidebarItem(storageKey: "mood:99") == nil)
        #expect(SidebarItem(storageKey: "nope") == nil)
    }

    @Test("palette, sidebar groups and View-menu shortcuts are unchanged")
    func paletteGroupsAndShortcuts() {
        #expect(SidebarItem.paletteDestinations
                == [.today, .all, .favorites, .thisWeek, .calendar, .map, .insights, .onThisDay, .archive, .hidden, .trash])
        #expect(SidebarItem.Section.today.items == [.today])
        #expect(SidebarItem.Section.library.items == [.all, .favorites, .thisWeek])
        #expect(SidebarItem.Section.reflect.items == [.calendar, .map, .insights, .onThisDay])
        #expect(SidebarItem.Section.storage.items == [.archive, .hidden, .trash])
        let menu: [(W2ShellMenuCommandID, SidebarItem)] = [
            (.showToday, .today), (.showJournal, .all), (.showCalendar, .calendar), (.showInsights, .insights),
        ]
        for (command, item) in menu {
            #expect(SidebarItem.destination(for: command) == item)
            #expect(item.menuShortcut == W2ShellShortcutMap.shortcut(for: command))
            #expect(item.menuShortcut != nil)
        }
        #expect(SidebarItem.destination(for: .togglePin) == nil)
        #expect(SidebarItem.fixedCases.filter { $0.menuShortcut != nil }.count == 4)
    }

    @Test("empty states, recovery and bulk storage match the list's old switches")
    func listBehaviour() {
        let empties: [(SidebarItem, String, String)] = [
            (.trash, "Trash is empty", "Deleted entries appear here for \(DatabaseManager.trashRetentionDays) days."),
            (.archive, "Nothing archived", "Archived entries are hidden from your main list."),
            (.hidden, "No hidden entries", "Hide entries from the context menu or read view toolbar."),
            (.favorites, "No favorites yet", "Star an entry to keep it close."),
            (.onThisDay, "Nothing from this day", "Start writing — your thoughts belong somewhere."),
            (.all, "No entries yet", "Start writing — your thoughts belong somewhere."),
            (.mood(.good), "No entries yet", "Start writing — your thoughts belong somewhere."),
        ]
        for (item, title, subtitle) in empties {
            #expect(item.descriptor.emptyTitle == title)
            #expect(item.descriptor.emptySubtitle == subtitle)
        }
        for item in Self.everyCase {
            let context = EntryListView.recoveryContext(for: item)
            let widens: Bool = switch item {
            case .all, .favorites, .thisWeek, .mood, .tag, .smartFolder: true
            default: false
            }
            #expect(context.isLibraryRoot == (item == .all), "\(item)")
            #expect(context.canWidenToLibrary == widens, "\(item)")
            let bulk: BulkEntryStorage = switch item {
            case .archive: .archive
            case .hidden: .hidden
            case .trash: .trash
            default: .library
            }
            #expect(item.descriptor.bulkStorage == bulk, "\(item)")
        }
        #expect(EntryListView.recoveryContext(for: nil) == (true, true))
    }

    @Test("badges and lists equal what the sidebar and list computed before")
    func countsAndLists() {
        withTestJournal("sidebar-table") { journal in
            let vm = journal.vm
            let fav = vm.createEntry(title: "Fav", body: "a", tags: ["work"], mood: .good)
            vm.toggleFavorite(fav)
            vm.createEntry(title: "Plain", body: "b", mood: .awful)
            let archived = vm.createEntry(title: "Old", body: "c")
            vm.toggleArchive(archived)
            let trashed = vm.createEntry(title: "Gone", body: "d")
            vm.deleteEntry(trashed)
            vm.stopEditing()

            #expect(vm.sidebarBadge(for: .all) == vm.entries.count)
            #expect(vm.sidebarBadge(for: .favorites) == vm.favoriteCount)
            #expect(vm.sidebarBadge(for: .thisWeek) == vm.entriesThisWeek)
            #expect(vm.sidebarBadge(for: .onThisDay) == vm.reflectiveOnThisDay.count)
            #expect(vm.sidebarBadge(for: .archive) == vm.archivedEntries.count)
            #expect(vm.sidebarBadge(for: .hidden) == vm.hiddenCount)
            #expect(vm.sidebarBadge(for: .trash) == vm.trashedEntries.count)
            for mood in Mood.allCases {
                #expect(vm.sidebarBadge(for: .mood(mood)) == (vm.moodCounts[mood] ?? 0))
            }
            for page in [SidebarItem.today, .calendar, .map, .insights, .tag("work")] {
                #expect(vm.sidebarBadge(for: page) == nil)
            }
            #expect(vm.sidebarBadge(for: .all) == 2 && vm.sidebarBadge(for: .favorites) == 1)
            #expect(vm.sidebarBadge(for: .archive) == 1 && vm.sidebarBadge(for: .trash) == 1)

            #expect(vm.entries(for: .all).map(\.id) == vm.libraryEntries.map(\.id))
            #expect(vm.entries(for: nil).map(\.id) == vm.libraryEntries.map(\.id))
            #expect(vm.entries(for: .favorites).map(\.id) == [fav.id])
            #expect(vm.entries(for: .mood(.good)).map(\.id) == [fav.id])
            #expect(vm.entries(for: .tag("work")).map(\.id) == [fav.id])
            #expect(vm.entries(for: .archive).map(\.id) == [archived.id])
            #expect(vm.entries(for: .trash).map(\.id) == [trashed.id])
            #expect(vm.entries(for: .smartFolder("missing")).isEmpty)
            #expect(vm.sidebarTitle(for: .smartFolder("missing")) == "Smart Folder")
            #expect(vm.sidebarTitle(for: .trash) == "Trash")

            vm.filter.moods = [.awful]
            defer { vm.filter = .empty }
            #expect(vm.displayedEntries(for: .all).map(\.title) == ["Plain"])
            #expect(vm.displayedEntries(for: .favorites).isEmpty)
        }
    }
}
