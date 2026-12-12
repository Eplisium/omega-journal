import Foundation
import OmegaJournalCore

// MARK: - What each sidebar destination shows

/// The model side of the destination table (`SidebarItem.descriptor`): the
/// entries a destination lists and the badge its sidebar row shows. One
/// switch each (they need the model); everything static lives in the table.
extension JournalViewModel {
    /// The entries a destination lists before the filter bar is applied.
    /// Smart folders evaluate their rules over the whole library, so callers
    /// compute this once per render.
    func entries(for selection: SidebarItem?) -> [JournalEntry] {
        switch selection {
        case .favorites: libraryEntries.filter(\.isFavorite)
        case .thisWeek: libraryEntries.filter { Self.isInThisWeekWindow($0.createdAt) }
        case .mood(let m): libraryEntries.filter { $0.mood == m }
        case .tag(let t): EntryFilter.entries(libraryEntries, taggedWith: t, hiddenLocked: hiddenLocked)
        case .smartFolder(let id): smartFolder(id: id).map { smartFolderEntries($0, from: libraryEntries) } ?? []
        // Same privacy-scoped source as the sidebar badge and Today/On This Day surfaces.
        case .onThisDay: reflectiveOnThisDay
        case .archive: entriesMatchingCurrentSearch(in: archivedEntries)
        case .hidden: entriesMatchingCurrentSearch(in: hiddenEntries)
        case .trash: entriesMatchingCurrentSearch(in: trashedEntries)
        case .all, .today, .calendar, .map, .insights, nil: libraryEntries
        }
    }

    /// `entries(for:)` with the filter bar applied: what the list shows.
    func displayedEntries(for selection: SidebarItem?) -> [JournalEntry] {
        let base = entries(for: selection)
        guard filter.isActive else { return base }
        let locked = hiddenLocked
        return base.filter { filter.matches($0, hiddenLocked: locked) }
    }

    /// The count a destination's sidebar row shows; nil for rows without a
    /// badge (pages, and tags, whose section draws its own counts).
    func sidebarBadge(for item: SidebarItem) -> Int? {
        switch item {
        case .today, .calendar, .map, .insights, .tag: nil
        case .all: entries.count
        case .favorites: favoriteCount
        case .thisWeek: entriesThisWeek
        case .onThisDay: reflectiveOnThisDay.count
        case .archive: archivedEntries.count
        case .hidden: hiddenCount
        case .trash: trashedEntries.count
        case .mood(let m): moodCounts[m] ?? 0
        case .smartFolder(let id): smartFolderCounts[id] ?? 0
        }
    }

    /// The name a destination shows (a smart folder shows its own name).
    func sidebarTitle(for item: SidebarItem) -> String {
        if case .smartFolder(let id) = item { return smartFolder(id: id)?.name ?? item.title }
        return item.title
    }
}
