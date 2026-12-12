import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Settings: Data pane

extension SettingsView {
    func exportCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "JSON is a complete archive — entries, attachments, version history, notebooks, templates, check-ins, habits, tag colours and settings — you can import again later. Markdown and PDF are for reading or sharing and leave Trash out."
        ) {
            HStack(spacing: 8) {
                SettingsPillButton(title: "Markdown", icon: "arrow.down.doc") {
                    ImportExportPanels.exportMarkdown(vm: vm)
                }
                SettingsPillButton(title: "JSON", icon: "curlybraces") {
                    ImportExportPanels.exportJSON(vm: vm)
                }
                SettingsPillButton(title: "PDF", icon: "doc.richtext") {
                    ImportExportPanels.exportPDF(vm: vm)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
        }
    }

    func importCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Accepts a JSON archive exported from Omega Journal, or a set of Markdown files. Nothing already in your journal is overwritten, so importing the same file twice adds nothing new."
        ) {
            HStack {
                SettingsPillButton(title: "Import Entries…", icon: "tray.and.arrow.down") {
                    ImportExportPanels.showImportPanel(vm: vm)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
        }
    }

    func storageCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            SettingsValueRow(title: "Entries", value: "\(vm.entries.count)")
            SettingsRowDivider()
            SettingsValueRow(title: "Archived", value: "\(vm.archivedEntries.count)")
            SettingsRowDivider()
            SettingsValueRow(title: "In Trash", value: "\(vm.trashedEntries.count)")
            SettingsRowDivider()
            SettingsValueRow(title: "Total words", value: vm.totalWordCount.formatted())
            SettingsRowDivider()
            // The journal this window actually uses (a relocated or test
            // database lives elsewhere — never point at a hard-coded folder).
            // Inside the App Sandbox NSHomeDirectory() is the container, which
            // would print the container's folder as "~/Library/…". Abbreviate
            // against the REAL home so the shown path is the real on-disk one.
            SettingsRow(
                title: "Journal location",
                subtitle: .verbatim(SettingsStorageLocation.displayFolder(
                    forDatabasePath: vm.journalDatabaseURL.path, home: AppEnvironment.realHomeDirectory.path))
            ) {
                SettingsPillButton(title: "Show in Finder", icon: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([vm.journalDatabaseURL])
                }
            }
            // Only the sandboxed (App Store) build has a separate journal to
            // import from; in the direct build the earlier folder IS this
            // journal (or the container one is picked up automatically).
            if AppEnvironment.isSandboxed {
                SettingsRowDivider()
                SettingsRow(
                    title: "Import journal from an earlier version",
                    subtitle: "Brings in the journal from the version downloaded from GitHub. Works while this journal has no entries; notebooks, templates and settings made here are replaced, and a copy is kept in Backups as \"Before import\"."
                ) {
                    SettingsPillButton(title: "Import…", icon: "tray.and.arrow.down") {
                        vm.chooseAndImportLegacyJournal()
                    }
                }
            }
        }
    }

    func emptyTrashCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            SettingsRow(
                title: "Empty Trash",
                subtitle: .verbatim(EmptyTrashCopy.cardSubtitle(count: vm.trashedEntries.count,
                                                                notebookName: vm.activeJournal?.name))
            ) {
                SettingsPillButton(title: "Empty Trash", icon: "trash", destructive: true) {
                    showEmptyTrashConfirmation = true
                }
            }
        }
    }
}
