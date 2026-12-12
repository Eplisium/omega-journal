import Foundation
import OmegaJournalCore

// MARK: - Sidebar destinations

/// Every place the sidebar, the command palette, the View menu and state
/// restoration can take a window. What a destination looks like and how it
/// behaves is described once, in `descriptor` (one row per case); the
/// sidebar, palette, list empty states, bulk actions and restoration all
/// read that row instead of keeping their own parallel switches.
///
/// Adding a destination: add the case, its `descriptor` row, and (if it
/// shows a list) its branch in `JournalViewModel.entries(for:)`; a reflective
/// page also needs its view in `ReflectionWorkspaceView`.
enum SidebarItem: Hashable {
    case today
    case all
    case favorites
    case thisWeek
    case mood(Mood)
    case insights
    case calendar
    case map
    case onThisDay
    case archive
    case hidden
    case trash
    case tag(String)
    case smartFolder(String)

    /// The destinations without a parameter, in command-palette order.
    static let fixedCases: [SidebarItem] = [
        .today, .all, .favorites, .thisWeek, .calendar, .map, .insights, .onThisDay, .archive, .hidden, .trash,
    ]

    /// "Go to …" rows of the command palette.
    static var paletteDestinations: [SidebarItem] { fixedCases.filter { $0.descriptor.inPalette } }

    /// The sidebar group a destination is listed in.
    enum Section: CaseIterable {
        case today, library, reflect, storage, moods, smartFolders, tags

        /// The fixed destinations of this group, in sidebar order.
        var items: [SidebarItem] { SidebarItem.fixedCases.filter { $0.descriptor.section == self } }
    }

    /// One row of the destination table.
    struct Destination: Equatable {
        let title: String
        let icon: String
        /// Stable string for `@SceneStorage` state restoration.
        let storageKey: String
        /// What a stored selection of this destination restores as. Hidden
        /// restores as All Entries: a relaunch must never open straight onto
        /// private entries.
        let restoresAs: SidebarItem
        let workspace: JournalWorkspace
        let section: Section
        /// Listed as "Go to …" in the command palette.
        let inPalette: Bool
        /// The View-menu command that selects it (its keyboard shortcut).
        let menuCommand: W2ShellMenuCommandID?
        /// Empty list, no search or filter active.
        let emptyTitle: String
        let emptySubtitle: String
        /// How a no-results state may widen the search (`ShellListRecovery`).
        let isLibraryRoot: Bool
        let canWidenToLibrary: Bool
        /// Which lifecycle transitions bulk actions offer here.
        let bulkStorage: BulkEntryStorage
    }

    static let defaultEmptyTitle = "No entries yet"
    static let defaultEmptySubtitle = "Start writing — your thoughts belong somewhere."

    // swiftlint:disable:next function_body_length
    var descriptor: Destination {
        switch self {
        case .today:
            Self.row(self, "Today", "sun.max", "today", .today, .today, menu: .showToday)
        case .all:
            Self.row(self, "All Entries", "tray.full", "all", .journal, .library, menu: .showJournal,
                     libraryRoot: true, widens: true)
        case .favorites:
            Self.row(self, "Favorites", "star", "favorites", .journal, .library, widens: true,
                     empty: ("No favorites yet", "Star an entry to keep it close."))
        case .thisWeek:
            Self.row(self, "This Week", "calendar.badge.clock", "thisWeek", .journal, .library, widens: true)
        case .mood(let m):
            Self.row(self, m.label, m.icon, "mood:\(m.rawValue)", .journal, .moods, palette: false, widens: true)
        case .insights:
            Self.row(self, "Insights", "chart.line.uptrend.xyaxis", "insights", .insights, .reflect, menu: .showInsights)
        case .calendar:
            Self.row(self, "Calendar", "calendar", "calendar", .calendar, .reflect, menu: .showCalendar)
        case .map:
            Self.row(self, "Map", "map", "map", .map, .reflect)
        case .onThisDay:
            Self.row(self, "On This Day", "clock.arrow.circlepath", "onThisDay", .onThisDay, .reflect,
                     empty: ("Nothing from this day", Self.defaultEmptySubtitle))
        case .archive:
            Self.row(self, "Archive", "archivebox", "archive", .journal, .storage, bulk: .archive,
                     empty: ("Nothing archived", "Archived entries are hidden from your main list."))
        case .hidden:
            Self.row(self, "Hidden", "lock.fill", "hidden", .journal, .storage, bulk: .hidden,
                     empty: ("No hidden entries", "Hide entries from the context menu or read view toolbar."),
                     restoresAs: .all)
        case .trash:
            Self.row(self, "Trash", "trash", "trash", .journal, .storage, bulk: .trash,
                     empty: ("Trash is empty",
                             "Deleted entries appear here for \(DatabaseManager.trashRetentionDays) days."))
        case .tag(let t):
            Self.row(self, "#\(t)", "number", "tag:\(t)", .journal, .tags, palette: false, widens: true)
        case .smartFolder(let id):
            Self.row(self, "Smart Folder", "folder.badge.gearshape", "smart:\(id)", .journal, .smartFolders,
                     palette: false, widens: true)
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func row(_ item: SidebarItem, _ title: String, _ icon: String, _ key: String, _ workspace: JournalWorkspace,
                            _ section: Section, palette: Bool = true, menu: W2ShellMenuCommandID? = nil,
                            libraryRoot: Bool = false, widens: Bool = false, bulk: BulkEntryStorage = .library,
                            empty: (String, String) = (defaultEmptyTitle, defaultEmptySubtitle),
                            restoresAs: SidebarItem? = nil) -> Destination {
        Destination(title: title, icon: icon, storageKey: key,
                    restoresAs: restoresAs ?? item,
                    workspace: workspace, section: section, inPalette: palette, menuCommand: menu,
                    emptyTitle: empty.0, emptySubtitle: empty.1, isLibraryRoot: libraryRoot,
                    canWidenToLibrary: widens, bulkStorage: bulk)
    }

    var title: String { descriptor.title }
    var icon: String { descriptor.icon }
    /// Stable string for @SceneStorage state restoration.
    var storageKey: String { descriptor.storageKey }
    /// Collection filters stay inside the Journal workspace. Reflective pages
    /// intentionally take over the content area instead of inheriting the list.
    var workspace: JournalWorkspace { descriptor.workspace }

    /// The View-menu shortcut that selects this destination, if any.
    var menuShortcut: W2ShellShortcut? { descriptor.menuCommand.flatMap(W2ShellShortcutMap.shortcut(for:)) }

    /// The destination a View-menu command selects.
    static func destination(for command: W2ShellMenuCommandID) -> SidebarItem? {
        fixedCases.first { $0.descriptor.menuCommand == command }
    }

    /// Restores a selection (`descriptor.restoresAs`). `.hidden` is never
    /// restored — a relaunch must not open straight onto private entries.
    init?(storageKey: String) {
        if let fixed = Self.fixedCases.first(where: { $0.descriptor.storageKey == storageKey }) {
            self = fixed.descriptor.restoresAs
        } else if storageKey.hasPrefix("mood:"), let raw = Int(storageKey.dropFirst(5)), let m = Mood(rawValue: raw) {
            self = .mood(m)
        } else if storageKey.hasPrefix("tag:"), storageKey.count > 4 {
            self = .tag(String(storageKey.dropFirst(4)))
        } else if storageKey.hasPrefix("smart:"), storageKey.count > 6 {
            self = .smartFolder(String(storageKey.dropFirst(6)))
        } else {
            return nil
        }
    }
}
