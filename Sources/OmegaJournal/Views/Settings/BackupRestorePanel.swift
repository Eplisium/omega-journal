import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Data safety settings (backup folder, restore, integrity, exports, imports, app lock)
//
// Each panel is one `SettingsCard` placed by `SettingsCatalog` (Privacy holds App
// Lock; Data holds the rest), so these share the look of every other settings card.

private struct PanelCard<Content: View>: View {
    let card: SettingsCardID
    /// Literal footnote (localisable).
    var footnote: CopyText?
    @ViewBuilder var content: Content
    var body: some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon, footnote: footnote) {
            VStack(alignment: .leading, spacing: OmegaTheme.Spacing.m) { content }
                .padding(.vertical, 3)
        }
    }
}

// MARK: App lock

struct AppLockPanel: View {
    @Bindable private var lock = AppLockManager.shared
    private let theme = ThemeManager.shared

    var body: some View {
        PanelCard(card: .appLock,
                  footnote: "Separate from the hidden-entries lock: this locks the whole app.") {
            SettingsRow(title: "Lock Omega Journal",
                        subtitle: "Ask for Touch ID or your Mac password when the app opens and after time away.") {
                Toggle("Lock Omega Journal", isOn: $lock.isEnabled).labelsHidden().toggleStyle(.switch)
            }
            if lock.isEnabled {
                SettingsRowDivider()
                SettingsRow(title: "Lock after") {
                    Picker("Lock after", selection: $lock.timeout) {
                        ForEach(AppLockTimeout.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
                SettingsRowDivider()
                SettingsRow(title: "Lock when idle",
                            subtitle: "Also locks when the Mac locks its screen, sleeps or starts the screensaver.") {
                    Picker("Lock when idle", selection: $lock.idleLimit) {
                        ForEach(AppLockIdle.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
            }
        }
    }
}

// MARK: Backups

struct BackupPanel: View {
    var vm: JournalViewModel
    private let theme = ThemeManager.shared
    @State private var folderState: SandboxBackupFolder.State = .notSet
    @State private var backups: [BackupInfo] = []
    @State private var status: String?
    @State private var statusIsError = false
    @State private var pendingRestore: BackupInfo?
    /// Serialises backup / integrity / verify / restore; buttons are
    /// disabled while one runs.
    @State private var work = BackupWork()

    var body: some View {
        PanelCard(card: .backups,
                  footnote: "\(PortableBackupCopy.backupsFootnote) A copy of each backup also goes to the folder you choose — iCloud Drive or an external disk both work. Restoring first snapshots your current journal.") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folderCopy.title).font(OmegaTheme.font(.caption, .medium))
                        .foregroundStyle(folderCopy.isWarning ? theme.warningColor : theme.titleTextColor)
                    Text(folderCopy.detail)
                        .font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(folderCopy.isWarning ? 3 : 1).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: folderCopy.isWarning)
                }
                Spacer(minLength: 12)
                Button(folderCopy.chooseLabel) { chooseFolder() }
                if folderState != .notSet { Button("Clear") { _ = vm.setChosenBackupFolder(nil); refresh() } }
            }
            .accessibilityElement(children: .contain)
            HStack {
                Button { backupNow() } label: { Label("Back up now", systemImage: "arrow.clockwise.icloud") }
                Button { checkIntegrity() } label: { Label("Check integrity", systemImage: "checkmark.shield") }
                if work.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                }
                Spacer()
            }
            .disabled(work.isBusy)
            if let status {
                Text(status).font(OmegaTheme.captionFont)
                    .foregroundStyle(statusIsError ? theme.dangerColor : theme.successColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsRowDivider()
            PortableBackupSection(vm: vm, report: { report($0, error: $1) }, didRestore: refresh)
            SettingsRowDivider()
            if backups.isEmpty {
                Text("No backups yet.").font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
            } else {
                VStack(spacing: 6) {
                    ForEach(backups.prefix(8)) { b in
                        HStack {
                            Image(systemName: b.isExternal ? "externaldrive" : "internaldrive").foregroundStyle(theme.accentColor).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(b.date.formatted(date: .abbreviated, time: .shortened)).font(OmegaTheme.font(.caption, .medium)).foregroundStyle(theme.titleTextColor)
                                Text("\(b.kind) · \(ByteCountFormatter.string(fromByteCount: b.bytes, countStyle: .file))\(b.isExternal ? " · extra folder" : "")")
                                    .font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                            }
                            Spacer()
                            Button("Verify") { verify(b) }.disabled(work.isBusy)
                            Button("Restore…") { pendingRestore = b }.disabled(work.isBusy)
                        }
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) { if let b = pendingRestore { restore(b) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your current journal is snapshotted first (kept in backups as “Before restore”). Entries made after this backup will not be in the restored journal.")
        }
    }

    private var folderCopy: SandboxBackupFolderCopy { SandboxBackupFolderCopy(state: folderState) }

    private func refresh() {
        (folderState, backups) = vm.backupPanelState()
    }

    private func report(_ text: String, error: Bool = false) { status = text; statusIsError = error }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder for extra backup copies (iCloud Drive, external disk…)."
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        // Re-picking after the sandbox lost access: start where the old folder was.
        if case .needsRepick(let last) = folderState, last.hasPrefix("/") {
            panel.directoryURL = URL(fileURLWithPath: last, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            report("That folder isn't writable.", error: true); return
        }
        guard !vm.isJournalBackupsFolder(url) else {
            report("That is the journal's own backups folder — choose a different one.", error: true); return
        }
        guard vm.setChosenBackupFolder(url) else {
            report("Omega Journal couldn't get lasting permission for that folder. Try a different folder.", error: true); return
        }
        refresh()
        report("Daily backups will also be copied to “\(url.lastPathComponent)”.")
    }

    private func backupNow() {
        Task {
            guard let made = await work.run(.backup, { await vm.backUpNow() }) else { return }
            if made != nil { report("Backup complete (kept with your manual backups)."); refresh() }
            else { report("Backup failed — see the error message.", error: true) }
        }
    }

    private func checkIntegrity() {
        Task {
            guard let r = await work.run(.integrity, { await vm.checkJournalIntegrity() }) else { return }
            report(r.ok ? "Integrity check passed — your journal database is healthy." : "Problems found: " + r.details.prefix(3).joined(separator: "; "), error: !r.ok)
        }
    }

    private func verify(_ b: BackupInfo) {
        Task {
            guard let result = await work.run(.verify, { await vm.verifyBackup(b) }) else { return }
            switch result {
            case .success(let v): report("Backup is valid: \(v.entryCount) entries, schema v\(v.schemaVersion).")
            case .failure(let error): report(error.localizedDescription, error: true)
            }
        }
    }

    private func restore(_ b: BackupInfo) {
        pendingRestore = nil
        Task {
            guard let result = await work.run(.restore, { await vm.restoreBackup(b) }) else { return }
            switch result {
            case .success:
                report("Restored \(b.date.formatted(date: .abbreviated, time: .shortened)).")
                refresh()
            case .failure(let error): report(error.localizedDescription, error: true)
            }
        }
    }
}

extension JournalViewModel {
    /// After the database file is swapped, every piece of state read from it must be
    /// re-read: notebooks (dropping an active notebook that no longer exists), smart
    /// folders, saved searches, persisted view state, templates, then the entry lists.
    func reloadAfterRestore() {
        // Another journal file: Spotlight's view of it must be rebuilt in full.
        spotlight.invalidate()
        loadPersistedViewState()
        loadOrganizationState()
        if let active = activeJournalId, !journals.contains(where: { $0.id == active }) {
            activeJournalId = nil
        }
        loadTemplates()
        reload()
        reloadPeers()
    }
}

// MARK: Export / import

struct MoreExportsPanel: View {
    var vm: JournalViewModel
    var body: some View {
        PanelCard(card: .moreExports,
                  footnote: "Markdown folder: one .md file per entry plus an attachments folder. Static website: self-contained HTML you can open or host anywhere. Book: an EPUB for Apple Books or any e-reader. Hidden entries are only included after you unlock them.") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { ImportExportPanels.exportMarkdownFolder(vm: vm) } label: { Label("Markdown folder", systemImage: "folder") }
        Button { ImportExportPanels.exportHTMLSite(vm: vm) } label: { Label("Static website", systemImage: "globe") }
        Button { ImportExportPanels.exportEntryPDF(vm: vm) } label: { Label("Selected entry as PDF", systemImage: "doc.richtext") }
        Button { vm.exportBook(scope: .all) } label: { Label("Book (EPUB)", systemImage: "book") }
    }
}

struct EncryptedExportPanel: View {
    var vm: JournalViewModel
    private let theme = ThemeManager.shared
    @State private var passphrase = ""
    @State private var confirm = ""

    var body: some View {
        PanelCard(card: .encryptedExport,
                  footnote: "The complete journal — entries, attachments, version history, notebooks, templates, check-ins, habits and settings — locked with a password you choose (AES-256-GCM). Anyone with the file and the password can read it, and there is no way to recover a forgotten password.") {
            SettingsRow(title: "Password") {
                SecureField("Password", text: $passphrase).textFieldStyle(.roundedBorder)
                    .labelsHidden().frame(width: SettingsControlWidth.field)
            }
            SettingsRow(title: "Repeat password") {
                SecureField("Repeat password", text: $confirm).textFieldStyle(.roundedBorder)
                    .labelsHidden().frame(width: SettingsControlWidth.field)
            }
            HStack {
                Button("Export…") { ImportExportPanels.exportEncrypted(vm: vm, passphrase: passphrase) }
                    .disabled(passphrase.count < 8 || passphrase != confirm)
                Button("Import encrypted…") { ImportExportPanels.importEncrypted(vm: vm, passphrase: passphrase) }
                    .disabled(passphrase.isEmpty)
                Spacer()
                if !passphrase.isEmpty && passphrase.count < 8 {
                    Text("Use at least 8 characters").font(OmegaTheme.metaFont).foregroundStyle(theme.warningColor)
                } else if passphrase.count >= 8 && !confirm.isEmpty && passphrase != confirm {
                    Text("Passwords don't match").font(OmegaTheme.metaFont).foregroundStyle(theme.warningColor)
                }
            }
        }
    }
}

struct ImportOtherAppsPanel: View {
    var vm: JournalViewModel
    var body: some View {
        PanelCard(card: .importOtherApps,
                  footnote: "Day One: choose Export → JSON in Day One. Apple Journal: in Journal choose File › Export, then pick the folder or its .zip. Obsidian or notes: pick the vault or folder; titles, dates and tags in front matter are kept and images are attached. Duplicates are skipped and imported entries are never hidden.") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { ImportExportPanels.importDayOne(vm: vm) } label: { Label("Day One JSON…", systemImage: "book") }
        Button { vm.chooseAndImportAppleJournal() } label: { Label("Apple Journal…", systemImage: "book.closed") }
        Button { ImportExportPanels.importNotesFolder(vm: vm) } label: { Label("Obsidian / notes folder…", systemImage: "folder.badge.plus") }
    }
}

// MARK: Context sources (place, calendar, photos)

/// Writing pane: which sources the editor's "Add context" may use. All off
/// by default; turning one on asks macOS for that permission.
struct ContextSourcesPanel: View {
    var body: some View {
        PanelCard(card: .context,
                  footnote: "Used only when you choose Add context in the editor, or on new entries if you turn that on. Your place name is looked up with Apple Maps; nothing else leaves your Mac.") {
            ContextSourcesSection(service: .shared)
        }
    }
}

// MARK: Reflection settings (review reminders, AI assist)

struct ReviewRemindersPanel: View {
    var body: some View {
        PanelCard(card: .reviewReminders,
                  footnote: "Notifications are generic — they never include entry text. Click one to save the review as an entry.") {
            ReviewScheduleControls()
        }
    }
}

/// One-click weekly / monthly review, drawn as a regular settings card.
struct PeriodicReviewPanel: View {
    var vm: JournalViewModel
    private let theme = ThemeManager.shared
    @State private var period: ReviewPeriod = .week

    var body: some View {
        let draft = vm.reviewDraft(period)
        let span = period == .week ? "week" : "month"
        PanelCard(card: .periodicReview,
                  footnote: "Saves a summary of the period's entries as a new entry you can add to.") {
            SettingsRow(title: "Period") {
                Picker("Review period", selection: $period) {
                    ForEach(ReviewPeriod.allCases) { Text($0 == .week ? "This week" : "This month").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: SettingsControlWidth.segmented)
            }
            SettingsRowDivider()
            SettingsRow(
                title: draft.entryCount == 0 ? "Nothing written yet this \(span)" : "\(String(draft.entryCount)) \(Plural.word(draft.entryCount, "entry", "entries")) this \(span)",
                subtitle: draft.entryCount == 0 ? "Write something first, then come back." : nil
            ) {
                SettingsPillButton(title: "Save Review as Entry", icon: "square.and.arrow.down") {
                    vm.saveReviewAsEntry(period)
                }
                .disabled(draft.entryCount == 0)
                .opacity(draft.entryCount == 0 ? 0.45 : 1)
            }
        }
    }
}

struct AIAssistPanel: View {
    @State private var aiEnabled = SmartAssist.isEnabled()
    @State private var includeHidden = SmartAssist.includesHidden()

    /// Row copy (pure, tested).
    static let rowTitle = "Writing suggestions"
    static let rowSubtitle = "Suggest titles, tags and follow-up questions with Apple Intelligence. Runs on this Mac."

    // Only shown when `SmartAssist.availability` is available (SettingsView
    // hides the whole card otherwise). Stored key and API are unchanged.
    var body: some View {
        PanelCard(card: .aiAssist,
                  footnote: "Off by default. Nothing leaves your Mac; hidden entries are used only if you allow it, and only while unlocked.") {
            SettingsRow(title: Self.rowTitle, subtitle: Self.rowSubtitle) {
                Toggle(Self.rowTitle, isOn: $aiEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: aiEnabled) { _, on in SmartAssist.setEnabled(on) }
            }
            SettingsRowDivider()
            SettingsRow(title: "Use hidden entries", subtitle: "Only while hidden entries are unlocked") {
                Toggle("Use hidden entries", isOn: $includeHidden).labelsHidden().toggleStyle(.switch)
                    .onChange(of: includeHidden) { _, on in SmartAssist.setIncludesHidden(on) }
            }
        }
    }
}
