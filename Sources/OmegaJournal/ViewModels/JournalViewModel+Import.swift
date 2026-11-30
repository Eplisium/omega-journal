import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Import

    struct ImportReport: Equatable {
        var added = 0
        var duplicates = 0
        var skipped: [String] = []
    }

    /// Every stored entry, trashed included. Returns nil when the read looks
    /// failed (row count disagrees with COUNT(*)) so callers never treat an
    /// unreadable database as an empty one and re-insert over real data.
    func allStoredEntries() -> [JournalEntry]? {
        let stored = db.fetchAllEntriesForExport()
        let expected = db.entryCount(scope: .all) + db.entryCount(scope: .trashed)
        return stored.count == expected ? stored : nil
    }

    /// Title + creation time at WHOLE-second precision: text formats (markdown front
    /// matter, older exports) may round-trip timestamps without sub-second digits.
    static func dupKey(title: String, createdAt: Date) -> String {
        "\(title)\u{1}\(Int(createdAt.timeIntervalSince1970.rounded(.down)))"
    }

    /// Imports entries from a previously exported JSON file. Returns the number added.
    /// Existing ids (active, archived, hidden OR trashed) are never overwritten.
    /// Same path as the import panel (`importArchiveFile`): archive tables,
    /// attachments and revisions land with an honest, counted report.
    @discardableResult
    func importJSON(from url: URL) -> Int {
        importArchiveFile(url).added
    }

    /// Splits raw markdown into a title and body: a leading `# Heading` wins,
    /// otherwise the filename is the title. Pure, so it can be tested directly.
    static func parseMarkdownImport(text: String, fallbackTitle: String) -> (title: String, body: String) {
        OmegaCore.parseMarkdownImport(text: text, fallbackTitle: fallbackTitle)
    }

    /// Imports markdown files, one entry per file. Returns the number added;
    /// use `importMarkdownReport` for the skipped/duplicate breakdown.
    @discardableResult
    func importMarkdown(from urls: [URL]) -> Int {
        importMarkdownReport(from: urls).added
    }

    /// Markdown import with the skipped/duplicate breakdown, in one
    /// transaction (`importMarkdownFiles`).
    @discardableResult
    func importMarkdownReport(from urls: [URL]) -> ImportReport {
        importMarkdownFiles(urls)
    }
}
