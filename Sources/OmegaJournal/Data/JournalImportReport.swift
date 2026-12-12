import Foundation
import OmegaJournalCore

// MARK: - Import report (every importer: archives, Markdown, Day One, Apple Journal, folders)

/// What an import actually did — the one report type `ImportPipeline` returns
/// for every source. Counts only what landed: an attachment that couldn't be
/// read, decoded or saved, or an archive row this journal couldn't take, is
/// reported instead of being counted as imported.
nonisolated struct JournalImportReport: Equatable {
    var added = 0
    var alreadyPresent = 0
    var attachmentsAdded = 0
    var attachmentsFailed = 0
    var revisionsAdded = 0
    var archive = JournalArchiveRestoreReport()
    /// Non-nil when nothing was imported (unreadable file, rolled back…).
    var failure: String?
    /// Source files or pages that couldn't be read (folder / Markdown imports).
    var skipped: [String] = []

    /// Folder-import names for the same counts.
    var duplicates: Int {
        get { alreadyPresent }
        set { alreadyPresent = newValue }
    }
    var attachments: Int {
        get { attachmentsAdded }
        set { attachmentsAdded = newValue }
    }

    var otherItemsAdded: Int { archive.inserted + archive.settingsAdded + archive.tagColorsApplied }
    var hasProblems: Bool { failure != nil || attachmentsFailed > 0 || archive.failed > 0 }

    var summary: String {
        if let failure { return failure }
        var head: String
        if added == 0 && otherItemsAdded == 0 {
            head = "Nothing new to import (\(alreadyPresent) already in your journal)"
        } else {
            head = "Imported \(added) \(added == 1 ? "entry" : "entries")"
            if otherItemsAdded > 0 {
                head += " and \(otherItemsAdded) other \(otherItemsAdded == 1 ? "item" : "items") (notebooks, templates, check-ins, settings)"
            }
            if alreadyPresent > 0 { head += ", skipped \(alreadyPresent) already present" }
        }
        var problems: [String] = []
        if attachmentsFailed > 0 {
            problems.append("\(attachmentsFailed) \(attachmentsFailed == 1 ? "attachment" : "attachments") couldn't be saved")
        }
        if archive.failed > 0 {
            problems.append("\(archive.failed) other \(archive.failed == 1 ? "item" : "items") couldn't be restored")
        }
        if !problems.isEmpty { head += " — " + problems.joined(separator: ", ") }
        return head
    }
}
