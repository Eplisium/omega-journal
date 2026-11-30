import Foundation
import OmegaJournalCore

// MARK: - Save-pause: narrow derived refresh

extension JournalViewModel {
    /// Called once when a debounced autosave lands (`landDebouncedSave`).
    /// `before` is the list copy before the write was patched in (nil when
    /// the lists did not hold the entry). Only what the edit can have
    /// changed is recomputed: a plain prose edit costs no tag query, no tag
    /// tree, no notebook count query and no Spotlight pass.
    func refreshDerivedAfterSave(before: JournalEntry?, after: JournalEntry) {
        let impact = Self.saveImpact(before: before, after: after)
        switch impact {
        case .organization:
            refreshTagCounts()
        case .smartFolders:
            refreshSmartFolderCounts()
            if before?.title != after.title { SpotlightIndexer.shared.scheduleReindex(db: db) }
        case .none:
            break
        }
    }

    static func saveImpact(before: JournalEntry?, after: JournalEntry) -> W2EditSaveImpact {
        guard let before else {
            return W2EditSaveImpact.classify(isNewToLists: true, tagsChanged: false, scopeChanged: false,
                                             contentChanged: false)
        }
        let scopeChanged = before.isHidden != after.isHidden || before.isTrashed != after.isTrashed
            || before.isArchived != after.isArchived || before.journalId != after.journalId
        let contentChanged = before.title != after.title || before.body != after.body
            || before.mood != after.mood || before.createdAt != after.createdAt
            || before.isPinned != after.isPinned || before.isFavorite != after.isFavorite
        return W2EditSaveImpact.classify(isNewToLists: false, tagsChanged: before.tags != after.tags,
                                         scopeChanged: scopeChanged, contentChanged: contentChanged)
    }
}
