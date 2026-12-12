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
/// Every change goes through `applyLibraryChange` (flush, checked write,
/// relocate, register, toast). Every inverse re-reads the current state and
/// only changes what still differs, so a toast Undo, a manual restore or a delete-forever in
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
        applyLibraryChange(restorable, failureToast: "Couldn't restore entries — nothing was changed",
                           write: { db.inTransaction { for id in restorable { db.restoreEntry(id: id) } } },
                           undo: LibraryUndo(name: Plural.word(restorable.count, "Restore Entry", "Restore Entries")) {
                               $0.redoTrash(ids: restorable)
                           },
                           toast: LibraryToast(message: Self.undoMessage(verb: "Restored", count: restorable.count,
                                                                         requested: ids.count)))
    }

    /// Moves `ids` (those not already there) back into the Trash.
    func redoTrash(ids: [String]) {
        flushBeforeImmediateMutation()
        let trashable = ids.filter { db.fetchEntry(id: $0).map { !$0.isTrashed } == true }
        guard !trashable.isEmpty else { return }
        applyLibraryChange(trashable, clearsSelection: true, closesEditor: true, privacyReindex: true,
                           write: { db.bulkTrash(ids: trashable) },
                           undo: LibraryUndo(name: Plural.word(trashable.count, "Move to Trash", "Move Entries to Trash")) {
                               $0.undoTrash(ids: trashable)
                           },
                           toast: LibraryToast(message: "Moved \(trashable.count) \(Self.entriesNoun(trashable.count)) to Trash"))
    }

    /// Sets the archived flag of `ids` (those not trashed and not already so).
    func undoSetArchived(ids: [String], archived: Bool) {
        flushBeforeImmediateMutation()
        let changing = ids.filter { db.fetchEntry(id: $0).map { !$0.isTrashed && $0.isArchived != archived } == true }
        let verb = archived ? "Archived" : "Unarchived"
        guard !changing.isEmpty else {
            showToast(Self.undoMessage(verb: verb, count: 0, requested: ids.count))
            return
        }
        applyLibraryChange(changing, clearsSelection: true,
                           failureToast: "Couldn't change archive state — nothing was changed",
                           write: { db.inTransaction { for id in changing { db.setArchived(id: id, archived: archived) } } },
                           undo: LibraryUndo(name: archived ? "Archive" : "Unarchive") {
                               $0.undoSetArchived(ids: changing, archived: !archived)
                           },
                           toast: LibraryToast(message: Self.undoMessage(verb: verb, count: changing.count,
                                                                         requested: ids.count)))
    }

    /// Hides or unhides `id`. Unhiding while hidden entries are locked asks
    /// for authentication first, exactly like the menu command.
    func undoSetHidden(id: String, hidden: Bool) {
        guard let e = entry(id: id) ?? db.fetchEntry(id: id), e.isHidden != hidden else { return }
        toggleHidden(e)
    }

    func undoBulkFavorite(ids: [String], favorite: Bool) {
        guard !ids.isEmpty else { return }
        applyLibraryChange(ids, write: { db.bulkSetFavorite(ids: ids, favorite: favorite) != nil },
                           undo: LibraryUndo(name: favorite ? "Favorite" : "Unfavorite") {
                               $0.undoBulkFavorite(ids: ids, favorite: !favorite)
                           })
    }
}
