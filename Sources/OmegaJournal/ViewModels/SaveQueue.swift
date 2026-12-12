import Foundation
import OmegaJournalCore

// MARK: - Save queue

/// The autosave state machine behind the editor: the one debounced snapshot
/// waiting to be written, the snapshots whose write failed, and the single
/// write path both go through.
///
/// Rules it owns (see AGENTS.md, "Autosave race rule"):
/// - `pending` is the exact snapshot the debounce will write. Persisting
///   writes THAT, never whatever the editor shows by then.
/// - A failed write keeps its snapshot in `unsavedSnapshots` (never dropped)
///   with a fixed-wording reason; only a later successful write clears it.
/// - Retries overlay only the editor-owned fields onto the stored row.
///
/// The view model keeps the list patching, the save indicator and the
/// toasts, and forwards its historical member names here
/// (`pendingSave`, `saveDebounce`, `autosaveDelay`, `unsavedSnapshots`, …).
@MainActor
@Observable
final class SaveQueue {
    /// The exact snapshot `debounce` will persist.
    @ObservationIgnored var pending: JournalEntry?
    /// The running debounce (`TestWait.pendingAutosave` watches it).
    @ObservationIgnored var debounce: Task<Void, Never>?
    /// How long `queue` waits for typing to pause before writing. Test seam:
    /// suites that wait for the write can shorten it; the app always uses
    /// the default.
    @ObservationIgnored var delay: Duration = .milliseconds(700)
    /// Snapshots whose write failed, by entry id. They are never dropped on
    /// failure: each flush, the next edit, and the explicit Retry action try
    /// them again, and a reload re-applies them so stale storage cannot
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
    /// Reason for the most recent failed snapshot write.
    var lastSaveFailure: SaveFailureReason?
    /// The failure toast is shown once per failure episode, not per retry.
    @ObservationIgnored var failureAnnounced = false
    /// Test seam: replaces the database write used for autosave snapshots and
    /// retries. Throwing simulates a failed write without corrupting a DB.
    @ObservationIgnored var writerOverride: ((JournalEntry) throws -> Void)?
    /// Called after every successful snapshot write with the entry id (the
    /// view model tells the other windows on the same journal).
    @ObservationIgnored var onPersisted: ((String) -> Void)?

    @ObservationIgnored private let db: DatabaseManager

    init(db: DatabaseManager) {
        self.db = db
    }

    // MARK: Debounce

    /// Queues `snapshot` as the one pending write and (re)starts the
    /// debounce; `fire` runs on the main actor once typing pauses for
    /// `delay`, if the snapshot is still pending.
    func queue(_ snapshot: JournalEntry, fire: @escaping @MainActor () -> Void) {
        debounce?.cancel()
        pending = snapshot
        let delay = delay
        debounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            // Already on the main actor (the task inherits it).
            guard !Task.isCancelled, let self, self.pending != nil else { return }
            fire()
        }
    }

    /// Cancels the debounce and writes its queued snapshot, if any. Returns
    /// the snapshot it wrote (successfully or not); a failed write moves it
    /// into `unsavedSnapshots`. Never writes anything else.
    @discardableResult
    func persistPending() -> JournalEntry? {
        debounce?.cancel()
        debounce = nil
        guard let snapshot = pending else { return nil }
        pending = nil
        attempt(snapshot)
        return snapshot
    }

    // MARK: Writes

    /// `.failed(reason)` while anything is unsaved, else nil.
    var currentFailureState: SaveStatus? {
        unsavedSnapshots.isEmpty ? nil : .failed(lastSaveFailure ?? .writeFailed)
    }

    /// The single write path for autosave snapshots and retries.
    func write(_ entry: JournalEntry) throws {
        // The seam replaces only the raw write; the post-write check below
        // always runs, so an injected writer exercises the same rules.
        if let override = writerOverride {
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
    func attempt(_ snapshot: JournalEntry) -> Bool {
        do {
            try write(snapshot)
            unsavedSnapshots[snapshot.id] = nil
            onPersisted?(snapshot.id)
            return true
        } catch {
            let reason = Self.failureReason(for: error, db: db)
            unsavedSnapshots[snapshot.id] = snapshot
            unsavedReasons[snapshot.id] = reason
            lastSaveFailure = reason
            return false
        }
    }

    static func failureReason(for error: Error, db: DatabaseManager) -> SaveFailureReason {
        if db.isReadOnly { return .readOnly }
        if error is JournalCrypto.KeyError { return .encryptionUnavailable }
        return SaveFailureReason.classify(error.localizedDescription)
    }

    /// Retries every failed snapshot. Only the editor-owned fields (title,
    /// body, mood, tags) are layered onto the CURRENT stored row, so pin /
    /// favorite / archive / hide / trash changes that landed after the failure
    /// are never reverted by an old snapshot. A snapshot whose entry no longer
    /// exists anywhere (purged) is dropped; one whose row can't be read right
    /// now is kept (a failed read is not proof that the entry was deleted).
    /// `existsInLists` answers whether the entry is still on screen.
    func retryAll(existsInLists: (String) -> Bool) {
        guard !unsavedSnapshots.isEmpty else { return }
        for id in unsavedSnapshots.keys.sorted() {
            guard let snapshot = unsavedSnapshots[id] else { continue }
            let merged: JournalEntry
            guard case .success(let stored) = db.fetchEntryChecked(id: id) else { continue }
            if let stored {
                merged = Self.overlayEditorFields(of: snapshot, onto: stored)
            } else if existsInLists(id) {
                merged = snapshot
            } else {
                unsavedSnapshots[id] = nil
                continue
            }
            attempt(merged)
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

    /// Applies a tag rename/delete to every snapshot still held in memory
    /// (queued or failed). Retries write the snapshot's tags, so without this
    /// a pending retry would bring the old tag back.
    func applyTagRewrite(_ rewrite: SaveTagRewrite) {
        if var queued = pending {
            queued.tags = rewrite.apply(to: queued.tags)
            pending = queued
        }
        for id in Array(unsavedSnapshots.keys) {
            guard let tags = unsavedSnapshots[id]?.tags else { continue }
            let rewritten = rewrite.apply(to: tags)
            if rewritten != tags { unsavedSnapshots[id]?.tags = rewritten }
        }
    }
}
