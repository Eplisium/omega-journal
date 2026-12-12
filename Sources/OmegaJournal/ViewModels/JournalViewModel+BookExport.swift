import Foundation
import AppKit
import UniformTypeIdentifiers
import OmegaJournalCore

// MARK: - Book (EPUB) export flow
//
// The UI half of the EPUB export: gather the scope from the whole journal,
// ask to unlock when hidden entries are in it (leaving them out if that's
// cancelled), ask where to save, toast. `ExportManager.exportEPUB(_:to:…)`
// (Data/) stays pure: entries in, book file out.

extension JournalViewModel {
    func exportBook(scope: ExportManager.EPUBScope) {
        Task { @MainActor in
            var all = db.fetchAllEntriesForExport()
            var seen = Set<String>()
            all.removeAll { !seen.insert($0.id).inserted }
            let probe = ExportManager.epubEntries(all, scope: scope, includeHidden: true)
            var includeHidden = BiometricAuth.shared.isAuthenticated
            if probe.entries.contains(where: \.isHidden), !includeHidden {
                includeHidden = await BiometricAuth.shared.authenticate()
            }
            let (entries, omitted) = ExportManager.epubEntries(all, scope: scope, includeHidden: includeHidden)
            guard !entries.isEmpty else {
                showToast(omitted > 0 ? "Nothing to export — every entry here is hidden" : "Nothing to export", isError: true)
                return
            }
            let panel = NSSavePanel()
            panel.title = "Export Book"
            panel.message = "Save these entries as an EPUB book for Apple Books or any e-reader."
            panel.allowedContentTypes = [UTType(filenameExtension: "epub") ?? .data]
            panel.nameFieldStringValue = scope.bookTitle.replacingOccurrences(of: "/", with: "-") + ".epub"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let n = try ExportManager.exportEPUB(entries, to: url, title: scope.bookTitle,
                                                     attachmentData: { [db] in db.readAttachmentData($0) })
                showToast("Book saved with \(n) \(n == 1 ? "entry" : "entries")" + (omitted > 0 ? " — \(omitted) hidden not included" : ""),
                          isError: omitted > 0)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                showToast("Export failed: \(error.localizedDescription)", isError: true)
            }
        }
    }
}
