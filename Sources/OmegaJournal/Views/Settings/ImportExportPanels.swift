import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Import / Export Panels
//
// The original `ExportManager.showExportPanel` returned a status string from inside
// `panel.begin`'s async completion handler, so it always returned "". These helpers use
// `runModal()` and report the outcome through the view model's toast instead.
// Export writes run inside `save(vm:suggested:type:write:)`, which catches every thrown
// error and shows it as an error toast — nothing thrown in these Tasks is dropped.

@MainActor
enum ImportExportPanels {

    // MARK: Export

    static func exportMarkdown(vm: JournalViewModel) {
        // swiftlint:disable:next unhandled_throwing_task - the only `try` is in save()'s write closure; save() catches and shows it
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            guard !readingExportEntries(entries).isEmpty else {
                vm.showToast("Nothing to export — the journal is empty", isError: true)
                return
            }
            save(vm: vm, suggested: "OmegaJournal-\(stamp()).md", type: .plainText, omittedHidden: omitted) { url in
                try writeMarkdownExport(entries, to: url)
            }
        }
    }

    static func exportJSON(vm: JournalViewModel) {
        // swiftlint:disable:next unhandled_throwing_task - the only `try` is in save()'s write closure; save() catches and shows it
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            guard !entries.isEmpty else {
                vm.showToast("Nothing to export — the journal is empty", isError: true)
                return
            }
            // The complete archive: entries + attachments + history + notebooks,
            // templates, check-ins, habits and settings, with an honest summary.
            guard let url = chooseSaveURL(suggested: "OmegaJournal-\(stamp()).json", type: .json) else { return }
            do {
                let report = try ExportManager.exportFullArchiveJSON(entries, to: url, db: vm.db, omittedHidden: omitted)
                vm.showToast(report.summary + " → \(url.lastPathComponent)", isError: !report.isComplete)
            } catch { showExportError(error, url: url, vm: vm) }
        }
    }

    @MainActor
    static func exportPDF(vm: JournalViewModel) {
        // swiftlint:disable:next unhandled_throwing_task - the only `try` is in save()'s write closure; save() catches and shows it
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            guard !readingExportEntries(entries).isEmpty else {
                vm.showToast("Nothing to export — the journal is empty", isError: true)
                return
            }
            save(vm: vm, suggested: "OmegaJournal-\(stamp()).pdf", type: .pdf, omittedHidden: omitted) { url in
                try writePDFExport(entries, to: url)
            }
        }
    }

    /// Reading/sharing copies (single Markdown file, PDF book, Markdown folder,
    /// HTML site) leave Trash out: a user who trashed an entry to keep it out
    /// of what they share must not find it printed. Only the backups (JSON,
    /// encrypted) carry the full set, Trash included (`fullExportEntries`).
    static func readingExportEntries(_ entries: [JournalEntry]) -> [JournalEntry] {
        entries.filter { !$0.isTrashed }
    }

    static func writeMarkdownExport(_ entries: [JournalEntry], to url: URL) throws {
        try ExportManager.exportMarkdown(readingExportEntries(entries), to: url)
    }

    static func writePDFExport(_ entries: [JournalEntry], to url: URL) throws {
        try ExportManager.exportPDF(readingExportEntries(entries), to: url)
    }

    /// Unlocks hidden entries for a full export; if auth is cancelled, hidden
    /// entries are omitted. Includes archived and trashed entries so backups
    /// capture the complete lifecycle state.
    /// Returns the entries plus how many hidden entries were left out.
    /// Every stored entry in EVERY notebook (active, archived, hidden and trashed),
    /// read from the database — `vm.entries` & co. are filtered to the active notebook.
    static func fullExportEntries(vm: JournalViewModel) -> [JournalEntry] {
        var all = vm.db.fetchAllEntriesForExport()
        var seen = Set<String>()
        all.removeAll { !seen.insert($0.id).inserted }
        return all
    }

    private static func entriesForExport(vm: JournalViewModel) async -> (entries: [JournalEntry], omittedHidden: Int) {
        let all = fullExportEntries(vm: vm)
        let hasHidden = all.contains(where: \.isHidden)
        if hasHidden && !BiometricAuth.shared.isAuthenticated {
            if await BiometricAuth.shared.authenticate() {
                return (all, 0)
            }
            let visible = all.filter { !$0.isHidden }
            return (visible, all.count - visible.count)
        }
        return (all, 0)
    }

    // MARK: Phase 5 exports

    /// Passphrase-protected full export (.ojenc).
    static func exportEncrypted(vm: JournalViewModel, passphrase: String) {
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            guard !entries.isEmpty else { vm.showToast("Nothing to export — the journal is empty", isError: true); return }
            let panel = NSSavePanel()
            panel.title = "Encrypted Export"
            panel.nameFieldStringValue = "OmegaJournal-\(stamp()).\(ExportManager.encryptedExtension)"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let report = try ExportManager.exportFullArchiveEncrypted(entries, to: url, passphrase: passphrase,
                                                                         db: vm.db, omittedHidden: omitted)
                vm.showToast("Encrypted export saved: " + report.summary, isError: !report.isComplete)
            } catch { showExportError(error, url: url, vm: vm) }
        }
    }

    private static func chooseFolder(_ message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func exportMarkdownFolder(vm: JournalViewModel) {
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            let live = readingExportEntries(entries)
            guard !live.isEmpty else { vm.showToast("Nothing to export", isError: true); return }
            guard let parent = chooseFolder("Choose where to create the “Omega Journal Markdown” folder.", prompt: "Export Here") else { return }
            let dir = parent.appendingPathComponent("Omega Journal Markdown \(stamp())", isDirectory: true)
            do {
                let n = try ExportManager.exportMarkdownFolder(live, to: dir, attachmentData: { vm.db.readAttachmentData($0) })
                vm.showToast("Exported \(n) markdown files" + (omitted > 0 ? " — \(omitted) hidden not included" : ""), isError: omitted > 0)
                NSWorkspace.shared.activateFileViewerSelecting([dir])
            } catch { vm.showToast("Export failed: \(error.localizedDescription)", isError: true) }
        }
    }

    static func exportHTMLSite(vm: JournalViewModel) {
        Task {
            let (entries, omitted) = await entriesForExport(vm: vm)
            let live = readingExportEntries(entries)
            guard !live.isEmpty else { vm.showToast("Nothing to export", isError: true); return }
            guard let parent = chooseFolder("Choose where to create the website folder.", prompt: "Export Here") else { return }
            let dir = parent.appendingPathComponent("Omega Journal Site \(stamp())", isDirectory: true)
            do {
                let n = try ExportManager.exportHTMLSite(live, to: dir, attachmentData: { vm.db.readAttachmentData($0) })
                vm.showToast("Exported \(n) pages — open index.html" + (omitted > 0 ? " (\(omitted) hidden not included)" : ""), isError: omitted > 0)
                NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent("index.html")])
            } catch { vm.showToast("Export failed: \(error.localizedDescription)", isError: true) }
        }
    }

    /// Themed PDF of the selected entry (asks for authentication first when hidden).
    @MainActor
    static func exportEntryPDF(vm: JournalViewModel) {
        guard let entry = vm.selectedEntry else { vm.showToast("No entry selected", isError: true); return }
        // swiftlint:disable:next unhandled_throwing_task - the only `try` is in save()'s write closure; save() catches and shows it
        Task {
            if entry.isHidden, !(await BiometricAuth.shared.authenticate()) { return }
            let safeName = entry.displayTitle.replacingOccurrences(of: "/", with: "-").prefix(60)
            save(vm: vm, suggested: "\(safeName).pdf", type: .pdf) { url in
                try ExportManager.exportEntryPDF(entry, to: url, accent: NSColor(ThemeManager.shared.accentColor))
            }
        }
    }

    // MARK: Phase 5 imports

    static func importDayOne(vm: JournalViewModel) {
        let panel = NSOpenPanel()
        panel.message = "Choose your unzipped Day One export folder (includes photos), or just its .json file."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.json, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vm.importDayOneJSON(from: url, askForPhotoFolder: askForDayOnePhotoFolder)
    }

    /// Sandboxed builds only get the one `.json` file the user picked. When its entries
    /// have photos, ask for the export folder so the `photos/` folder can be read too.
    private static func askForDayOnePhotoFolder(suggested: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Include Day One Photos"
        panel.message = "These Day One entries have photos, kept in the “photos” folder next to the .json file. To import them too, choose that export folder. Click Cancel to import the text only."
        panel.prompt = "Include Photos"
        panel.directoryURL = suggested
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func importNotesFolder(vm: JournalViewModel) {
        guard let url = chooseFolder("Choose an Obsidian vault or a folder of .md / .txt notes.", prompt: "Import") else { return }
        vm.importNotesFolder(from: url)
    }

    static func importEncrypted(vm: JournalViewModel, passphrase: String) {
        let panel = NSOpenPanel()
        panel.message = "Choose an encrypted Omega Journal export (.ojenc)."
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vm.importEncryptedExport(from: url, passphrase: passphrase)
    }

    /// Exports only the currently selected entry. Every caller (menu ⌃⌘E,
    /// reader More menu) goes through here, so the hidden-entry auth gate lives
    /// here too: a locked hidden entry is never written out without Touch ID or
    /// the account password.
    static func exportCurrentEntry(vm: JournalViewModel) {
        guard let entry = vm.selectedEntry else {
            vm.showToast("No entry selected", isError: true)
            return
        }
        // swiftlint:disable:next unhandled_throwing_task - the only `try` is in save()'s write closure; save() catches and shows it
        Task { @MainActor in
            guard await vm.revealIfNeeded(entry) else { return }
            // Re-read after unlocking so the export uses the revealed entry.
            let entry = vm.entry(id: entry.id) ?? entry
            let safeName = entry.displayTitle
                .replacingOccurrences(of: "/", with: "-")
                .prefix(60)
            save(vm: vm, suggested: "\(safeName).md", type: .plainText) { url in
                try ExportManager.exportMarkdown([entry], to: url)
            }
        }
    }

    /// Asks where to save; nil when cancelled.
    private static func chooseSaveURL(suggested: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export Journal"
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func showExportError(_ error: Error, url: URL, vm: JournalViewModel) {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteNoPermission {
            vm.showToast("Export failed: “\(url.deletingLastPathComponent().lastPathComponent)” is not writable. Try your Documents or Desktop folder.", isError: true)
        } else {
            vm.showToast("Export failed: \(error.localizedDescription)", isError: true)
        }
    }

    @MainActor
    private static func save(vm: JournalViewModel, suggested: String, type: UTType, omittedHidden: Int = 0, write: @escaping (URL) throws -> Void) {
        let panel = NSSavePanel()
        panel.title = "Export Journal"
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        guard panel.runModal() == .OK, let url = panel.url else { return } // cancelled — no toast
        do {
            try write(url)
            if omittedHidden > 0 {
                vm.showToast("Exported to \(url.lastPathComponent) — \(omittedHidden) hidden \(omittedHidden == 1 ? "entry was" : "entries were") NOT included (authentication cancelled)", isError: true)
            } else {
                vm.showToast("Exported to \(url.lastPathComponent)")
            }
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            vm.showToast("Export failed: “\(url.deletingLastPathComponent().lastPathComponent)” is not writable. Try your Documents or Desktop folder.", isError: true)
        } catch {
            vm.showToast("Export failed: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: Import

    @MainActor
    static func showImportPanel(vm: JournalViewModel) {
        let panel = NSOpenPanel()
        panel.title = "Import Entries"
        panel.message = "Choose a JSON backup or one or more markdown files."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json, .plainText, UTType(filenameExtension: "md") ?? .plainText]

        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        let jsonURLs = urls.filter { $0.pathExtension.lowercased() == "json" }
        let mdURLs = urls.filter { ["md", "markdown", "txt"].contains($0.pathExtension.lowercased()) }

        // Each JSON file reports exactly what landed (entries, other items,
        // attachments that couldn't be saved); Markdown files import in one
        // transaction — all or nothing.
        for url in jsonURLs { vm.importArchiveFile(url) }
        if !mdURLs.isEmpty { vm.importMarkdownFiles(mdURLs) }
        let ignored = urls.count - jsonURLs.count - mdURLs.count
        if ignored > 0, !(jsonURLs.isEmpty && mdURLs.isEmpty) {
            vm.showToast("\(ignored) unsupported \(ignored == 1 ? "file was" : "files were") ignored", isError: true)
        }
        if jsonURLs.isEmpty && mdURLs.isEmpty {
            vm.showToast("No importable files selected", isError: true)
        }
    }

    private static func stamp() -> String {
        DateFormatters.dayStamp.string(from: Date())
    }
}
