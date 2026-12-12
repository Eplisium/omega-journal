import Foundation
import OmegaJournalCore

// MARK: - Autosave (view-model side of `SaveQueue`)

extension JournalViewModel {
    // MARK: Forwarders (historical names; tests and other tracks use them)

    /// The exact snapshot `saveDebounce` will persist. Flushing writes THIS —
    /// not whatever `editingEntry` happens to be by then — so switching,
    /// creating, trashing or reloading can never drop or misdirect an edit.
    var pendingSave: JournalEntry? {
        get { saveQueue.pending }
        set { saveQueue.pending = newValue }
    }
    var saveDebounce: Task<Void, Never>? {
        get { saveQueue.debounce }
        set { saveQueue.debounce = newValue }
    }
    /// How long `autoSave` waits for typing to pause before writing (test seam).
    var autosaveDelay: Duration {
        get { saveQueue.delay }
        set { saveQueue.delay = newValue }
    }
    /// Snapshots whose write failed, by entry id (`SaveQueue.unsavedSnapshots`).
    var unsavedSnapshots: [String: JournalEntry] {
        get { saveQueue.unsavedSnapshots }
        set { saveQueue.unsavedSnapshots = newValue }
    }
    /// Ids of entries with an unsaved snapshot (published, real changes only).
    var unsavedEntryIds: Set<String> { saveQueue.unsavedEntryIds }
    /// Failure reason per unsaved entry (fixed wording, never content).
    var unsavedReasons: [String: SaveFailureReason] {
        get { saveQueue.unsavedReasons }
        set { saveQueue.unsavedReasons = newValue }
    }
    /// Reason for the most recent failed snapshot write.
    var lastSaveFailure: SaveFailureReason? {
        get { saveQueue.lastSaveFailure }
        set { saveQueue.lastSaveFailure = newValue }
    }
    /// The failure toast is shown once per failure episode, not per retry.
    var saveFailureAnnounced: Bool {
        get { saveQueue.failureAnnounced }
        set { saveQueue.failureAnnounced = newValue }
    }
    /// Test seam: replaces the database write used for autosave snapshots and
    /// retries. Throwing simulates a failed write without corrupting a DB.
    var saveWriterOverride: ((JournalEntry) throws -> Void)? {
        get { saveQueue.writerOverride }
        set { saveQueue.writerOverride = newValue }
    }

    // MARK: Keystroke path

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
        saveQueue.queue(updated) { [weak self] in self?.landDebouncedSave() }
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
        guard let snapshot = saveQueue.persistPending() else { return false }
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

    func applyTagRewriteLocally(_ rewrite: SaveTagRewrite) {
        saveQueue.applyTagRewrite(rewrite)
        noteTagRewrite(rewrite)
    }

    /// `.failed(reason)` while anything is unsaved, else nil.
    var currentFailureState: SaveState? { saveQueue.currentFailureState }

    /// The single write path for autosave snapshots and retries.
    func writeEntrySnapshot(_ entry: JournalEntry) throws {
        try saveQueue.write(entry)
    }

    /// Writes one snapshot. Success clears any older failed snapshot of the
    /// same entry (this one supersedes it) and tells the other windows;
    /// failure keeps it.
    @discardableResult
    func attemptSnapshotWrite(_ snapshot: JournalEntry) -> Bool {
        saveQueue.attempt(snapshot)
    }

    static func saveFailureReason(for error: Error, db: DatabaseManager) -> SaveFailureReason {
        SaveQueue.failureReason(for: error, db: db)
    }

    /// Retries every failed snapshot onto the current stored row
    /// (`SaveQueue.retryAll`); a snapshot of an entry that is gone from
    /// storage and from every list is dropped.
    func retryUnsavedSnapshots() {
        saveQueue.retryAll(existsInLists: { entry(id: $0) != nil })
    }

    static func overlayEditorFields(of snapshot: JournalEntry, onto base: JournalEntry) -> JournalEntry {
        SaveQueue.overlayEditorFields(of: snapshot, onto: base)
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
}
