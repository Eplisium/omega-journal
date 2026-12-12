import SwiftUI
import OmegaJournalCore

// MARK: - Settings sections

/// Settings navigation destinations. Which cards each pane shows (and in what
/// order) comes from `SettingsCatalog` in OmegaJournalCore. To add a setting:
///   1. Add a `SettingsCardID` case there (group, title, icon, storage keys)
///   2. Render it in `SettingsView.cardView(_:)` from `SettingsCard` + rows
/// The sidebar entry, header and pane placement follow automatically.
enum SettingsSection: String, CaseIterable, Identifiable {
    case appearance = "Appearance"
    case goals = "Writing"
    case privacy = "Privacy & Security"
    case data = "Data & Backups"
    case about = "About"

    var id: String { rawValue }

    var group: SettingsGroup {
        switch self {
        case .appearance: .appearance
        case .goals: .writing
        case .privacy: .privacy
        case .data: .data
        case .about: .about
        }
    }

    var icon: String {
        switch self {
        case .appearance: "paintpalette.fill"
        case .goals: "target"
        case .privacy: "lock.shield.fill"
        case .data: "externaldrive.fill"
        case .about: "info.circle.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .appearance: "Theme, colors, and how entries read"
        case .goals: "Daily goals, check-ins, quick capture, and reviews"
        case .privacy: "Encryption, app lock, hidden entries, and Spotlight"
        case .data: "Backups, export, import, and storage"
        case .about: "Keyboard shortcuts and app info"
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    var vm: JournalViewModel
    let theme = ThemeManager.shared
    var goals: GoalManager { vm.goals }

    /// Re-seeded from the live theme on appear and whenever it changes
    /// elsewhere (command palette, presets), so the pickers never go stale.
    @State var customColors = CustomThemeColors(theme: .shared)
    @State var showEmptyTrashConfirmation = false
    @AppStorage(ShellPrefs.lockOnResignKey) var lockOnResign = true
    @AppStorage(SpotlightIndexer.enabledKey) var spotlightTitles = false
    @AppStorage(GlobalHotkey.enabledKey) var globalHotkeyEnabled = true
    @AppStorage(ReadingPreferences.maxWidthKey) var readingMaxWidth = ReadingPreferences.defaultMaxWidth
    @AppStorage(ReadingPreferences.fontDesignKey) var readingFontDesign = "default"
    @AppStorage(ReadingPreferences.showCoverKey) var readingShowCover = true
    /// Font family and line width shared by the reader and the editor ("" = per mode / custom width).
    @AppStorage(ReadingPreferences.textFamilyKey) var textFamily = ""
    @AppStorage(ReadingPreferences.lineWidthKey) var lineWidth = ""
    @AppStorage(QuickCapture.insertedKey) var menuBarQuickCapture = true
    @AppStorage(TodayCheckinPrefs.showKey) var showCheckinOnToday = true

    /// Which pane is showing; shared with the Help menu and the sidebar so
    /// they can open the Settings window on a given pane.
    let navigation: SettingsNavigation

    init(vm: JournalViewModel, navigation: SettingsNavigation = .shared) {
        self.vm = vm
        self.navigation = navigation
    }

    /// Opens on `initialSection` with its own navigation state (previews, tests).
    init(vm: JournalViewModel, initialSection: SettingsSection) {
        self.init(vm: vm, navigation: SettingsNavigation(section: initialSection))
    }

    var body: some View {
        // In a `Settings` scene a TabView becomes the native toolbar of panes.
        TabView(selection: Binding(get: { navigation.section }, set: { navigation.section = $0 })) {
            ForEach(SettingsSection.allCases) { pane in
                paneView(pane)
                    .tabItem { Label(pane.tabTitle, systemImage: pane.icon) }
                    .tag(pane)
                    .accessibilityLabel(pane.rawValue)
            }
        }
        .frame(minWidth: SettingsWindowSizing.minWidth, idealWidth: SettingsWindowSizing.idealWidth,
               maxWidth: SettingsWindowSizing.maxWidth,
               minHeight: SettingsWindowSizing.minHeight, idealHeight: SettingsWindowSizing.idealHeight,
               maxHeight: SettingsWindowSizing.maxHeight)
        // Results of Settings actions (export, import, Empty Trash) and their
        // errors toast in this window while it is in front.
        .modifier(WindowToastHost(vm: vm))
        .onAppear { customColors = CustomThemeColors(theme: theme) }
        .onChange(of: CustomThemeColors.liveKey(theme)) { _, live in customColors = live }
        .confirmationDialog(
            "Empty Trash?",
            isPresented: $showEmptyTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete \(vm.trashedEntries.count) \(Plural.word(vm.trashedEntries.count, "entry", "entries")) Forever", role: .destructive) {
                vm.emptyTrash()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(EmptyTrashCopy.dialogMessage(notebookName: vm.activeJournal?.name))
        }
    }

    // MARK: Pane

    private func paneView(_ pane: SettingsSection) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(pane.subtitle)
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.horizontal, 4)
                if pane == .about { aboutHeader }
                ForEach(SettingsCatalog.cards(in: pane.group)) { card in
                    cardView(card)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor)
    }

    // MARK: Cards

    /// One settings card; placement and order come from `SettingsCatalog`.
    @ViewBuilder
    private func cardView(_ card: SettingsCardID) -> some View {
        switch card {
        case .theme: themeCard(card)
        case .systemAppearance: systemAppearanceCard(card)
        case .textSize: textSizeCard(card)
        case .reading: readingCard(card)
        case .customColors: customColorsCard(card)
        case .writingGoals: goalsCard(card)
        case .dailyCheckin: dailyCheckinCard(card)
        case .quickCapture: quickCaptureCard(card)
        case .context: ContextSourcesPanel()
        case .reviewReminders: ReviewRemindersPanel()
        case .periodicReview: PeriodicReviewPanel(vm: vm)
        // Hidden entirely on Macs without Apple Intelligence.
        case .aiAssist: if SmartAssist.availability.isAvailable { AIAssistPanel() }
        case .whatsProtected: protectionCard(card)
        case .appLock: AppLockPanel()
        case .hiddenEntries: hiddenEntriesCard(card)
        case .backups: BackupPanel(vm: vm)
        case .export: exportCard(card)
        case .moreExports: MoreExportsPanel(vm: vm)
        case .encryptedExport: EncryptedExportPanel(vm: vm)
        case .importEntries: importCard(card)
        case .importOtherApps: ImportOtherAppsPanel(vm: vm)
        case .storage: storageCard(card)
        case .dangerZone: if !vm.trashedEntries.isEmpty { emptyTrashCard(card) }
        case .shortcuts: shortcutsCard(card)
        // Direct (DMG) build only; the App Store updates the app itself.
        case .updates: if UpdateChecker.shared.isSupported { updatesCard(card) }
        }
    }
}

// MARK: - Empty Trash wording

/// Empty Trash empties the Trash of the notebook scope in use (every notebook
/// when none is picked). The Settings card and both confirmation dialogs say
/// which, so the count shown is the count deleted.
enum EmptyTrashCopy {
    nonisolated static func cardSubtitle(count: Int, notebookName: String?) -> String {
        let entries = "\(count) \(Plural.word(count, "entry", "entries"))"
        let attachments = Plural.word(count, "its attachments", "their attachments")
        guard let notebookName else { return "Permanently delete \(entries) and \(attachments)." }
        return "Permanently delete \(entries) in “\(notebookName)” and \(attachments). Other notebooks' Trash is kept."
    }

    nonisolated static func dialogMessage(notebookName: String?) -> String {
        guard let notebookName else {
            return "This permanently removes every entry currently in Trash, including attachments."
        }
        return "This permanently removes every entry in “\(notebookName)”'s Trash, including attachments. Trash in other notebooks is kept."
    }
}
