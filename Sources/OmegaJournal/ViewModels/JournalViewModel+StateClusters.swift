import Foundation
import OmegaJournalCore

// MARK: - State clusters
//
// `JournalViewModel` stays the facade every view and test talks to, but its
// state lives in clusters with one owner each. The members keep their old
// spelling as forwarders below, so call sites read and write them as before;
// observation follows the cluster's own properties (each cluster is
// @Observable), so a view still re-renders only for what it reads.
//
// Library lists, counts and organization state stay on the model itself
// (`entries` drives counts, link titles and search through its observer).

/// Per-window UI state: selection, the transient toast, the command palette
/// and bulk selection. Nothing here is shared between windows.
@MainActor
@Observable
final class WindowUIState {
    var selectedEntryId: String?
    var showCommandPalette = false
    var toast: JournalViewModel.Toast?
    /// Entry ids selected for bulk actions (multi-select mode in the list).
    var bulkSelection: Set<String> = []
    var isBulkSelecting = false
}

/// The library search session: query text, published results, and the
/// bookkeeping that keeps a slow background search from publishing stale
/// results (`searchGeneration`, `searchDerivedLocked`).
@MainActor
@Observable
final class SearchSession {
    var searchText: String = ""
    /// Separate from the active-library snapshot so Calendar, sidebar counts,
    /// goals and Insights never become search-dependent.
    var searchResults: [JournalEntry]?
    var recentSearches: [String] = []
    /// Bumped by every search run; only the newest may publish.
    @ObservationIgnored var searchGeneration = 0
    @ObservationIgnored var searchDebounce: Task<Void, Never>?
    /// Lock state the current results were derived under (nil = none yet).
    @ObservationIgnored var searchDerivedLocked: Bool?
}

/// What the reflective surfaces (Insights, Calendar, On This Day) look at,
/// plus their caches, which are written outside view bodies and stay untracked.
@MainActor
@Observable
final class ReflectionScope {
    var analyticsPeriod: AnalyticsPeriod = .thirtyDays
    var analyticsVisibility: AnalyticsVisibility = .visibleOnly
    /// Recent Insights theme results (see `InsightsThemeCache`).
    @ObservationIgnored var insightsThemeCache = InsightsThemeCache()
    /// Distinct writing days, cached against a cheap fingerprint so
    /// keystroke-driven `entries` updates don't redo calendar math.
    @ObservationIgnored var writingDaysCache: (key: [Double], days: Set<Date>)?
}

// MARK: Forwarders (the facade keeps every member's spelling)

extension JournalViewModel {
    var selectedEntryId: String? {
        get { windowUI.selectedEntryId }
        set { windowUI.selectedEntryId = newValue }
    }
    var showCommandPalette: Bool {
        get { windowUI.showCommandPalette }
        set { windowUI.showCommandPalette = newValue }
    }
    var toast: Toast? {
        get { windowUI.toast }
        set { windowUI.toast = newValue }
    }
    var bulkSelection: Set<String> {
        get { windowUI.bulkSelection }
        set { windowUI.bulkSelection = newValue }
    }
    var isBulkSelecting: Bool {
        get { windowUI.isBulkSelecting }
        set { windowUI.isBulkSelecting = newValue }
    }

    var searchText: String {
        get { searchSession.searchText }
        set { searchSession.searchText = newValue }
    }
    var searchResults: [JournalEntry]? {
        get { searchSession.searchResults }
        set { searchSession.searchResults = newValue }
    }
    var recentSearches: [String] {
        get { searchSession.recentSearches }
        set { searchSession.recentSearches = newValue }
    }
    var searchGeneration: Int {
        get { searchSession.searchGeneration }
        set { searchSession.searchGeneration = newValue }
    }
    var searchDebounce: Task<Void, Never>? {
        get { searchSession.searchDebounce }
        set { searchSession.searchDebounce = newValue }
    }
    var searchDerivedLocked: Bool? {
        get { searchSession.searchDerivedLocked }
        set { searchSession.searchDerivedLocked = newValue }
    }

    var analyticsPeriod: AnalyticsPeriod {
        get { reflectionScope.analyticsPeriod }
        set { reflectionScope.analyticsPeriod = newValue }
    }
    var analyticsVisibility: AnalyticsVisibility {
        get { reflectionScope.analyticsVisibility }
        set { reflectionScope.analyticsVisibility = newValue }
    }
    var insightsThemeCache: InsightsThemeCache {
        get { reflectionScope.insightsThemeCache }
        set { reflectionScope.insightsThemeCache = newValue }
    }
    var writingDaysCache: (key: [Double], days: Set<Date>)? {
        get { reflectionScope.writingDaysCache }
        set { reflectionScope.writingDaysCache = newValue }
    }
}
