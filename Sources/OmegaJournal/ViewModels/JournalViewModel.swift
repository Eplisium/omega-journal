import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Journal View Model

@MainActor
@Observable
final class JournalViewModel {
    // Library
    var entries: [JournalEntry] = [] {
        didSet {
            entriesRevision &+= 1
            refreshLibraryCounts()
            noteLinkTitles(from: oldValue, to: entries)
        }
    }
    /// Bumped on every change to `entries`; a background search compares it
    /// before publishing so it never shows results for an older library.
    @ObservationIgnored var entriesRevision = 0
    /// Bumped by every search run; only the newest may publish.
    @ObservationIgnored var searchGeneration = 0
    /// Sidebar badge counts of active entries, computed once per change of
    /// `entries` (and at midnight) instead of filtering the whole library on
    /// every sidebar render; assigned only when a count changed, so an edit
    /// that moves no badge doesn't wake the sidebar.
    var libraryCounts = LibraryCounts()
    var trashedEntries: [JournalEntry] = []
    var archivedEntries: [JournalEntry] = [] {
        didSet { noteLinkTitles(from: oldValue, to: archivedEntries) }
    }
    var hiddenEntries: [JournalEntry] = [] {
        didSet { noteLinkTitles(from: oldValue, to: hiddenEntries) }
    }
    /// Bumped whenever an id, title or hidden flag in `entries`,
    /// `archivedEntries` or `hiddenEntries` changes, and on every lock-state
    /// change: the `[[link]]` title set keys on it (`W2EditReaderCache`)
    /// instead of hashing every entry on each reader render. Body edits
    /// don't move it. Each bump takes a fresh process-wide value, so two
    /// windows (different title sets) never share a generation in the
    /// shared render cache; 0 means "nothing loaded yet" (no titles).
    private(set) var linkTitlesGeneration = 0
    private static var linkTitlesCounter = 0
    var templates: [EntryTemplate] = []
    var allTags: [(tag: String, count: Int)] = []
    /// Search results are intentionally separate from the active-library snapshot so
    /// Calendar, sidebar counts, goals, and Insights never become search-dependent.
    var searchResults: [JournalEntry]?

    // Selection & editing
    var selectedEntryId: String?
    /// Every path that closes the editor (Done, trash, hide, bulk trash, a
    /// move out of scope, a restore) also leaves Zen and settles the save
    /// indicator here, so the next editor never opens straight into
    /// full-window Zen with a stale "Saved"/"Saving…" footer.
    var editingEntryId: String? {
        didSet {
            // The blank-draft marker belongs to one editor session only.
            if newDraftId != nil, newDraftId != editingEntryId { newDraftId = nil }
            if autoContextDraft != nil, autoContextDraft?.id != newDraftId { autoContextDraft = nil }
            guard editingEntryId == nil, oldValue != nil else { return }
            if isZenMode { isZenMode = false }
            let settled = currentFailureState ?? .idle
            if saveState != settled { saveState = settled }
        }
    }

    // Search & filtering
    var searchText: String = ""
    /// Persisted on every real change once `init` finishes (see
    /// `persistsViewState`); loading the saved value never writes it back.
    var sortOrder: SortOrder = .dateDesc {
        didSet {
            guard persistsViewState, sortOrder != oldValue else { return }
            db.setSetting(Self.sortOrderSettingKey, value: sortOrder.rawValue)
        }
    }
    /// Editor and reader font size in points, stored as an Int under
    /// `SettingKey.editorFontSize`. A stored, observed property (it used to
    /// read SQLite on every access and never notify), so a change re-renders
    /// every reader and editor showing it, in every window.
    var editorFontSize: Double = 15 {
        didSet {
            guard editorFontSize != oldValue, !adoptingSharedPreference else { return }
            db.setInt(SettingKey.editorFontSize, Int(editorFontSize))
            for peer in peerModels { peer.adoptEditorFontSize(editorFontSize) }
        }
    }
    /// Set while a loaded or peer value is applied: it is already stored.
    @ObservationIgnored var adoptingSharedPreference = false
    var filter: EntryFilter = .empty {
        didSet {
            guard persistsViewState, filter != oldValue else { return }
            if let data = try? JSONEncoder().encode(filter), let text = String(data: data, encoding: .utf8) {
                db.setSetting(Self.filterSettingKey, value: text)
            }
        }
    }
    /// Named search + tag/mood filter combinations (stored as JSON in settings).
    var savedSearches: [SavedSearch] = []
    /// Notebooks. `activeJournalId == nil` means "All journals".
    var journals: [Journal] = []
    var activeJournalId: String?
    var tagColors: [String: String] = [:]
    var smartFolders: [SmartFolder] = []
    var smartFolderCounts: [String: Int] = [:]
    var recentSearches: [String] = []
    var journalCounts: [String: Int] = [:]
    var tagTree: [TagNode] = []
    /// Set when part of the journal could not be read (fixed wording, never
    /// raw SQLite text); a list that failed to load is then kept as it was
    /// instead of being shown empty. Cleared by the next complete `reload()`.
    /// Shown by `DataErrorBanner`; Retry calls `retryReading()`.
    var readError: String?
    /// The notebook the lists were last loaded for: a failed reload keeps the
    /// previous lists only when they belong to the same notebook.
    @ObservationIgnored var loadedJournalId: String??
    /// The hidden-lock state each lock-dependent product was last derived
    /// under (nil = never). `sessionDidChange` re-derives only when one of
    /// them differs from the current state: a lock that flips and flips back
    /// before the notification arrives changes nothing on screen.
    @ObservationIgnored var tagCountsDerivedLocked: Bool?
    @ObservationIgnored var organizationDerivedLocked: Bool?
    @ObservationIgnored var searchDerivedLocked: Bool?
    #if DEBUG
    /// Test seam for `isSessionUnlocked` (nil = follow BiometricAuth.shared).
    /// Like the real session, a change is only applied by `sessionDidChange()`
    /// (or any refresh); tests call it where the notification would arrive.
    @ObservationIgnored var sessionUnlockedOverride: Bool?
    #endif

    // Reflection scope
    var analyticsPeriod: AnalyticsPeriod = .thirtyDays
    var analyticsVisibility: AnalyticsVisibility = .visibleOnly
    /// Recent Insights theme results (see `InsightsThemeCache`). Written from
    /// a view task, never read by a view body, so it stays untracked.
    @ObservationIgnored var insightsThemeCache = InsightsThemeCache()

    // UI state
    var editorMode: EditorMode = .write
    var isZenMode = false
    var showCommandPalette = false
    var toast: Toast?

    /// Set of entry ids selected for bulk actions (multi-select mode in the list).
    var bulkSelection: Set<String> = []
    var isBulkSelecting = false

    let db: DatabaseManager
    @ObservationIgnored var searchDebounce: Task<Void, Never>?
    @ObservationIgnored var saveDebounce: Task<Void, Never>?
    /// The exact snapshot `saveDebounce` will persist. Flushing writes THIS —
    /// not whatever `editingEntry` happens to be by then — so switching,
    /// creating, trashing or reloading can never drop or misdirect an edit.
    @ObservationIgnored var pendingSave: JournalEntry?
    /// Editor save indicator: `.pending` while a debounced autosave is queued,
    /// `.failed(reason)` while any snapshot in `unsavedSnapshots` is unsaved.
    typealias SaveState = SaveStatus
    var saveState: SaveState = .idle
    /// Snapshots whose write failed, by entry id. They are never dropped on
    /// failure: each flush, the next edit, and the explicit Retry action try
    /// them again, and `reload()` re-applies them so stale storage cannot
    /// replace text the user typed.
    @ObservationIgnored var unsavedSnapshots: [String: JournalEntry] = [:] {
        didSet {
            // Publish only real changes: every successful write clears its id,
            // which must not wake every observer on each keystroke save.
            let ids = Set(unsavedSnapshots.keys)
            if ids != unsavedEntryIds { unsavedEntryIds = ids }
            let reasons = unsavedReasons.filter { ids.contains($0.key) }
            if reasons != unsavedReasons { unsavedReasons = reasons }
        }
    }
    /// Ids of entries with an unsaved snapshot. Published so views outside the
    /// editor (reader banner, list rows, sidebar) keep showing the failure
    /// after the editor closes and the toast is gone.
    private(set) var unsavedEntryIds: Set<String> = []
    /// Failure reason per unsaved entry (fixed wording, never content).
    var unsavedReasons: [String: SaveFailureReason] = [:]
    /// Last tag rename/delete, applied to unsaved snapshots and published so an
    /// open editor rewrites its own tag list the same way.
    private(set) var lastTagRewrite: SaveTagRewrite?
    /// Bumped on every tag rewrite (even a repeat of the same one) so an open
    /// editor reacts to each rewrite, as it did to every `$lastTagRewrite` emit.
    private(set) var tagRewriteGeneration = 0
    /// Reason for the most recent failed snapshot write.
    var lastSaveFailure: SaveFailureReason?
    /// The failure toast is shown once per failure episode, not per retry.
    @ObservationIgnored var saveFailureAnnounced = false
    /// Test seam: replaces the database write used for autosave snapshots and
    /// retries. Throwing simulates a failed write without corrupting a DB.
    @ObservationIgnored var saveWriterOverride: ((JournalEntry) throws -> Void)?
    /// How long `autoSave` waits for typing to pause before writing. Test
    /// seam: suites that wait for the write can shorten it; the app always
    /// uses the default.
    @ObservationIgnored var autosaveDelay: Duration = .milliseconds(700)
    /// Spotlight title index this model feeds (test seam; the app's one indexer).
    @ObservationIgnored var spotlight: SpotlightIndexer = .shared
    /// Edit ▸ Undo for library actions (`W2EditLibraryUndo`): the window's
    /// manager once the shell attaches it, otherwise this one.
    @ObservationIgnored let ownUndoManager: UndoManager = JournalViewModel.makeOwnUndoManager()
    @ObservationIgnored weak var attachedUndoManager: UndoManager?
    /// The registry this model's window registered with (peers: other
    /// windows on the same database, see `JournalViewModel+Peers`).
    @ObservationIgnored weak var windowRegistry: W2ShellWindowRegistry?
    /// A peer reload is queued (`scheduleReloadOfPeers`).
    @ObservationIgnored var peerReloadScheduled = false
    /// Library undo levels (`levelsOfUndo` of the model's own undo manager).
    static let maxUndoDepth = 50
    /// False until `init` finishes, so loading saved view state never
    /// re-persists it (the Combine sinks this replaces used `dropFirst`).
    @ObservationIgnored var persistsViewState = false
    /// The blank entry the open editor session created (⌘N, a Calendar day),
    /// until it is given any content. Only this draft may be discarded
    /// outright; any other entry that ends up empty goes to Trash instead.
    @ObservationIgnored var newDraftId: String? {
        didSet { if newDraftId == nil { autoContextDraft = nil } }
    }
    /// The automatic context (place / weather / events) the editor added to
    /// the new draft by itself, as the full body it produced. A draft holding
    /// only that is still discarded on Done (`isDiscardableDraftContent`).
    @ObservationIgnored var autoContextDraft: (id: String, body: String)?
    /// Distinct writing days, cached against a cheap fingerprint so keystroke-driven
    /// `entries` updates don't redo calendar math (see `writingDays`).
    @ObservationIgnored var writingDaysCache: (key: [Double], days: Set<Date>)?

    enum EditorMode: String, CaseIterable, Identifiable {
        case write = "Write"
        case split = "Split"
        case preview = "Preview"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .write: "pencil"
            case .split: "rectangle.split.2x1"
            case .preview: "eye"
            }
        }
    }

    /// A transient banner message shown at the top of the detail pane.
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        var actionLabel: String?
        var isError = false

        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    /// `database` is a test seam: suites that must not share rows with the
    /// singleton (parallel suites assert an empty library) pass a private one.
    init(database: DatabaseManager = .shared) {
        db = database
        // Surface database write failures that used to be swallowed. The
        // reporter is installed before reload() so launch-time failures
        // (migration, reconciliation) still reach the user.
        db.onError = { [weak self] message in
            self?.showToast(message, isError: true)
        }
        loadPersistedViewState()
        loadOrganizationState()
        reload()
        loadTemplates()
        persistsViewState = true
        // Lock/unlock changes which tags may appear in the sidebar and what a
        // hidden entry may match on, so re-derive tag counts and re-run the
        // active search whenever the biometric session really changes
        // (delivered asynchronously on the main queue, after the change).
        // This covers every lock path (idle relock, App Lock, resign-active)
        // without every mutation site needing to remember to do it.
        BiometricAuth.shared.observeSessionChanges(owner: self) { [weak self] in
            self?.sessionDidChange()
        }
    }

    /// Delivered after every real lock-state change (to every live view
    /// model). Skipped when everything on screen was already derived under
    /// the current lock state, so a burst of changes costs one refresh.
    func sessionDidChange() {
        bumpLinkTitlesGeneration()
        let locked = hiddenLocked
        guard tagCountsDerivedLocked != locked
                || organizationDerivedLocked != locked
                || searchDerivedLocked != locked else { return }
        refreshTagCounts()
        refreshQuery()
    }

    /// Bumps `linkTitlesGeneration` when a list's ids, titles or hidden
    /// flags changed (a body-only edit leaves it alone).
    private func noteLinkTitles(from old: [JournalEntry], to new: [JournalEntry]) {
        let same = old.count == new.count && zip(old, new).allSatisfy {
            $0.id == $1.id && $0.title == $1.title && $0.isHidden == $1.isHidden
        }
        if !same { bumpLinkTitlesGeneration() }
    }

    private func bumpLinkTitlesGeneration() {
        Self.linkTitlesCounter &+= 1
        linkTitlesGeneration = Self.linkTitlesCounter
    }

    // MARK: - Persisted view state

    static let sortOrderSettingKey = "ui_sortOrder"
    static let filterSettingKey = "ui_entryFilter"

    func loadPersistedViewState() {
        if let order = SortOrder(rawValue: db.getSetting(Self.sortOrderSettingKey)) {
            sortOrder = order
        }
        let raw = db.getSetting(Self.filterSettingKey)
        if !raw.isEmpty, let data = raw.data(using: .utf8),
           let saved = try? JSONDecoder().decode(EntryFilter.self, from: data) {
            filter = saved
        }
        savedSearches = SavedSearchStore.decode(db.getSetting(SavedSearchStore.settingKey))
        adoptEditorFontSize(Double(db.getSetting(SettingKey.editorFontSize, defaultValue: "15")) ?? 15)
    }

    // MARK: - Loading

    func reload() {
        // A queued autosave must land before rows are re-read, or the reload
        // would replace the edit in memory with stale storage. Only the
        // pending snapshot is written, never other in-memory state.
        persistPendingSnapshot()
        let read = db.trackingReads { reloadLists() }
        noteReadOutcome(failed: read.failed, complete: true)
    }

    /// `reload()` minus the pending-save flush and the read-error outcome.
    private func reloadLists() {
        // One shared attachments/tags scan for all scopes plus the single
        // tagsWithCounts query below.
        let fetched = db.fetchScopesChecked([
            (.active, sortOrder),
            (.trashed, .dateDesc),
            (.archived, sortOrder),
        ], journalId: activeJournalId)
        // A scope that could not be read keeps what is on screen (same
        // notebook only) rather than turning into an empty journal.
        let sameNotebook = loadedJournalId == .some(activeJournalId)
        func pick(_ scope: DatabaseManager.EntryScope, _ current: [JournalEntry]) -> [JournalEntry] {
            if fetched.failed.contains(scope), sameNotebook, !current.isEmpty { return current }
            return fetched.entries[scope] ?? []
        }
        entries = pick(.active, entries)
        trashedEntries = pick(.trashed, trashedEntries)
        archivedEntries = pick(.archived, archivedEntries)
        if fetched.failed.isEmpty { loadedJournalId = .some(activeJournalId) }
        // `.hidden` is exactly the hidden rows of active + archived (neither
        // includes the trash), so it is derived instead of fetched and
        // decrypted a second time.
        hiddenEntries = Self.hiddenScope(active: entries, archived: archivedEntries)
        reapplyUnsavedSnapshots()
        // While the biometric session is locked, hidden entries must not
        // advertise their tags in the sidebar/filter chips.
        tagCountsDerivedLocked = hiddenLocked
        allTags = db.tagsWithCounts(includeHidden: isSessionUnlocked, journalId: activeJournalId)
        refreshOrganization()
        GoalManager.shared.loadGoals()
        refreshQuery()
        dropDanglingSelectionAndEditor()
    }

    static let readErrorMessage =
        "Part of your journal couldn’t be read just now. Nothing was deleted — try again in a moment."

    /// Shows or clears `readError` after a refresh. Only a complete reload
    /// can clear it; a targeted refresh can only raise it.
    func noteReadOutcome(failed: Bool, complete: Bool) {
        if failed {
            if readError == nil {
                OmegaLog.viewModel.error("Showing the read-error banner after a failed refresh")
            }
            readError = Self.readErrorMessage
        } else if complete {
            readError = nil
        }
    }

    /// The banner's Retry: reads everything again.
    func retryReading() {
        reload()
    }

    /// The reloaded scope may no longer contain the selected or edited entry
    /// (moved to another notebook, a restored backup without it, a notebook
    /// switch). Drop those ids so the editor closes for good instead of
    /// popping back open once the entry is in scope again. The pending
    /// autosave was already persisted at the top of `reload()`.
    func dropDanglingSelectionAndEditor() {
        if let selected = selectedEntryId, entry(id: selected) == nil { selectedEntryId = nil }
        if let editing = editingEntryId, entry(id: editing) == nil { editingEntryId = nil }
    }

    func loadTemplates() {
        templates = db.templates()
    }

    /// Sidebar tag counts, excluding hidden entries' tags while the biometric
    /// session is locked. Every mutation path refreshes counts through this so
    /// the privacy rule holds regardless of where the refresh happens.
    func refreshTagCounts() {
        tagCountsDerivedLocked = hiddenLocked
        let counted = db.tagsWithCounts(includeHidden: isSessionUnlocked, journalId: activeJournalId)
        // Tuples aren't Equatable; an unchanged result must not wake the sidebar.
        if !counted.elementsEqual(allTags, by: { $0.tag == $1.tag && $0.count == $1.count }) { allTags = counted }
        refreshOrganization()
    }

    /// Re-runs the search box query over the active list.
    ///
    /// Every search surface uses the same grammar (`SearchQuery`: all words,
    /// `"exact phrase"`, `-exclusion`, operators), matched over the decrypted
    /// in-memory library. FTS5 (titles and tags only — bodies never reach the
    /// on-disk index) just ranks the matches: its hits come first, the rest
    /// keep list order. Locked hidden entries match on title only.
    ///
    /// Synchronous (callers and tests read `searchResults` right after); the
    /// typing path, `searchTextChanged`, runs the same match off the main
    /// actor instead. Supersedes any search still running in the background.
    func refreshQuery() {
        searchGeneration &+= 1
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            searchDerivedLocked = hiddenLocked
            searchResults = nil
            return
        }
        let parsed = SearchQuery.parse(q)
        let matched = Self.indexedMatches(PreparedSearchQuery(parsed), in: entries, hiddenLocked: hiddenLocked)
        publishSearch(matched, parsed: parsed)
    }

    /// FTS ranking on top of the in-memory matches (ids only — nothing is
    /// decrypted for ranking).
    private func publishSearch(_ matched: [JournalEntry], parsed: SearchQuery) {
        searchDerivedLocked = hiddenLocked
        let ftsText = parsed.terms.joined(separator: " ")
        guard !ftsText.isEmpty else {
            searchResults = matched
            return
        }
        let ranked = db.ftsRankedIds(ftsText, scope: .active, journalId: activeJournalId)
        searchResults = Self.rankedFirst(matched, rankedIds: ranked)
    }

    /// The query matched over `pool` with prepared terms and per-body cached
    /// search eligibility. Same answer as `SearchQuery.matches` per entry
    /// (see `IndexSearchText`). Pure; safe off the main actor. With
    /// `stopsWhenCancelled` it returns early (a partial list the caller must
    /// discard) once the surrounding task is cancelled.
    nonisolated static func indexedMatches(_ prepared: PreparedSearchQuery, in pool: [JournalEntry],
                                           hiddenLocked: Bool, stopsWhenCancelled: Bool = false) -> [JournalEntry] {
        guard !prepared.isEmpty else { return pool }
        var out: [JournalEntry] = []
        for (i, entry) in pool.enumerated() {
            if stopsWhenCancelled, i & 255 == 255, Task.isCancelled { break }
            if prepared.matches(entry.indexedSearchRecord, hiddenLocked: hiddenLocked) { out.append(entry) }
        }
        return out
    }

    /// Background half of the typing path: matches an immutable snapshot of
    /// the library off the main actor, then publishes on the main actor only
    /// if nothing changed meanwhile (same query, same library revision, no
    /// newer search). If the library changed, it falls back to the
    /// synchronous `refreshQuery()` so results are never stale.
    func refreshQueryInBackground() async {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            refreshQuery()
            return
        }
        searchGeneration &+= 1
        let generation = searchGeneration
        let revision = entriesRevision
        let pool = entries
        let locked = hiddenLocked
        let parsed = SearchQuery.parse(q)
        let matched = await Self.matchOffMain(PreparedSearchQuery(parsed), in: pool, hiddenLocked: locked)
        guard !Task.isCancelled, generation == searchGeneration,
              q == searchText.trimmingCharacters(in: .whitespaces) else { return }
        guard revision == entriesRevision, locked == hiddenLocked else {
            refreshQuery()
            return
        }
        publishSearch(matched, parsed: parsed)
    }

    @concurrent
    nonisolated static func matchOffMain(_ prepared: PreparedSearchQuery, in pool: [JournalEntry],
                                         hiddenLocked: Bool) async -> [JournalEntry] {
        indexedMatches(prepared, in: pool, hiddenLocked: hiddenLocked, stopsWhenCancelled: true)
    }

    /// `matches` with the ids in `rankedIds` moved to the front, in that order;
    /// the rest keep their order. Ids that aren't in `matches` are ignored, so
    /// ranking can never add a result.
    nonisolated static func rankedFirst(_ matches: [JournalEntry], rankedIds: [String]) -> [JournalEntry] {
        guard !rankedIds.isEmpty else { return matches }
        let byId = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var out: [JournalEntry] = []
        out.reserveCapacity(matches.count)
        for id in rankedIds { if let e = byId[id], seen.insert(id).inserted { out.append(e) } }
        for e in matches where seen.insert(e.id).inserted { out.append(e) }
        return out
    }

    /// Search grammar over already-decrypted entries (see `SearchQuery`).
    /// Locked hidden entries match on title only.
    static func searchMatches(_ source: [JournalEntry], query: String, unlocked: Bool) -> [JournalEntry] {
        let parsed = SearchQuery.parse(query)
        guard !parsed.isEmpty else { return source }
        return OJSignpost.interval("search") {
            source.filter { parsed.matches($0.searchRecord, hiddenLocked: !unlocked) }
        }
    }

    /// Applies the current query to a non-active storage collection (Archive,
    /// Hidden, Trash) with the same grammar as the journal list, so their
    /// search field never lies. Locked hidden entries match titles only.
    func entriesMatchingCurrentSearch(in source: [JournalEntry]) -> [JournalEntry] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return source }
        let parsed = SearchQuery.parse(query)
        guard !parsed.isEmpty else { return source }
        return operatorMatches(parsed, in: source)
    }

    /// Debounced search — called on every keystroke. After 250 ms of quiet
    /// the query is matched off the main actor (`refreshQueryInBackground`);
    /// a newer keystroke cancels both the wait and the running match.
    func searchTextChanged() {
        searchDebounce?.cancel()
        searchDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            await self.refreshQueryInBackground()
            guard !Task.isCancelled else { return }
            let q = self.searchText
            if q.count >= 3 { self.recordRecentSearch(q) }
        }
    }

    /// Replaces the entry in `collection` and returns the previous value.
    @discardableResult
    func replaceEntry(_ entry: JournalEntry, in collection: inout [JournalEntry]) -> JournalEntry? {
        guard let idx = collection.firstIndex(where: { $0.id == entry.id }) else { return nil }
        let old = collection[idx]
        collection[idx] = entry
        return old
    }

    /// Whether replacing `old` with `new` can change its position under the
    /// current sort order. Typing changes body/updatedAt on every keystroke, so
    /// re-sorting unconditionally made each keystroke O(n log n).
    func sortKeyChanged(from old: JournalEntry, to new: JournalEntry) -> Bool {
        if old.isPinned != new.isPinned { return true }
        switch sortOrder {
        case .dateDesc, .dateAsc: return old.createdAt != new.createdAt
        case .updatedDesc: return old.updatedAt != new.updatedAt
        case .titleAsc, .titleDesc: return old.title != new.title
        case .wordsDesc: return old.wordCount != new.wordCount
        case .moodDesc: return old.mood != new.mood || old.createdAt != new.createdAt
        }
    }

    /// Targeted update — refresh a single entry in every lifecycle collection
    /// that can display it, without paying for a full SQLite reload.
    ///
    /// A collection is only written when its copy really differs: every
    /// write to a tracked array wakes every view that reads it (list,
    /// sidebar, the window's widget fingerprint), so an unchanged copy must
    /// not be re-assigned.
    func updateEntry(_ entry: JournalEntry, refreshSearch: Bool = true) {
        // A draft that has had content at any point is no longer discardable.
        if entry.id == newDraftId, !isDiscardableDraftContent(entry) { newDraftId = nil }
        if let idx = entries.firstIndex(where: { $0.id == entry.id }), entries[idx] != entry {
            let old = entries[idx]
            entries[idx] = entry
            if sortKeyChanged(from: old, to: entry) { sort(&entries) }
        }
        if let idx = archivedEntries.firstIndex(where: { $0.id == entry.id }), archivedEntries[idx] != entry {
            let old = archivedEntries[idx]
            archivedEntries[idx] = entry
            if sortKeyChanged(from: old, to: entry) { sort(&archivedEntries) }
        }
        if let idx = trashedEntries.firstIndex(where: { $0.id == entry.id }), trashedEntries[idx] != entry {
            trashedEntries[idx] = entry
        }
        if let idx = hiddenEntries.firstIndex(where: { $0.id == entry.id }), hiddenEntries[idx] != entry {
            hiddenEntries[idx] = entry
        }
        if var results = searchResults, let idx = results.firstIndex(where: { $0.id == entry.id }),
           results[idx] != entry {
            let old = results[idx]
            results[idx] = entry
            if sortKeyChanged(from: old, to: entry) { sort(&results) }
            searchResults = results
        }
        if refreshSearch, searchResults != nil { refreshQuery() }
    }

    /// The copy of `id` the lists hold (no pending-edit overlay).
    func storedListEntry(id: String) -> JournalEntry? {
        entries.first { $0.id == id }
            ?? archivedEntries.first { $0.id == id }
            ?? trashedEntries.first { $0.id == id }
            ?? hiddenEntries.first { $0.id == id }
    }

    /// Re-sorts every collection `reload()` fetches with `sortOrder` (active
    /// and Archive) plus search results, so in-place and reloaded orders agree.
    func sortInPlace() {
        sort(&entries)
        sort(&archivedEntries)
        if var results = searchResults {
            sort(&results)
            searchResults = results
        }
    }

    func sort(_ collection: inout [JournalEntry]) {
        Self.sort(&collection, by: sortOrder)
    }

    /// The Hidden list: hidden entries of the active and archived scopes,
    /// in the `.hidden` fetch order (pinned first, newest first).
    static func hiddenScope(active: [JournalEntry], archived: [JournalEntry]) -> [JournalEntry] {
        var hidden = (active + archived).filter(\.isHidden)
        hidden.sort { storagePrecedes($0, $1, by: .dateDesc) }
        return hidden
    }

    /// Sorts with an explicit order (Trash and Hidden always use `.dateDesc`),
    /// exactly as a fresh fetch orders the rows (`storagePrecedes`).
    static func sort(_ collection: inout [JournalEntry], by order: SortOrder) {
        collection.sort { storagePrecedes($0, $1, by: order) }
    }

    /// The list order everywhere: the database's list order (`DatabaseManager.orderClause`), re-created
    /// in memory: pinned first, then `order` with SQLite's NOCASE title
    /// collation, then id. A row inserted with this lands exactly where a
    /// fresh fetch would put it.
    static func storagePrecedes(_ a: JournalEntry, _ b: JournalEntry, by order: SortOrder) -> Bool {
        if a.isPinned != b.isPinned { return a.isPinned }
        func byId() -> Bool { a.id.utf8.lexicographicallyPrecedes(b.id.utf8) }
        switch order {
        case .dateDesc: return a.createdAt != b.createdAt ? a.createdAt > b.createdAt : byId()
        case .dateAsc: return a.createdAt != b.createdAt ? a.createdAt < b.createdAt : byId()
        case .updatedDesc: return a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : byId()
        case .titleAsc, .titleDesc:
            let c = sqliteNoCaseCompare(a.title, b.title)
            if c == 0 { return byId() }
            return order == .titleAsc ? c < 0 : c > 0
        case .wordsDesc: return a.wordCount != b.wordCount ? a.wordCount > b.wordCount : byId()
        case .moodDesc:
            if a.mood != b.mood { return a.mood.rawValue > b.mood.rawValue }
            return a.createdAt != b.createdAt ? a.createdAt > b.createdAt : byId()
        }
    }

    /// SQLite's built-in NOCASE collation: UTF-8 bytes compared with only
    /// ASCII A–Z folded; a shorter prefix sorts first.
    static func sqliteNoCaseCompare(_ a: String, _ b: String) -> Int {
        func fold(_ c: UInt8) -> UInt8 { (c >= 0x41 && c <= 0x5A) ? c | 0x20 : c }
        var ia = a.utf8.makeIterator()
        var ib = b.utf8.makeIterator()
        while true {
            switch (ia.next(), ib.next()) {
            case (nil, nil): return 0
            case (nil, _): return -1
            case (_, nil): return 1
            case let (x?, y?):
                let fx = fold(x), fy = fold(y)
                if fx != fy { return fx < fy ? -1 : 1 }
            }
        }
    }

    /// Inserts `entry` where a fresh fetch would put it, leaving every other
    /// row in place (no full re-sort).
    static func insert(_ entry: JournalEntry, into collection: inout [JournalEntry], by order: SortOrder) {
        let index = collection.firstIndex { storagePrecedes(entry, $0, by: order) } ?? collection.endIndex
        collection.insert(entry, at: index)
    }

    /// Puts a just-created entry where a reload would show it, without
    /// re-sorting the lists (peers were told by the write itself).
    private func insertCreated(_ entry: JournalEntry) {
        Self.insert(entry, into: &entries, by: sortOrder)
        if entry.isHidden { Self.insert(entry, into: &hiddenEntries, by: .dateDesc) }
        if searchResults != nil { refreshQuery() }
    }

    func setSortOrder(_ order: SortOrder) {
        sortOrder = order
        sortInPlace()
    }

    // MARK: - Creating entries

    @discardableResult
    func createEntry(title: String = "", body: String = "", tags: [String] = [], mood: Mood = .neutral,
                     journalId: String? = nil, isHidden: Bool = false) -> JournalEntry {
        flushPendingSave()
        // A new editor opening over an untouched blank draft discards it.
        discardUntouchedDraft()
        var entry = JournalEntry.new()
        entry.journalId = journalId ?? newEntryJournalId
        entry.title = title
        entry.body = body
        entry.tags = OmegaCore.normalizeTags(tags)
        entry.mood = mood
        entry.isHidden = isHidden
        _ = attemptSnapshotWrite(entry)
        updateSaveStateAfterWrite()
        insertCreated(entry)
        selectedEntryId = entry.id
        editingEntryId = entry.id
        if Self.isBlank(entry) { newDraftId = entry.id }
        refreshTagCounts()
        return entry
    }

    func createEntryFromPrompt() {
        let prompt = PromptGenerator.today()
        let entry = createEntry(title: prompt, body: "", tags: ["prompt"])
        if !hasUnsavedChanges(entryId: entry.id) { showToast("New entry from today's prompt") }
    }

    func createEntry(from template: EntryTemplate) {
        let filled = TemplateExpander.instantiate(
            name: template.name, body: template.body, tags: template.tags,
            context: TemplateContext(date: Date(), prompt: PromptGenerator.today(), moodLabel: Mood.neutral.label))
        let entry = createEntry(title: filled.title, body: filled.body, tags: filled.tags)
        if !hasUnsavedChanges(entryId: entry.id) { showToast("Started “\(template.name)”") }
    }

    /// Creates an entry back-dated to a specific day — used by the calendar view.
    func createEntry(on date: Date) {
        flushPendingSave()
        discardUntouchedDraft()
        var entry = JournalEntry.new()
        entry.journalId = newEntryJournalId
        // Keep the current time-of-day but move to the requested calendar day.
        let cal = Calendar.current
        let time = cal.dateComponents([.hour, .minute, .second], from: Date())
        entry.createdAt = cal.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: time.second ?? 0, of: date) ?? date
        entry.updatedAt = entry.createdAt
        _ = attemptSnapshotWrite(entry)
        updateSaveStateAfterWrite()
        insertCreated(entry)
        selectedEntryId = entry.id
        editingEntryId = entry.id
        newDraftId = entry.id
        refreshTagCounts()
    }

    /// Duplicates an entry as a fresh draft.
    @discardableResult
    func duplicate(_ entry: JournalEntry) -> Task<JournalEntry?, Never> {
        Task {
            guard await revealIfNeeded(entry) else { return nil }
            // A copy of a private entry must stay private and in its notebook.
            let copy = createEntry(title: entry.title.isEmpty ? "" : "\(entry.title) (copy)", body: entry.body,
                                   tags: entry.tags, journalId: entry.journalId, isHidden: entry.isHidden)
            if !hasUnsavedChanges(entryId: copy.id) { showToast("Duplicated entry") }
            return copy
        }
    }

    func copyAsMarkdown(_ entry: JournalEntry) {
        Task {
            guard await revealIfNeeded(entry) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("# \(entry.displayTitle)\n\n\(entry.body)", forType: .string)
            showToast("Copied as Markdown")
        }
    }

    /// Prompts for biometrics when a hidden entry's content would otherwise leak.
    @discardableResult
    func revealIfNeeded(_ entry: JournalEntry) async -> Bool {
        if entry.isHidden && !isSessionUnlocked {
            return await BiometricAuth.shared.authenticate()
        }
        return true
    }

    /// Re-masks every hidden entry. Safe to call from a walk-by — no auth required.
    /// Also fires from the idle-relock timer in BiometricAuth.
    func lockHiddenEntries() {
        guard isSessionUnlocked else { return }
        flushPendingSave()
        if let editing = editingEntry, editing.isHidden {
            stopEditing()
        }
        BiometricAuth.shared.lock()
        showToast("Hidden entries locked")
        // Tag counts must re-derive immediately: the locked sidebar must not
        // advertise tags used on hidden entries (privacy rule in AGENTS.md).
        refreshTagCounts()
        // Search results were computed unlocked; a locked hidden entry may now
        // match on its title only, so re-run the query before anything renders.
        refreshQuery()
    }

    // MARK: - Selection & editing

    func select(_ entry: JournalEntry) { selectedEntryId = entry.id }

    func startEditing(_ entry: JournalEntry) {
        flushPendingSave()
        selectedEntryId = entry.id
        // Another window already edits this entry: bring that editor forward
        // instead of opening a second one (two editors on one entry would be
        // last-writer-wins).
        if editingEntryId != entry.id, let peer = peerEditing(entry.id),
           windowRegistry?.bringForward(peer) == true {
            return
        }
        if entry.isHidden && !isSessionUnlocked {
            Task {
                guard await BiometricAuth.shared.authenticate() else { return }
                openEditor(on: entry.id)
            }
            return
        }
        openEditor(on: entry.id)
    }

    /// Points the editor at `id`. An untouched blank draft it replaces is
    /// discarded first (it would otherwise linger as an empty "Untitled").
    private func openEditor(on id: String) {
        if editingEntryId != id {
            flushPendingSave()
            if discardUntouchedDraft() {
                refreshTagCounts()
                GoalManager.shared.loadGoals()
            }
        }
        editingEntryId = id
    }

    func stopEditing() {
        // Fold any pending debounced autosave into the database BEFORE the
        // editor tears down. EditorView's onDisappear flush can't do this —
        // editingEntryId is already nil by the time it runs, so that flush used
        // to be a no-op and the final keystrokes depended entirely on the
        // debounce Task surviving a fast "type → Done → quit".
        flushPendingSave()
        if !discardUntouchedDraft(), let e = editingEntry, !e.isTrashed,
           unsavedSnapshots[e.id] == nil, hasNoContent(e) {
            // An existing entry the user emptied is never destroyed on Done:
            // it goes to Trash (recoverable, with Undo) like any other delete.
            deleteEntry(e, toast: "Empty entry moved to Trash")
        }
        editingEntryId = nil
        // A failed save stays visible (and retryable) after the editor closes.
        saveState = currentFailureState ?? .idle
        isZenMode = false
        refreshTagCounts()
        GoalManager.shared.loadGoals()
    }

    // MARK: Blank drafts

    /// No text, tags, mood or attachment on the in-memory copy. Cheap enough
    /// for every keystroke (no storage access).
    static func isBlank(_ entry: JournalEntry) -> Bool {
        entry.title.isEmpty && entry.body.isEmpty && entry.tags.isEmpty
            && entry.mood == .neutral   // JournalEntry.new()'s mood
            && entry.attachments.isEmpty
    }

    /// `isBlank`, plus no attachment in storage: not every collection copy is
    /// refreshed when a voice memo or file is attached (archived entries).
    func hasNoContent(_ entry: JournalEntry) -> Bool {
        Self.isBlank(entry) && db.fetchAttachments(entryId: entry.id).isEmpty
    }

    /// Blank, or holding nothing but the automatic context (place / weather
    /// / events) the editor added to this new draft by itself: the user
    /// typed, tagged and attached nothing.
    func isDiscardableDraftContent(_ entry: JournalEntry) -> Bool {
        if Self.isBlank(entry) { return true }
        guard let auto = autoContextDraft, auto.id == entry.id else { return false }
        return W2EditDraftRules.isAutoContextOnly(
            title: entry.title, body: entry.body, tags: entry.tags,
            moodIsDefault: entry.mood == .neutral, hasAttachments: !entry.attachments.isEmpty,
            autoContextBody: auto.body)
    }

    /// The editor added automatic context to the new draft `id`; its body is
    /// now exactly `body`. Until the user changes something else, Done still
    /// discards the draft like an untouched blank one.
    func noteAutomaticContext(onDraft id: String, body: String) {
        guard id == newDraftId else { return }
        autoContextDraft = (id, body)
    }

    /// The single discard rule: only a draft this editor session created
    /// blank, that never had user content and has nothing unsaved.
    func isUntouchedNewDraft(_ entry: JournalEntry) -> Bool {
        guard entry.id == newDraftId, unsavedSnapshots[entry.id] == nil,
              isDiscardableDraftContent(entry) else { return false }
        return db.fetchAttachments(entryId: entry.id).isEmpty
    }

    /// Permanently discards the open editor's draft if it is still untouched
    /// (Done, or another editor opening over it). Callers flush first.
    /// Returns whether it was discarded.
    @discardableResult
    func discardUntouchedDraft() -> Bool {
        guard let draft = editingEntry, isUntouchedNewDraft(draft) else { return false }
        guard db.hardDeleteEntry(id: draft.id) else { return false }
        entries.removeAll { $0.id == draft.id }
        searchResults?.removeAll { $0.id == draft.id }
        archivedEntries.removeAll { $0.id == draft.id }
        trashedEntries.removeAll { $0.id == draft.id }
        hiddenEntries.removeAll { $0.id == draft.id }
        if selectedEntryId == draft.id { selectedEntryId = nil }
        newDraftId = nil
        notifyPeers(changed: [draft.id])
        return true
    }

    /// The editor's keystroke path. It only queues the draft: nothing tracked
    /// changes per keystroke except the save indicator's first `.pending`.
    /// The lists, sidebar counts, search results and organization state are
    /// patched once, when the debounced write lands (`persistPendingSnapshot`
    /// + `refreshDerivedAfterSave`), so typing never re-renders the list,
    /// the sidebar or the window shell. Functions that resolve an entry by id
    /// (`entry(id:)`, `editingEntry`) already see the queued draft.
    func autoSave(_ entry: JournalEntry) {
        var updated = entry
        updated.updatedAt = Date()
        // A snapshot queued for a different entry is persisted now, never
        // silently replaced.
        if let queued = pendingSave, queued.id != updated.id { persistPendingSnapshot() }
        // A draft that has had content at any point is no longer discardable.
        if updated.id == newDraftId, !isDiscardableDraftContent(updated) { newDraftId = nil }
        // Keep a failure on screen while typing; the debounced write retries
        // and only a successful write turns it into "Saved". Guarded: older
        // toolchains notify on an equal-value set.
        if !saveState.isFailed, saveState != .pending { saveState = .pending }
        saveDebounce?.cancel()
        pendingSave = updated
        let delay = autosaveDelay
        saveDebounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            // Already on the main actor (the task inherits it).
            guard !Task.isCancelled, let self, self.pendingSave != nil else { return }
            self.landDebouncedSave()
        }
    }

    /// The debounce fired: write the draft, patch the lists once, and refresh
    /// only the derived state the edit can have changed.
    func landDebouncedSave() {
        guard let snapshot = pendingSave else { return }
        let before = storedListEntry(id: snapshot.id)
        flushPendingSave()
        if searchResults != nil { refreshQuery() }
        refreshDerivedAfterSave(before: before, after: storedListEntry(id: snapshot.id) ?? snapshot)
        GoalManager.shared.loadGoals()
    }

    /// Forces any pending debounced save to disk right away, then retries any
    /// snapshot whose earlier write failed. `pending` only becomes `saved` when
    /// nothing is left unsaved; otherwise the state is `.failed(reason)`.
    func flushPendingSave() {
        persistPendingSnapshot()
        retryUnsavedSnapshots()
        updateSaveStateAfterWrite()
    }

    /// Cancels the debounce and writes its queued snapshot, if any. Never
    /// writes other in-memory state, so it cannot clobber newer storage. A
    /// failed write moves the snapshot into `unsavedSnapshots` (never dropped).
    @discardableResult
    func persistPendingSnapshot() -> Bool {
        saveDebounce?.cancel()
        saveDebounce = nil
        guard let snapshot = pendingSave else { return false }
        pendingSave = nil
        attemptSnapshotWrite(snapshot)
        // The keystroke path left the lists alone; patch them once now, with
        // only the editor-owned fields so a list-side change (attachments)
        // made since the snapshot was taken is kept.
        if let current = storedListEntry(id: snapshot.id) {
            updateEntry(Self.overlayEditorFields(of: snapshot, onto: current), refreshSearch: false)
        }
        return true
    }

    /// Explicit Retry (editor footer): writes the queued snapshot and every
    /// failed one again. Returns whether everything is now saved.
    @discardableResult
    func retryFailedSaves() -> Bool {
        let hadFailures = !unsavedSnapshots.isEmpty
        flushPendingSave()
        let ok = unsavedSnapshots.isEmpty
        if ok && hadFailures { showToast("Saved") }
        if !ok, let reason = lastSaveFailure {
            // The once-per-failure toast already fired; an explicit Retry that
            // fails again still needs feedback.
            showToast("Still not saved — \(reason.message). Your text is kept.", isError: true)
        }
        return ok
    }

    // MARK: Save failure handling

    /// Number of entries whose latest text is not in storage.
    var unsavedEntryCount: Int { unsavedEntryIds.count }

    /// Whether `entryId` has text that failed to save (row/list badge seam).
    func hasUnsavedChanges(entryId: String) -> Bool { unsavedEntryIds.contains(entryId) }

    /// Why `entryId`'s last write failed, or nil when it is saved.
    func unsavedFailureReason(entryId: String) -> SaveFailureReason? {
        guard unsavedEntryIds.contains(entryId) else { return nil }
        return unsavedReasons[entryId] ?? lastSaveFailure ?? .writeFailed
    }

    /// Quit check: writes the queued snapshot and retries failed ones, then
    /// asks for confirmation only if something is still unsaved.
    func quitDecision() -> SaveQuitDecision {
        flushPendingSave()
        return SaveQuitDecision.decide(unsavedCount: unsavedEntryCount)
    }

    /// Applies a tag rename/delete to every snapshot still held in memory
    /// (queued or failed). Retries write the snapshot's tags, so without this
    /// a pending retry would bring the old tag back.
    func applyTagRewriteToUnsavedSnapshots(_ rewrite: SaveTagRewrite) {
        applyTagRewriteLocally(rewrite)
        // Other windows hold their own snapshots (and open editors) with the
        // old tag: rewrite them now, and reload them after the rename lands.
        for peer in peerModels { peer.applyTagRewriteLocally(rewrite) }
        scheduleReloadOfPeers()
    }

    private func applyTagRewriteLocally(_ rewrite: SaveTagRewrite) {
        if var queued = pendingSave {
            queued.tags = rewrite.apply(to: queued.tags)
            pendingSave = queued
        }
        for id in Array(unsavedSnapshots.keys) {
            guard let tags = unsavedSnapshots[id]?.tags else { continue }
            let rewritten = rewrite.apply(to: tags)
            if rewritten != tags { unsavedSnapshots[id]?.tags = rewritten }
        }
        lastTagRewrite = rewrite
        tagRewriteGeneration &+= 1
    }

    /// `.failed(reason)` while anything is unsaved, else nil.
    var currentFailureState: SaveState? {
        unsavedSnapshots.isEmpty ? nil : .failed(lastSaveFailure ?? .writeFailed)
    }

    /// The single write path for autosave snapshots and retries.
    func writeEntrySnapshot(_ entry: JournalEntry) throws {
        // The seam replaces only the raw write; the post-write check below
        // always runs, so an injected writer exercises the same rules.
        if let override = saveWriterOverride {
            try override(entry)
        } else {
            try OJSignpost.interval("save") { try db.saveEntryChecked(entry) }
        }
        // saveEntry keeps an undecryptable stored body (it refuses to replace
        // ciphertext it cannot read) yet commits the metadata — so the write
        // "succeeds" while the new text was not stored. Treat that as failed.
        if !entry.body.isEmpty, db.isEntryUnreadable(entry.id), db.existingBodyState(id: entry.id).unreadable {
            throw SQLiteError.message("stored text can't be decrypted")
        }
    }

    /// Writes one snapshot. Success clears any older failed snapshot of the
    /// same entry (this one supersedes it); failure keeps it.
    @discardableResult
    func attemptSnapshotWrite(_ snapshot: JournalEntry) -> Bool {
        do {
            try writeEntrySnapshot(snapshot)
            unsavedSnapshots[snapshot.id] = nil
            notifyPeers(changed: [snapshot.id])
            return true
        } catch {
            let reason = Self.saveFailureReason(for: error, db: db)
            unsavedSnapshots[snapshot.id] = snapshot
            unsavedReasons[snapshot.id] = reason
            lastSaveFailure = reason
            return false
        }
    }

    static func saveFailureReason(for error: Error, db: DatabaseManager) -> SaveFailureReason {
        if db.isReadOnly { return .readOnly }
        if error is JournalCrypto.KeyError { return .encryptionUnavailable }
        return SaveFailureReason.classify(error.localizedDescription)
    }

    /// Retries every failed snapshot. Only the editor-owned fields (title,
    /// body, mood, tags) are layered onto the CURRENT stored row, so pin /
    /// favorite / archive / hide / trash changes that landed after the failure
    /// are never reverted by an old snapshot. A snapshot whose entry no longer
    /// exists anywhere (purged) is dropped.
    func retryUnsavedSnapshots() {
        guard !unsavedSnapshots.isEmpty else { return }
        for id in unsavedSnapshots.keys.sorted() {
            guard let snapshot = unsavedSnapshots[id] else { continue }
            let merged: JournalEntry
            guard case .success(let stored) = db.fetchEntryChecked(id: id) else {
                // A failed read is not proof that the entry was deleted.
                continue
            }
            if let stored {
                merged = Self.overlayEditorFields(of: snapshot, onto: stored)
            } else if entry(id: id) != nil {
                merged = snapshot
            } else {
                unsavedSnapshots[id] = nil
                continue
            }
            attemptSnapshotWrite(merged)
        }
    }

    static func overlayEditorFields(of snapshot: JournalEntry, onto base: JournalEntry) -> JournalEntry {
        var merged = base
        merged.title = snapshot.title
        merged.body = snapshot.body
        merged.mood = snapshot.mood
        merged.tags = snapshot.tags
        merged.updatedAt = max(base.updatedAt, snapshot.updatedAt)
        return merged
    }

    /// After a reload from storage, put unsaved text back into the in-memory
    /// collections so the list, reader and a reopened editor still show it.
    func reapplyUnsavedSnapshots() {
        for (id, snapshot) in unsavedSnapshots {
            guard let current = entry(id: id) else { continue }
            updateEntry(Self.overlayEditorFields(of: snapshot, onto: current), refreshSearch: false)
        }
    }

    /// Settles the indicator after a write attempt: failed while anything is
    /// unsaved (toast once on entering failure), otherwise pending → saved.
    func updateSaveStateAfterWrite() {
        if let failed = currentFailureState {
            if !saveFailureAnnounced, let reason = failed.failureReason {
                saveFailureAnnounced = true
                showToast(SaveStatusPresentation.failureToast(reason), isError: true)
            }
            saveState = failed
        } else {
            saveFailureAnnounced = false
            if saveState == .pending || saveState.isFailed { saveState = .saved }
        }
    }

    /// Saves every capture queued by the menu-bar popover. The user's current
    /// edit session is flushed first and resumed afterwards.
    @discardableResult
    func drainQuickCaptureInbox() -> [JournalEntry] {
        let items = QuickCaptureInbox.drain()
        guard !items.isEmpty else { return [] }
        let resumeId = editingEntryId
        let resumeDraft = newDraftId
        let resumeZen = isZenMode
        flushPendingSave()
        // The open editor is resumed below, so the captures' createEntry must
        // not treat it as an abandoned blank draft and discard it.
        editingEntryId = nil
        var created: [JournalEntry] = []
        for item in items {
            guard let body = QuickCapture.normalized(item.body) else { continue }
            // One write, mood included (it used to be a second, unchecked save).
            let entry = createEntry(body: body, tags: item.tags.isEmpty ? [QuickCapture.tag] : item.tags,
                                    mood: item.mood)
            // createEntry opened an editor on the capture; close it without
            // touching the resumed entry's state.
            editingEntryId = nil
            created.append(entry)
        }
        saveState = currentFailureState ?? .idle
        refreshTagCounts()
        GoalManager.shared.loadGoals()
        if let resumeId, let previous = entry(id: resumeId), !previous.isTrashed {
            startEditing(previous)
            if resumeDraft == resumeId { newDraftId = resumeDraft }
            if resumeZen && editingEntryId == resumeId { isZenMode = true }
        } else if let last = created.last {
            selectedEntryId = last.id
        }
        if !created.isEmpty {
            showToast(created.count == 1 ? "Saved quick capture" : "Saved \(created.count) quick captures")
        }
        return created
    }

    /// Replaces an entry's body immediately (e.g. ticking a task in the reader).
    /// Flushes any pending autosave first so a stale snapshot can't overwrite it.
    func updateBody(_ body: String, for entry: JournalEntry) {
        flushBeforeImmediateMutation()
        guard var u = self.entry(id: entry.id) else { return }
        u.body = body
        u.updatedAt = Date()
        // Preserve the reader edit as a retryable snapshot if the write fails.
        attemptSnapshotWrite(u)
        updateSaveStateAfterWrite()
        updateEntry(u)
        refreshTagCounts()
    }

}
