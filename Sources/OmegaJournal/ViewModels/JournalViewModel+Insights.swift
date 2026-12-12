import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Insights

    /// One heatmap day: entry count, moods and up to three titles (newest
    /// first). Equatable so heatmap and Insights sections can skip redraws.
    nonisolated struct DayInfo: Equatable, Sendable {
        let date: Date
        let count: Int
        let moods: [Mood]
        let titles: [String]
    }

    // MARK: - On This Day

    /// The privacy-aware memory surface used by Today and reflection pages.
    /// Reads the reflective (through-today) scope, never `calendarEntries`, so
    /// a future-dated entry can't surface as a memory.
    var reflectiveOnThisDay: [JournalEntry] {
        reflectiveOnThisDay(relativeTo: Date())
    }

    func reflectiveOnThisDay(relativeTo reference: Date, calendar: Calendar = .current) -> [JournalEntry] {
        Self.onThisDay(in: reflectiveEntries(relativeTo: reference), reference: reference, calendar: calendar)
    }

    /// Entries on `reference`'s month/day in earlier years, newest first (a
    /// future-dated entry on the same month/day is not a memory). On
    /// Feb 28 of a non-leap year, Feb 29 memories are included too.
    nonisolated static func onThisDay(in source: [JournalEntry], reference: Date = Date(),
                                      calendar cal: Calendar = .current) -> [JournalEntry] {
        let thisYear = cal.component(.year, from: reference)
        return source.filter { e in
            cal.component(.year, from: e.createdAt) < thisYear
                && OnThisDayGrouping.isSameMonthDay(e.createdAt, as: reference, calendar: cal)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - Attachments

    /// Stores `data` as an attachment of `entry`. Returns the saved attachment
    /// (nil, with an error toast, when the save failed). Its `filename` may
    /// differ from `filename`: it is sanitized and made unique within the
    /// entry, so anything that references the file (inline image refs) must
    /// use the returned name.
    @discardableResult
    func addAttachment(to entry: JournalEntry, data: Data, filename: String, mimeType: String) -> Attachment? {
        guard let attachment = db.saveAttachment(entryId: entry.id, data: data, filename: filename, mimeType: mimeType) else {
            showToast("Couldn't attach \(filename)", isError: true)
            return nil
        }
        updateAttachments(ofEntry: entry.id) { $0.append(attachment) }
        showToast("Attached \(attachment.filename)")
        return attachment
    }

    func deleteAttachment(_ attachment: Attachment) {
        db.deleteAttachment(id: attachment.id)
        updateAttachments(ofEntry: attachment.entryId) { $0.removeAll { $0.id == attachment.id } }
    }

    /// Applies an attachment change to every collection that can hold the
    /// entry: archived, hidden and trashed readers/editors and search rows
    /// resolve from their own copies, not from `entries`. Only collections
    /// that contain the entry are written (Observation notifies on every set).
    private func updateAttachments(ofEntry id: String, _ change: (inout [Attachment]) -> Void) {
        for list in [\JournalViewModel.entries, \.archivedEntries, \.hiddenEntries, \.trashedEntries] {
            if let i = self[keyPath: list].firstIndex(where: { $0.id == id }) { change(&self[keyPath: list][i].attachments) }
        }
        if let i = searchResults?.firstIndex(where: { $0.id == id }) { change(&searchResults![i].attachments) }
    }
}
