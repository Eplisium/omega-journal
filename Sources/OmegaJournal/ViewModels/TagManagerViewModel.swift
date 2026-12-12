import Foundation
import SwiftUI
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Tag color

    func color(forTag tag: String) -> Color? {
        // A nested tag inherits its nearest colored ancestor.
        var path: String? = tag
        while let p = path {
            if let hex = tagColors[p], let rgb = TagColors.rgb(hex: hex) {
                return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
            }
            path = TagPath.parent(of: p)
        }
        return nil
    }

    func setTagColor(_ tag: String, hex: String?) {
        guard db.setTagColor(tag, hex: hex) else { return }
        tagColors = db.tagColors()
    }

    // MARK: - Rename / merge / delete

    /// Renames a tag and its whole subtree; merges into an existing tag when the name is taken.
    func renameTagTree(_ old: String, to new: String) {
        flushBeforeImmediateMutation()
        guard let n = db.renameTagTree(from: old, to: new), n > 0 else {
            showToast("Couldn't rename “\(old)”", isError: true)
            return
        }
        let target = TagPath.normalize(new) ?? new
        fixFiltersAfterRename(old: old, new: target)
        // Unsaved snapshots carry their own tag list; rewrite it before the
        // refresh re-applies them, or a retry would resurrect the old tag.
        applyTagRewriteToUnsavedSnapshots(.rename(from: old, to: target))
        // Only rows that carried a renamed tag changed; re-read just those.
        let touched = (entries + archivedEntries + trashedEntries)
            .filter { $0.tags.contains { TagPath.renamed($0, from: old, to: target) != nil } }
            .map(\.id)
        relocateEntries(touched)
        showToast("Renamed to #\(TagPath.normalize(new) ?? new)")
    }

    /// Merges `source` (and its children) into `target`.
    func mergeTag(_ source: String, into target: String) {
        guard source != target else { return }
        renameTagTree(source, to: target)
    }

    func deleteTagEverywhere(_ tag: String) {
        flushBeforeImmediateMutation()
        // One transaction for the whole tree: a failure part-way changes nothing.
        guard db.deleteTagTree(tag) else {
            showToast("Couldn't delete #\(tag) — nothing was changed", isError: true)
            return
        }
        filter.tags = filter.tags.filter { !TagPath.isSameOrDescendant($0, of: tag) }
        applyTagRewriteToUnsavedSnapshots(.delete(tag))
        reload()
        showToast("Deleted #\(tag)")
    }

    private func fixFiltersAfterRename(old: String, new: String) {
        let remapped = filter.tags.map { TagPath.renamed($0, from: old, to: new) ?? $0 }
        if Set(remapped) != filter.tags { filter.tags = Set(remapped) }
    }

    // MARK: - Drag & drop from the list into the sidebar

    /// Tags the dragged entries (immediate mutation, one transaction).
    func dropEntries(ids: [String], onTag tag: String) {
        let valid = ids.filter { id in entry(id: id).map { !$0.isTrashed } ?? false }
        guard !valid.isEmpty, let clean = TagPath.normalize(tag) else { return }
        // Shared pipeline: flush, one checked transaction, relocate, peers, toast.
        var changed = 0
        applyLibraryChange(valid,
                           failureToast: "Couldn't tag the entries — nothing was changed", reloadOnFailure: true,
                           write: {
                               guard let count = db.bulkAddTag(ids: valid, tag: clean) else { return false }
                               changed = count
                               return true
                           },
                           toast: LibraryToast(message: changed == 0 ? "Already tagged #\(clean)"
                                                   : "Tagged \(changed) \(Self.entriesNoun(changed)) with #\(clean)"))
    }

    func dropEntriesOnArchive(ids: [String]) {
        let valid = ids.filter { id in entries.contains { $0.id == id } }
        guard !valid.isEmpty else { return }
        applyLibraryChange(valid, failureToast: "Couldn't archive the entries — nothing was changed",
                           write: { db.inTransaction { for id in valid { db.setArchived(id: id, archived: true) } } },
                           undo: LibraryUndo(name: "Archive") { $0.undoSetArchived(ids: valid, archived: false) },
                           toast: LibraryToast(message: "Archived \(valid.count) \(Self.entriesNoun(valid.count))",
                                               actionLabel: "Undo"))
    }

    /// Ids to drag from a row: the whole bulk selection when the row is part of it, else just the row.
    func dragIDs(for entry: JournalEntry) -> [String] {
        bulkSelection.contains(entry.id) && bulkSelection.count > 1 ? bulkSelection.sorted() : [entry.id]
    }

    // MARK: - Notebooks

    /// Journal new entries are created in: the active journal, else the default.
    var newEntryJournalId: String { activeJournalId ?? JournalDefaults.defaultJournalId }

    var activeJournal: Journal? { journals.first { $0.id == activeJournalId } }

    func journal(id: String) -> Journal? { journals.first { $0.id == id } }

    func setActiveJournal(_ id: String?) {
        let target = id.flatMap { want in journals.contains { $0.id == want } ? want : nil }
        guard target != activeJournalId else { return }
        flushBeforeImmediateMutation()
        // An editor on an entry that is about to leave scope is closed first,
        // so stopEditing can still resolve it (save or discard an empty draft).
        if let target, let editing = editingEntry, editing.journalId != target {
            stopEditing()
        }
        activeJournalId = target
        db.setSetting(Self.activeJournalSettingKey, value: target ?? "")
        // Scope is only known after the reload; reload() drops dangling ids
        // (and closing the editor leaves Zen).
        reload()
    }

    @discardableResult
    func createJournal(name: String, colorHex: String) -> Journal? {
        guard let j = db.createJournal(name: name, colorHex: colorHex) else {
            showToast("Couldn't create that notebook — the name may be empty or taken", isError: true)
            return nil
        }
        journals = db.fetchJournals()
        refreshOrganization()
        reloadPeersAfterNotebookChange()
        return j
    }

    func updateJournal(_ journal: Journal, name: String, colorHex: String) {
        guard db.updateJournal(id: journal.id, name: name, colorHex: colorHex) else {
            showToast("Couldn't update the notebook", isError: true); return
        }
        journals = db.fetchJournals()
        reloadPeersAfterNotebookChange()
    }

    func deleteJournal(_ journal: Journal) {
        // A queued autosave still carries this notebook's id; landing it after
        // the delete would re-file the entry into a notebook that no longer
        // exists (visible only under "All notebooks").
        flushBeforeImmediateMutation()
        guard db.deleteJournal(id: journal.id) else { return }
        // Failed snapshots are retried later; re-file them with their rows.
        for id in Array(unsavedSnapshots.keys) where unsavedSnapshots[id]?.journalId == journal.id {
            unsavedSnapshots[id]?.journalId = JournalDefaults.defaultJournalId
        }
        journals = db.fetchJournals()
        if activeJournalId == journal.id {
            activeJournalId = nil
            db.setSetting(Self.activeJournalSettingKey, value: "")
        }
        reload()
        reloadPeersAfterNotebookChange()
        showToast("Deleted notebook “\(journal.name)” — its entries moved to \(JournalDefaults.defaultJournalName)")
    }

    func moveToJournal(ids: [String], journalId: String) {
        flushBeforeImmediateMutation()
        guard let n = db.moveEntries(ids: ids, toJournal: journalId) else {
            showToast("Couldn't move entries", isError: true); return
        }
        reload()
        reloadPeers()
        if n > 0 { showToast("Moved \(n) \(Plural.word(n, "entry", "entries")) to \(journal(id: journalId)?.name ?? "notebook")") }
    }

    /// Notebook-wide change: the other windows on this journal take the new
    /// notebook list (a peer `.reload` re-reads rows, not notebooks), leave a
    /// notebook that no longer exists, then reload their rows.
    private func reloadPeersAfterNotebookChange() {
        let fresh = journals
        for peer in peerModels where peer.journals != fresh {
            peer.journals = fresh
            if let active = peer.activeJournalId, !fresh.contains(where: { $0.id == active }) {
                peer.activeJournalId = nil
            }
        }
        reloadPeers()
    }

    func moveSelectedToJournal(_ journalId: String) {
        moveToJournal(ids: selectedIDs(in: nonTrashedEntries), journalId: journalId)
        clearBulkSelection()
    }
}
