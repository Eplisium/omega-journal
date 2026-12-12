import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Entry mutations

    /// Immediate mutations must not race a pending debounced autosave: the
    /// debounce holds a full entry snapshot captured before the mutation, and
    /// letting it fire afterwards would silently revert pin/favorite/mood/
    /// archive/hide state. Flush first so storage reflects what is on screen,
    /// then apply the mutation on top.
    func flushBeforeImmediateMutation() {
        flushPendingSave()
    }

    // Pin, favorite and mood write only their own column (`DatabaseManager+
    // EntryFlags`), never this window's copy of the title and body: another
    // window may have saved newer text that this copy doesn't have yet.

    func togglePin(_ entry: JournalEntry) {
        flushBeforeImmediateMutation()
        guard let current = self.entry(id: entry.id) else { return }
        let id = current.id, was = current.isPinned
        guard db.setPinned(id: id, pinned: !was) else { return }
        relocateEntries([id])
        notifyPeers(changed: [id])
        registerLibraryUndo(was ? "Unpin" : "Pin") { $0.undoSetPinned(id: id, pinned: was) }
        showToast(was ? "Unpinned" : "Pinned")
    }

    func toggleFavorite(_ entry: JournalEntry) {
        flushBeforeImmediateMutation()
        guard let current = self.entry(id: entry.id) else { return }
        let id = current.id, was = current.isFavorite
        guard db.setFavorite(id: id, favorite: !was) else { return }
        relocateEntries([id])
        notifyPeers(changed: [id])
        registerLibraryUndo(was ? "Unfavorite" : "Favorite") { $0.undoSetFavorite(id: id, favorite: was) }
        showToast(was ? "Removed from favorites" : "Added to favorites")
    }

    @discardableResult
    func setMood(_ mood: Mood, for entry: JournalEntry) -> Bool {
        flushBeforeImmediateMutation()
        guard let current = self.entry(id: entry.id) else { return false }
        let id = current.id, previous = current.mood
        guard db.setMood(id: id, mood: mood) else { return false }
        // A later retry of an unsaved snapshot must not revert this mood.
        unsavedSnapshots[id]?.mood = mood
        // A draft that has had a mood is no longer an untouched blank draft.
        if id == newDraftId, mood != .neutral { newDraftId = nil }
        relocateEntries([id])
        notifyPeers(changed: [id])
        if previous != mood {
            registerLibraryUndo("Change Mood") { $0.undoSetMood(id: id, mood: previous) }
        }
        return true
    }

    // MARK: - Targeted refresh

    /// What `reload()` does, for a change confined to the rows `ids`: only
    /// those rows are re-read (decrypting at most them) and moved into the
    /// lists they now belong to — or out of every list when they are gone or
    /// in another notebook. Every other row stays as it was. Sidebar tag
    /// counts, the tag tree, smart-folder and notebook counts, goals, search
    /// results and the selection are then refreshed exactly as `reload()`
    /// refreshes them. `W1DataTargetedRefreshTests` pins the equivalence.
    func relocateEntries(_ ids: [String]) {
        persistPendingSnapshot()
        let outcome = db.trackingReads { relocateRows(ids) }
        noteReadOutcome(failed: outcome.failed, complete: false)
    }

    /// `relocateEntries` minus the pending-save flush and the read-error outcome.
    private func relocateRows(_ ids: [String]) {
        let wanted = Set(ids)
        let read = wanted.isEmpty ? (value: [JournalEntry](), failed: false) : db.trackingReads { db.fetchEntries(ids: Array(wanted)) }
        let fetched = read.value
        // If the rows couldn't be re-read, leave them where they are: moving
        // them out of every list would make them look deleted.
        if !wanted.isEmpty, !read.failed {
            let fresh = fetched.filter { e in
                activeJournalId.map { $0.isEmpty || e.journalId == $0 } ?? true
            }.sorted { $0.id < $1.id }
            var active = entries.filter { !wanted.contains($0.id) }
            var archived = archivedEntries.filter { !wanted.contains($0.id) }
            var trashed = trashedEntries.filter { !wanted.contains($0.id) }
            // A few rows are inserted in place; many are appended and the
            // list re-sorted once (inserting thousands one by one is quadratic).
            let insertInPlace = fresh.count <= 16
            func place(_ e: JournalEntry, _ list: inout [JournalEntry], _ order: SortOrder) {
                if insertInPlace { Self.insert(e, into: &list, by: order) } else { list.append(e) }
            }
            for e in fresh {
                if e.isTrashed {
                    place(e, &trashed, .dateDesc)
                } else if e.isArchived {
                    place(e, &archived, sortOrder)
                } else {
                    place(e, &active, sortOrder)
                }
            }
            if !insertInPlace {
                let order = sortOrder
                active.sort { Self.storagePrecedes($0, $1, by: order) }
                archived.sort { Self.storagePrecedes($0, $1, by: order) }
                trashed.sort { Self.storagePrecedes($0, $1, by: .dateDesc) }
            }
            entries = active
            archivedEntries = archived
            trashedEntries = trashed
            hiddenEntries = Self.hiddenScope(active: entries, archived: archivedEntries)
            reapplyUnsavedSnapshots()
        }
        refreshTagCounts()
        GoalManager.shared.loadGoals()
        refreshQuery()
        dropDanglingSelectionAndEditor()
    }

    // MARK: - Library changes

    /// Undo registration for a library change (`registerLibraryUndo`).
    struct LibraryUndo {
        let name: String
        let inverse: @MainActor (JournalViewModel) -> Void
    }

    /// A toast a library change shows when it went through.
    struct LibraryToast {
        let message: String
        var actionLabel: String?
        var isError = false
    }

    /// The one tail every trash / archive / hide / favorite / tag change
    /// shares, so none can forget a step: persist the pending autosave first
    /// (`flushBeforeImmediateMutation`; a stale snapshot written later would
    /// undo the change), run the write and check it, drop the selection or
    /// close the editor on the changed rows, re-read exactly those rows here
    /// and in the other windows, then register the inverse with Edit ▸ Undo
    /// and show the toast. `undo` and `toast` are evaluated after the write,
    /// so they can use what it counted. Returns whether the write succeeded.
    @discardableResult
    func applyLibraryChange(
        _ ids: [String],
        clearsSelection: Bool = false,
        closesEditor: Bool = false,
        endsBulkSelection: Bool = false,
        privacyReindex: Bool = false,
        failureToast: String? = nil,
        reloadOnFailure: Bool = false,
        write: () -> Bool,
        undo: @autoclosure () -> LibraryUndo? = nil,
        toast: @autoclosure () -> LibraryToast? = nil
    ) -> Bool {
        flushBeforeImmediateMutation()
        guard write() else {
            if let failureToast { showToast(failureToast, isError: true) }
            if reloadOnFailure { reload() }
            return false
        }
        if privacyReindex { spotlight.schedulePrivacyReindex(db: db) }
        let changed = Set(ids)
        if clearsSelection, let selected = selectedEntryId, changed.contains(selected) { selectedEntryId = nil }
        if closesEditor, let editing = editingEntryId, changed.contains(editing) { editor.close(.libraryChange) }
        if let undo = undo() { registerLibraryUndo(undo.name) { undo.inverse($0) } }
        if endsBulkSelection { clearBulkSelection() }
        relocateEntries(ids)
        notifyPeers(changed: ids)
        if let toast = toast() { showToast(toast.message, actionLabel: toast.actionLabel, isError: toast.isError) }
        return true
    }

    static func entriesNoun(_ count: Int) -> String { count == 1 ? "entry" : "entries" }

    // MARK: - Trash & archive

    /// Moves an entry to the trash (recoverable for 30 days).
    func deleteEntry(_ entry: JournalEntry, toast message: String = "Moved to Trash") {
        // Already in Trash (e.g. the palette's "Move to Trash" on a trashed
        // selection): trashing again would restart its 30-day retention and
        // push an Undo that pulls it out of Trash.
        guard !entry.isTrashed, self.entry(id: entry.id)?.isTrashed != true else { return }
        // A pending autosave captured the pre-trash snapshot (deletedAt == nil);
        // letting it fire later would overwrite deleted_at and resurrect the
        // entry, and cancelling it would lose the edit. The helper saves it
        // first, THEN trashes.
        let ids = [entry.id]
        applyLibraryChange(ids, clearsSelection: true, closesEditor: true, privacyReindex: true,
                           write: { db.trashEntry(id: entry.id) },
                           undo: LibraryUndo(name: "Move to Trash") { $0.undoTrash(ids: ids) },
                           toast: LibraryToast(message: message, actionLabel: "Undo"))
    }

    func restoreFromTrash(_ entry: JournalEntry) {
        let ids = [entry.id]
        applyLibraryChange(ids, clearsSelection: true, closesEditor: true,
                           write: { db.restoreEntry(id: entry.id) },
                           undo: LibraryUndo(name: "Restore Entry") { $0.redoTrash(ids: ids) },
                           toast: LibraryToast(message: "Restored “\(entry.displayTitle)”"))
    }

    func deleteForever(_ entry: JournalEntry) {
        flushBeforeImmediateMutation()
        guard !hasUnsavedChanges(entryId: entry.id) else {
            showToast("Can't delete an entry with unsaved changes. Retry saving first.", isError: true)
            return
        }
        guard db.hardDeleteEntry(id: entry.id) else { return }
        entries.removeAll { $0.id == entry.id }
        searchResults?.removeAll { $0.id == entry.id }
        archivedEntries.removeAll { $0.id == entry.id }
        trashedEntries.removeAll { $0.id == entry.id }
        hiddenEntries.removeAll { $0.id == entry.id }
        if selectedEntryId == entry.id { selectedEntryId = nil }
        if editingEntryId == entry.id { editor.close(.deleted) }
        refreshTagCounts()
        notifyPeers(changed: [entry.id])
        showToast("Deleted permanently", isError: true)
    }

    /// Permanently deletes the Trash the user is looking at. `trashedEntries`
    /// is scoped to the active notebook — so are the confirmation's count and
    /// the toast — and other notebooks' Trash is never touched.
    func emptyTrash() {
        flushBeforeImmediateMutation()
        let ids = trashedEntries.map(\.id)
        guard !ids.contains(where: { hasUnsavedChanges(entryId: $0) }) else {
            showToast("Can't empty Trash while an entry has unsaved changes. Retry saving first.", isError: true)
            return
        }
        var count = 0
        // Re-reading the emptied rows also drops a selection/editor on one.
        applyLibraryChange(ids, failureToast: "Couldn't empty Trash — nothing was deleted", reloadOnFailure: true,
                           write: {
                               guard let deleted = db.hardDeleteTrashedEntries(ids: ids) else { return false }
                               count = deleted
                               return true
                           },
                           toast: LibraryToast(message: "Emptied Trash (\(count) \(Self.entriesNoun(count)))",
                                               isError: true))
    }

    func toggleArchive(_ entry: JournalEntry) {
        // Archiving a trashed row would corrupt restore semantics (it would come
        // back pre-archived) and pollute the undo stack — refuse instead.
        guard !entry.isTrashed else { return }
        let newValue = !entry.isArchived
        let ids = [entry.id]
        applyLibraryChange(ids, clearsSelection: true,
                           write: { db.setArchived(id: entry.id, archived: newValue) },
                           undo: LibraryUndo(name: newValue ? "Archive" : "Unarchive") {
                               $0.undoSetArchived(ids: ids, archived: !newValue)
                           },
                           toast: LibraryToast(message: newValue ? "Archived" : "Unarchived",
                                               actionLabel: newValue ? "Undo" : nil))
    }

    func toggleHidden(_ entry: JournalEntry) {
        let newValue = !entry.isHidden
        // Unhiding reveals that the entry exists as a normal card — require auth.
        if !newValue && !isSessionUnlocked {
            Task {
                guard await BiometricAuth.shared.authenticate() else { return }
                applyHidden(entry, hidden: false)
            }
            return
        }
        applyHidden(entry, hidden: newValue)
    }

    func applyHidden(_ entry: JournalEntry, hidden: Bool) {
        let id = entry.id
        // Hiding closes the editor but keeps the entry selected, so the card
        // stays visible (masked) in the list.
        applyLibraryChange([id], closesEditor: hidden, privacyReindex: hidden,
                           write: { db.setHidden(id: id, hidden: hidden) },
                           undo: LibraryUndo(name: hidden ? "Hide" : "Unhide") { $0.undoSetHidden(id: id, hidden: !hidden) },
                           toast: LibraryToast(message: hidden ? "Hidden" : "Unhidden"))
    }

    // MARK: - Bulk actions

    func toggleBulkSelection(_ id: String) {
        if bulkSelection.contains(id) { bulkSelection.remove(id) } else { bulkSelection.insert(id) }
    }

    func clearBulkSelection() {
        bulkSelection.removeAll()
        isBulkSelecting = false
    }

    /// Keeps batch operations bounded to the rows currently visible in the
    /// Journal list whenever search or advanced filters change.
    func retainBulkSelection(in visibleIDs: [String]) {
        bulkSelection.formIntersection(Set(visibleIDs))
    }

    /// Restricts a bulk command to entries actually present in the intended
    /// lifecycle collection, so stale or missing IDs are never acted on.
    func selectedIDs(in source: [JournalEntry]) -> [String] {
        let available = Set(source.map(\.id))
        return bulkSelection.filter(available.contains).sorted()
    }

    var nonTrashedEntries: [JournalEntry] {
        entries + archivedEntries
    }

    /// Soft-deletes the selected active or archived entries. The operation is
    /// intentionally reversible via the toast's Undo action.
    func bulkMoveToTrash() {
        flushBeforeImmediateMutation()
        let ids = selectedIDs(in: nonTrashedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        applyLibraryChange(ids, clearsSelection: true, closesEditor: true, endsBulkSelection: true, privacyReindex: true,
                           failureToast: "Couldn't move the selection to Trash — nothing was changed",
                           reloadOnFailure: true,
                           write: { db.bulkTrash(ids: ids) },
                           undo: LibraryUndo(name: ids.count == 1 ? "Move to Trash" : "Move Entries to Trash") {
                               $0.undoTrash(ids: ids)
                           },
                           toast: LibraryToast(message: "Moved \(ids.count) \(Self.entriesNoun(ids.count)) to Trash",
                                               actionLabel: "Undo"))
    }

    func bulkArchive() {
        flushBeforeImmediateMutation()
        let ids = selectedIDs(in: entries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        applyLibraryChange(ids, endsBulkSelection: true,
                           failureToast: "Couldn't archive the selection — nothing was changed",
                           write: { db.inTransaction { for id in ids { db.setArchived(id: id, archived: true) } } },
                           undo: LibraryUndo(name: "Archive") { $0.undoSetArchived(ids: ids, archived: false) },
                           toast: LibraryToast(message: "Archived \(ids.count) \(Self.entriesNoun(ids.count))",
                                               actionLabel: "Undo"))
    }

    func bulkUnarchive() {
        flushBeforeImmediateMutation()
        let ids = selectedIDs(in: archivedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        applyLibraryChange(ids, clearsSelection: true, endsBulkSelection: true,
                           failureToast: "Couldn't unarchive the selection — nothing was changed",
                           write: { db.inTransaction { for id in ids { db.setArchived(id: id, archived: false) } } },
                           undo: LibraryUndo(name: "Unarchive") { $0.undoSetArchived(ids: ids, archived: true) },
                           toast: LibraryToast(message: "Unarchived \(ids.count) \(Self.entriesNoun(ids.count))"))
    }

    func bulkRestoreFromTrash() {
        flushBeforeImmediateMutation()
        let ids = selectedIDs(in: trashedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        applyLibraryChange(ids, clearsSelection: true, endsBulkSelection: true,
                           failureToast: "Couldn't restore the selection — nothing was changed",
                           write: { db.inTransaction { for id in ids { db.restoreEntry(id: id) } } },
                           undo: LibraryUndo(name: ids.count == 1 ? "Restore Entry" : "Restore Entries") {
                               $0.redoTrash(ids: ids)
                           },
                           toast: LibraryToast(message: "Restored \(ids.count) \(Self.entriesNoun(ids.count))"))
    }

    /// Irreversibly removes only selected entries that are already in Trash.
    /// The UI must obtain explicit confirmation before invoking this method.
    func bulkDeleteForever() {
        flushBeforeImmediateMutation()
        let ids = selectedIDs(in: trashedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        guard !ids.contains(where: { hasUnsavedChanges(entryId: $0) }) else {
            showToast("Can't delete entries with unsaved changes. Retry saving first.", isError: true)
            return
        }
        applyLibraryChange(ids, clearsSelection: true, closesEditor: true, endsBulkSelection: true,
                           failureToast: "Couldn't delete the selection — nothing was deleted",
                           write: { db.inTransaction { for id in ids { db.hardDeleteEntry(id: id) } } },
                           toast: LibraryToast(message: "Deleted \(ids.count) \(Self.entriesNoun(ids.count)) permanently",
                                               isError: true))
    }

    func bulkFavorite() {
        let ids = selectedIDs(in: nonTrashedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        var newlyFavorite: [String] = []
        var changed = 0
        applyLibraryChange(ids, endsBulkSelection: true,
                           failureToast: "Couldn't favorite the selection — nothing was changed",
                           reloadOnFailure: true,
                           write: {
                               // From the in-memory (already decrypted) snapshot, after the flush.
                               newlyFavorite = ids.filter { entry(id: $0)?.isFavorite == false }
                               // One metadata-only transaction: no body re-encryption, all-or-nothing.
                               guard let count = db.bulkSetFavorite(ids: ids, favorite: true) else { return false }
                               changed = count
                               return true
                           },
                           undo: newlyFavorite.isEmpty ? nil : LibraryUndo(name: "Favorite") { [newlyFavorite] vm in
                               vm.undoBulkFavorite(ids: newlyFavorite, favorite: false)
                           },
                           toast: LibraryToast(message: changed == 0 ? "Selected entries were already favorites"
                                                   : "Favorited \(changed) \(Self.entriesNoun(changed))"))
    }

    func bulkAddTag(_ tag: String) {
        // Commas are the text-column separator — never allow them inside a tag.
        guard let trimmed = OmegaCore.normalizeTags([tag]).first, !bulkSelection.isEmpty else { return }
        let ids = selectedIDs(in: nonTrashedEntries)
        guard !ids.isEmpty else {
            clearBulkSelection()
            return
        }
        var changed = 0
        applyLibraryChange(ids, endsBulkSelection: true,
                           failureToast: "Couldn't tag the selection — nothing was changed", reloadOnFailure: true,
                           write: {
                               guard let count = db.bulkAddTag(ids: ids, tag: trimmed) else { return false }
                               changed = count
                               return true
                           },
                           toast: LibraryToast(message: changed == 0 ? "Selected entries already have #\(trimmed)"
                                                   : "Tagged \(changed) \(Self.entriesNoun(changed)) with #\(trimmed)"))
    }

    // MARK: - Undo & toasts

    func showToast(_ message: String, actionLabel: String? = nil, isError: Bool = false) {
        let t = Toast(message: message, actionLabel: actionLabel, isError: isError)
        toast = t
        Task { [weak self] in
            // VoiceOver users get longer to hear the toast and reach Undo.
            try? await Task.sleep(for: .seconds(NSWorkspace.shared.isVoiceOverEnabled ? 10 : 4))
            if self?.toast == t { self?.toast = nil }
        }
    }

    /// The toast's Undo (button or ⌘Z). It runs the same history as
    /// Edit ▸ Undo — the window's undo manager — so the two can never
    /// disagree. There is no second, legacy stack any more.
    func performUndo() {
        let manager = libraryUndoManager
        guard manager.canUndo, !manager.isUndoing, !manager.isRedoing else { return }
        manager.undo()
    }

    static func undoMessage(verb: String, count: Int, requested: Int) -> String {
        if count == 0 { return "Nothing to undo — those entries have changed since" }
        let noun = count == 1 ? "entry" : "entries"
        if count < requested { return "\(verb) \(count) of \(requested) \(requested == 1 ? "entry" : "entries")" }
        return "\(verb) \(count) \(noun)"
    }
}
