import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Import glue
//
// Each importer reads its source (`ImportSources`, `ImportPipeline.pending`)
// and hands the pending entries to `ImportPipeline.run` (Data/, no view
// model). This file adds only the view-model glue: flush the editor first,
// reload, reload notebooks/templates, invalidate Spotlight, pickers,
// confirmations and the toast.

extension JournalViewModel {
    /// Every importer returns the pipeline's one report type.
    typealias ImportReport = JournalImportReport
    typealias FolderImportReport = JournalImportReport
    typealias AppleJournalImportPreview = ImportSources.AppleJournalImportPreview

    /// Every stored entry, trashed included; nil when the read looks failed
    /// (see `ImportPipeline.storedEntries`).
    func allStoredEntries() -> [JournalEntry]? {
        ImportPipeline.storedEntries(db)
    }

    /// Title + creation time at whole-second precision (`ImportPipeline.dupKey`).
    static func dupKey(title: String, createdAt: Date) -> String {
        ImportPipeline.dupKey(title: title, createdAt: createdAt)
    }

    /// Splits raw markdown into a title and body: a leading `# Heading` wins,
    /// otherwise the filename is the title.
    static func parseMarkdownImport(text: String, fallbackTitle: String) -> (title: String, body: String) {
        OmegaCore.parseMarkdownImport(text: text, fallbackTitle: fallbackTitle)
    }

    nonisolated static func openAppleJournalExport(at url: URL) -> (layout: AppleJournalLayout, read: (String) -> Data?)? {
        ImportSources.openAppleJournalExport(at: url)
    }

    /// The shared glue around `ImportPipeline.run`. nil = the stored journal
    /// couldn't be read safely, so nothing was attempted.
    private func runImport(_ items: [PendingImport], archive: JournalArchive? = nil) -> ImportPipeline.Outcome? {
        guard let stored = allStoredEntries() else { return nil }
        flushBeforeImmediateMutation()
        let outcome = ImportPipeline.run(items, into: db, known: stored, archive: archive)
        if outcome.report.otherItemsAdded > 0 {
            loadOrganizationState()
            loadTemplates()
        }
        // Bulk change: the next Spotlight pass rebuilds instead of diffing.
        if outcome.report.added > 0 { spotlight.invalidate() }
        reload()
        // Other windows on this journal see the imported rows too.
        if outcome.report.added > 0 || outcome.report.otherItemsAdded > 0 { reloadPeers() }
        return outcome
    }

    private static func unreadableJournalReport() -> JournalImportReport {
        var report = JournalImportReport()
        report.failure = ImportPipeline.Failure.unreadableJournal.message
        return report
    }

    // MARK: Records (Day One, Apple Journal, notes folders)

    /// Imports parsed records as new (never hidden) entries, de-duplicating
    /// against the whole stored journal by source id and title+timestamp.
    /// `attachmentRoot` resolves relative attachment paths. No toast — the
    /// source-specific caller reports.
    @discardableResult
    func importRecords(_ records: [ImportedEntry], attachmentRoot: URL?, extraTag: String) -> FolderImportReport {
        importItems(ImportSources.items(records, attachmentRoot: attachmentRoot, extraTag: extraTag))
    }

    private func importItems(_ items: [PendingImport]) -> FolderImportReport {
        runImport(items)?.report ?? Self.unreadableJournalReport()
    }

    private func toast(_ report: FolderImportReport, noun: String, note: String? = nil) {
        if let failure = report.failure {
            showToast(failure, isError: true); return
        }
        guard report.added > 0 || report.duplicates > 0 else {
            showToast("No \(noun) found to import", isError: true); return
        }
        var parts = [report.added == 0 ? "Nothing new to import" : "Imported \(report.added) \(Plural.word(report.added, "entry", "entries"))"]
        if report.attachments > 0 { parts.append("\(report.attachments) \(Plural.word(report.attachments, "attachment"))") }
        if report.attachmentsFailed > 0 {
            parts.append("\(report.attachmentsFailed) \(Plural.word(report.attachmentsFailed, "attachment")) couldn't be saved")
        }
        if report.duplicates > 0 { parts.append("\(report.duplicates) already present") }
        if !report.skipped.isEmpty { parts.append("\(report.skipped.count) skipped") }
        if let note { parts.append(note) }
        showToast(parts.joined(separator: " · "),
                  isError: !report.skipped.isEmpty || note != nil || report.attachmentsFailed > 0)
    }

    /// Day One "Export → JSON" (the `.json` file or its unzipped folder). See
    /// `ImportSources.readDayOne` for the sandbox photo-folder flow.
    @discardableResult
    func importDayOneJSON(from url: URL,
                          isSandboxed: Bool = AppEnvironment.isSandboxed,
                          canReadPhotosFolder: (URL) -> Bool = DayOneSandboxImport.folderIsReadable,
                          askForPhotoFolder: ((URL) -> URL?)? = nil) -> FolderImportReport {
        switch ImportSources.readDayOne(from: url, isSandboxed: isSandboxed, canReadPhotosFolder: canReadPhotosFolder,
                                        askForPhotoFolder: askForPhotoFolder) {
        case .failure(let message):
            showToast(message, isError: true)
            return FolderImportReport()
        case let .records(records, root, photosSkipped, unreadable):
            var report = importRecords(records, attachmentRoot: root, extraTag: "dayone")
            if unreadable > 0 { report.skipped = Array(repeating: "entry", count: unreadable) }
            toast(report, noun: "Day One entries",
                  note: photosSkipped && report.added > 0 ? "photos not imported (choose the export folder to include them)" : nil)
            return report
        }
    }

    /// Recursively imports `.md`/`.markdown`/`.txt` files (Obsidian vault or
    /// any notes folder) — `ImportSources.readNotesFolder`.
    @discardableResult
    func importNotesFolder(from root: URL) -> FolderImportReport {
        guard let read = ImportSources.readNotesFolder(root) else {
            showToast("Couldn't read that folder", isError: true)
            return FolderImportReport()
        }
        var report = importRecords(read.records, attachmentRoot: root, extraTag: "imported")
        report.skipped = read.skipped
        toast(report, noun: "notes")
        return report
    }

    // MARK: Apple Journal

    /// Parses the export and counts what is new. Nothing is written.
    func previewAppleJournal(_ result: AppleJournalImportResult) -> AppleJournalImportPreview? {
        guard let stored = allStoredEntries() else { return nil }
        return ImportSources.appleJournalPreview(result, stored: stored)
    }

    /// Apple Journal (iPhone/iPad/Mac) export → new entries tagged #apple-journal.
    ///
    /// `confirm` sees the preview first; returning false cancels with nothing
    /// written. Entries are never hidden; places are kept in the entry's
    /// place stamp; photos, videos and audio become encrypted attachments.
    /// Everything is written in one transaction (rolled back on failure), and a
    /// re-import of the same export adds nothing.
    @discardableResult
    func importAppleJournal(from url: URL, calendar: Calendar = .current,
                            confirm: ((AppleJournalImportPreview) -> Bool)? = nil) -> FolderImportReport {
        guard let export = ImportSources.openAppleJournalExport(at: url) else {
            showToast("That isn't an Apple Journal export. Choose the AppleJournalEntries folder or its .zip file.", isError: true)
            return FolderImportReport()
        }
        let result = AppleJournalImport.records(layout: export.layout, read: export.read, calendar: calendar,
                                                headerLocales: [Locale.current, Locale.autoupdatingCurrent])
        guard !result.entries.isEmpty else {
            showToast("No entries found in that Apple Journal export", isError: true)
            return FolderImportReport()
        }
        guard let preview = previewAppleJournal(result) else {
            showToast(ImportPipeline.Failure.unreadableJournal.message, isError: true)
            return FolderImportReport()
        }
        if let confirm, !confirm(preview) { return FolderImportReport() }
        var report = importItems(ImportSources.appleJournalItems(result, read: export.read))
        if result.skipped > 0 { report.skipped = Array(repeating: "page", count: result.skipped) }
        toast(report, noun: "Apple Journal entries")
        return report
    }

    /// Standard confirmation sheet for `importAppleJournal(confirm:)`.
    static func confirmAppleJournalImport(_ preview: AppleJournalImportPreview) -> Bool {
        let alert = NSAlert()
        if preview.new == 0 {
            alert.messageText = "Everything in this export is already in your journal"
            alert.informativeText = preview.summary
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return false
        }
        alert.messageText = "Import \(preview.new) \(Plural.word(preview.new, "entry", "entries")) from Apple Journal?"
        alert.informativeText = "This export has " + preview.summary
            + " New entries are tagged #apple-journal so you can find them later."
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Full flow for a Settings/menu button: pick the export (folder or .zip),
    /// show the preview, then import.
    func chooseAndImportAppleJournal() {
        let panel = NSOpenPanel()
        panel.title = "Import from Apple Journal"
        panel.message = "In Journal, choose File › Export (on iPhone: … › Export), then pick the AppleJournalEntries folder or its .zip file."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importAppleJournal(from: url, confirm: Self.confirmAppleJournalImport)
    }

    // MARK: JSON archives (.json / .ojenc)

    /// Imports entries from a previously exported JSON file. Returns the number added.
    /// Existing ids (active, archived, hidden OR trashed) are never overwritten.
    @discardableResult
    func importJSON(from url: URL) -> Int {
        importArchiveFile(url).added
    }

    /// Imports a JSON export already in memory (`.ojenc` imports pass the
    /// decrypted bytes). Returns the number added.
    @discardableResult
    func importJSON(data: Data) -> Int {
        importArchive(data: data).added
    }

    /// Opens a passphrase-protected `.ojenc` export (or plain JSON) and imports it.
    /// The decrypted JSON is decoded in memory: it carries every entry body
    /// (hidden ones too), revisions and attachments, so it must never be
    /// written to a temp file a crash could leave behind.
    @discardableResult
    func importEncryptedExport(from url: URL, passphrase: String) -> Int {
        let plain: Data
        do {
            let raw = try Data(contentsOf: url)
            plain = try PassphraseVault.open(raw, passphrase: passphrase)
        } catch {
            showToast(error.localizedDescription, isError: true)
            return 0
        }
        return importJSON(data: plain)
    }

    /// Reads and imports a JSON export (`importJSON(from:)` with the report).
    @discardableResult
    func importArchiveFile(_ url: URL, toast: Bool = true) -> JournalImportReport {
        guard let data = try? Data(contentsOf: url) else {
            var report = JournalImportReport()
            report.failure = "Import failed: couldn't read “\(url.lastPathComponent)”."
            if toast { showToast(report.summary, isError: true) }
            return report
        }
        return importArchive(data: data, toast: toast)
    }

    /// Imports a JSON export held in memory: entries (kept hidden / archived /
    /// trashed as exported, with attachments and version history) and, for v7
    /// files, the archive section, in one transaction — a failure leaves the
    /// journal untouched. Existing ids and local rows/settings are never
    /// overwritten, so importing the same file twice adds nothing.
    @discardableResult
    func importArchive(data: Data, toast: Bool = true) -> JournalImportReport {
        let report: JournalImportReport
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let export = try decoder.decode(ExportManager.JSONExport.self, from: data)
            report = runImport(export.entries.map(ImportPipeline.pending(from:)), archive: export.archive)?.report
                ?? Self.unreadableJournalReport()
        } catch {
            var failed = JournalImportReport()
            failed.failure = "Import failed: \(error.localizedDescription)"
            report = failed
        }
        if toast { showToast(report.summary, isError: report.hasProblems) }
        return report
    }

    // MARK: Markdown files

    /// Imports markdown files, one entry per file. Returns the number added.
    @discardableResult
    func importMarkdown(from urls: [URL]) -> Int {
        importMarkdownFiles(urls).added
    }

    /// Markdown import with the skipped/duplicate breakdown.
    @discardableResult
    func importMarkdownReport(from urls: [URL]) -> ImportReport {
        importMarkdownFiles(urls)
    }

    /// Markdown import in ONE transaction (`ImportPipeline.run`): either every
    /// new file lands or none does (a failed commit is reported, not counted).
    @discardableResult
    func importMarkdownFiles(_ urls: [URL], toast: Bool = true) -> ImportReport {
        var items: [PendingImport] = []
        var unreadable: [String] = []
        for url in urls {
            if let item = ImportPipeline.pending(fromMarkdownFile: url) { items.append(item) } else { unreadable.append(url.lastPathComponent) }
        }
        guard let outcome = runImport(items) else {
            if toast { showToast(ImportPipeline.Failure.unreadableJournal.message, isError: true) }
            var report = ImportReport()
            report.skipped = urls.map(\.lastPathComponent)
            return report
        }
        var report = outcome.report
        report.skipped = unreadable
        if outcome.failure != nil {
            if toast { showToast("Import failed and was rolled back — no markdown files were added", isError: true) }
            report.skipped.append(contentsOf: outcome.attempted.map(\.title))
            return report
        }
        if toast {
            var parts: [String] = []
            parts.append(report.added == 0 ? "No markdown files imported" : "Imported \(report.added) markdown \(Plural.word(report.added, "file"))")
            if report.duplicates > 0 { parts.append("\(report.duplicates) already imported") }
            if !report.skipped.isEmpty {
                let names = report.skipped.prefix(3).joined(separator: ", ")
                parts.append("\(report.skipped.count) unreadable (\(names)\(report.skipped.count > 3 ? "…" : ""))")
            }
            showToast(parts.joined(separator: " · "), isError: !report.skipped.isEmpty)
        }
        return report
    }
}
