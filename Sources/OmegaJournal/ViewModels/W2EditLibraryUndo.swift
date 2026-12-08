import Foundation
import OmegaJournalCore

// MARK: - Edit ▸ Undo for library actions

/// Trash, archive, hide, pin, favorite, mood and their bulk versions
/// register their inverse with an `UndoManager`, so ⌘Z / ⇧⌘Z work for them
/// (they used to be undoable only through the 4-second toast). The view
/// model owns one manager (`ownUndoManager`, used by tests and until a
/// window attaches its own); the shell attaches the window's manager with
/// `attachUndoManager(_:)` so the Edit menu drives it.
///
/// Every inverse re-reads the current state and only changes what still
/// differs, so a toast Undo, a manual restore or a delete-forever in
/// between never makes ⌘Z do something surprising. Running an inverse
/// registers the opposite action, which becomes Redo.
extension JournalViewModel {
    /// The manager library actions register with.
    var libraryUndoManager: UndoManager { attachedUndoManager ?? ownUndoManager }

    /// Called by the window (shell) with its `undoManager`.
    func attachUndoManager(_ manager: UndoManager?) {
        guard attachedUndoManager !== manager else { return }
        attachedUndoManager = manager
    }

    static func makeOwnUndoManager() -> UndoManager {
        let manager = UndoManager()
        // Explicit groups: no run loop is needed to close them (tests,
        // actions fired from timers or tasks).
        manager.groupsByEvent = false
        manager.levelsOfUndo = maxUndoDepth
        return manager
    }

    func registerLibraryUndo(_ actionName: String, _ inverse: @escaping @MainActor (JournalViewModel) -> Void) {
        let manager = libraryUndoManager
        let explicitGroup = !manager.groupsByEvent
        if explicitGroup { manager.beginUndoGrouping() }
        manager.registerUndo(withTarget: self) { vm in
            MainActor.assumeIsolated { inverse(vm) }
        }
        manager.setActionName(actionName)
        if explicitGroup { manager.endUndoGrouping() }
    }

    // MARK: Inverses

    /// Pin / unpin `id` to `pinned` (no-op when it already is).
    func undoSetPinned(id: String, pinned: Bool) {
        guard let e = entry(id: id), e.isPinned != pinned, !e.isTrashed else { return }
        togglePin(e)
    }

    func undoSetFavorite(id: String, favorite: Bool) {
        guard let e = entry(id: id), e.isFavorite != favorite, !e.isTrashed else { return }
        toggleFavorite(e)
    }

    func undoSetMood(id: String, mood: Mood) {
        guard let e = entry(id: id), e.mood != mood else { return }
        setMood(mood, for: e)
    }

    /// Takes `ids` back out of the Trash (those still in it).
    func undoTrash(ids: [String]) {
        flushBeforeImmediateMutation()
        let restorable = ids.filter { db.fetchEntry(id: $0)?.isTrashed == true }
        guard !restorable.isEmpty else {
            // Say so rather than silently doing nothing (deleted forever or restored by hand).
            showToast(Self.undoMessage(verb: "Restored", count: 0, requested: ids.count))
            return
        }
        guard db.inTransaction({ for id in restorable { db.restoreEntry(id: id) } }) else {
            showToast("Couldn't restore entries — nothing was changed", isError: true)
            return
        }
        relocateEntries(restorable)
        registerLibraryUndo(restorable.count == 1 ? "Restore Entry" : "Restore Entries") { vm in
            vm.redoTrash(ids: restorable)
        }
        showToast(Self.undoMessage(verb: "Restored", count: restorable.count, requested: ids.count))
    }

    /// Moves `ids` (those not already there) back into the Trash.
    func redoTrash(ids: [String]) {
        flushBeforeImmediateMutation()
        let trashable = ids.filter { db.fetchEntry(id: $0).map { !$0.isTrashed } == true }
        guard !trashable.isEmpty, db.bulkTrash(ids: trashable) else { return }
        spotlight.schedulePrivacyReindex(db: db)
        if let selected = selectedEntryId, trashable.contains(selected) { selectedEntryId = nil }
        if let editing = editingEntryId, trashable.contains(editing) { editingEntryId = nil }
        relocateEntries(trashable)
        registerLibraryUndo(trashable.count == 1 ? "Move to Trash" : "Move Entries to Trash") { vm in
            vm.undoTrash(ids: trashable)
        }
        showToast("Moved \(trashable.count) \(trashable.count == 1 ? "entry" : "entries") to Trash")
    }

    /// Sets the archived flag of `ids` (those not trashed and not already so).
    func undoSetArchived(ids: [String], archived: Bool) {
        flushBeforeImmediateMutation()
        let changing = ids.filter { db.fetchEntry(id: $0).map { !$0.isTrashed && $0.isArchived != archived } == true }
        guard !changing.isEmpty else {
            showToast(Self.undoMessage(verb: archived ? "Archived" : "Unarchived", count: 0, requested: ids.count))
            return
        }
        guard db.inTransaction({ for id in changing { db.setArchived(id: id, archived: archived) } }) else {
            showToast("Couldn't change archive state — nothing was changed", isError: true)
            return
        }
        if let selected = selectedEntryId, changing.contains(selected) { selectedEntryId = nil }
        relocateEntries(changing)
        registerLibraryUndo(archived ? "Archive" : "Unarchive") { vm in
            vm.undoSetArchived(ids: changing, archived: !archived)
        }
        showToast(Self.undoMessage(verb: archived ? "Archived" : "Unarchived", count: changing.count,
                                   requested: ids.count))
    }

    /// Hides or unhides `id`. Unhiding while hidden entries are locked asks
    /// for authentication first, exactly like the menu command.
    func undoSetHidden(id: String, hidden: Bool) {
        guard let e = entry(id: id) ?? db.fetchEntry(id: id), e.isHidden != hidden else { return }
        toggleHidden(e)
    }

    func undoBulkFavorite(ids: [String], favorite: Bool) {
        flushBeforeImmediateMutation()
        guard !ids.isEmpty, db.bulkSetFavorite(ids: ids, favorite: favorite) != nil else { return }
        relocateEntries(ids)
        registerLibraryUndo(favorite ? "Favorite" : "Unfavorite") { vm in
            vm.undoBulkFavorite(ids: ids, favorite: !favorite)
        }
    }
}
