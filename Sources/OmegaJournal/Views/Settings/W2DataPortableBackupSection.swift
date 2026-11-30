import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OmegaJournalCore

// MARK: - Portable backup controls (Settings › Data & Backups › Backups)

/// User-facing copy for portable backups (pure, tested).
enum W2DataBackupCopy {
    static let portableTitle = "Portable backup"
    static let portableSubtitle = "One file with every entry, attachment, notebook, check-in and setting, locked with a passphrase you choose. Restore it on this or any other Mac."
    static let createTitle = "Create Portable Backup"
    static let restoreTitle = "Restore Portable Backup"
    static let createFootnote = "Use at least 8 characters. There is no way to recover a forgotten passphrase — without it the backup can't be opened."
    static let restoreFootnote = "Your current journal is snapshotted first (kept in backups as “Before restore”), then replaced by the backup. Nothing changes if the passphrase is wrong or the file is damaged."
    static let minimumPassphraseLength = 8

    static let backupsFootnote = "Daily backups are encrypted with this Mac's Keychain key and kept 7 days, 4 weeks and 12 months back; “Back up now” copies are kept separately (last 10). They hold entries, tags, notebooks and check-ins but not attachment files, and only open on this Mac — use a portable backup to move a journal or keep a copy that includes attachments."

    /// Why a create-passphrase pair can't be used yet (nil = OK).
    static func createProblem(passphrase: String, confirm: String) -> String? {
        if passphrase.count < minimumPassphraseLength { return "Use at least \(minimumPassphraseLength) characters" }
        if confirm != passphrase { return "Passphrases don't match" }
        return nil
    }

    static func created(_ manifest: W2DataPortableBackup.Manifest, file: String) -> String {
        var text = "Saved “\(file)”: \(manifest.entryCount) \(manifest.entryCount == 1 ? "entry" : "entries"), \(manifest.attachmentCount) \(manifest.attachmentCount == 1 ? "attachment" : "attachments")."
        if manifest.missingAttachments > 0 {
            text += " \(manifest.missingAttachments) attachment \(manifest.missingAttachments == 1 ? "file was" : "files were") missing or unreadable and not included."
        }
        return text
    }

    static func defaultFileName(now: Date = Date()) -> String {
        "OmegaJournal-\(DateFormatters.dayStamp.string(from: now)).\(W2DataPortableBackup.fileExtension)"
    }
}

struct W2DataPortableBackupSection: View {
    var vm: JournalViewModel
    /// Shows the outcome in the Backups card's status line; `true` = error.
    var report: (String, Bool) -> Void
    /// Called after a successful restore so the card can refresh its list.
    var didRestore: () -> Void

    private enum Mode: Identifiable {
        case create
        case restore(URL)
        var id: String {
            switch self { case .create: "create"; case .restore(let u): "restore:" + u.path }
        }
    }

    @State private var mode: Mode?
    @State private var working = false

    var body: some View {
        SettingsRow(title: W2DataBackupCopy.portableTitle, subtitle: W2DataBackupCopy.portableSubtitle) {
            HStack(spacing: 8) {
                Button("Create…") { mode = .create }
                Button("Restore…") { chooseRestoreFile() }
            }
            .disabled(working)
        }
        .sheet(item: $mode) { m in
            PassphraseSheet(isCreate: { if case .create = m { return true } else { return false } }(),
                            fileName: { if case .restore(let u) = m { return u.lastPathComponent } else { return nil } }(),
                            onCancel: { mode = nil },
                            onConfirm: { passphrase in
                                mode = nil
                                switch m {
                                case .create: create(passphrase: passphrase)
                                case .restore(let url): restore(url, passphrase: passphrase)
                                }
                            })
        }
    }

    private func chooseRestoreFile() {
        let panel = NSOpenPanel()
        panel.title = W2DataBackupCopy.restoreTitle
        panel.message = "Choose an Omega Journal portable backup (.\(W2DataPortableBackup.fileExtension))."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: W2DataPortableBackup.fileExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        mode = .restore(url)
    }

    private func create(passphrase: String) {
        let panel = NSSavePanel()
        panel.title = W2DataBackupCopy.createTitle
        panel.nameFieldStringValue = W2DataBackupCopy.defaultFileName()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vm.flushBeforeImmediateMutation()
        working = true
        report("Creating portable backup…", false)
        Task { @MainActor in
            defer { working = false }
            do {
                let manifest = try await vm.db.createPortableBackup(to: url, passphrase: passphrase)
                report(W2DataBackupCopy.created(manifest, file: url.lastPathComponent), manifest.missingAttachments > 0)
            } catch {
                report("Portable backup failed: \(error.localizedDescription)", true)
            }
        }
    }

    private func restore(_ url: URL, passphrase: String) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            report("Could not read “\(url.lastPathComponent)”.", true); return
        }
        vm.flushBeforeImmediateMutation()
        do {
            let result = try vm.db.restorePortableBackup(data, passphrase: passphrase)
            vm.reloadAfterRestore()
            CheckinStore.shared.reload()
            report(result.summary + ".", result.attachmentsFailed + result.missingAtBackup + result.unreadableValues > 0)
            didRestore()
        } catch {
            report(error.localizedDescription, true)
        }
    }
}

private struct PassphraseSheet: View {
    let isCreate: Bool
    let fileName: String?
    let onCancel: () -> Void
    let onConfirm: (String) -> Void
    private let theme = ThemeManager.shared
    @State private var passphrase = ""
    @State private var confirm = ""

    private var problem: String? {
        isCreate ? W2DataBackupCopy.createProblem(passphrase: passphrase, confirm: confirm)
                 : (passphrase.isEmpty ? "Enter the backup's passphrase" : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isCreate ? W2DataBackupCopy.createTitle : W2DataBackupCopy.restoreTitle).font(.headline)
            if let fileName { Text(fileName).font(.callout).foregroundColor(theme.secondaryTextColor) }
            Form {
                SecureField("Passphrase", text: $passphrase)
                if isCreate { SecureField("Repeat passphrase", text: $confirm) }
            }
            .formStyle(.columns)
            Text(isCreate ? W2DataBackupCopy.createFootnote : W2DataBackupCopy.restoreFootnote)
                .font(.caption).foregroundColor(theme.secondaryTextColor)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let problem, !passphrase.isEmpty {
                    Text(problem).font(.caption).foregroundColor(theme.warningColor)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(isCreate ? "Create…" : "Replace Journal", role: isCreate ? nil : .destructive) { onConfirm(passphrase) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
