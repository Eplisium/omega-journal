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
    private let theme = ThemeManager.shared
    private let goals = GoalManager.shared

    /// Re-seeded from the live theme on appear and whenever it changes
    /// elsewhere (command palette, presets), so the pickers never go stale.
    @State private var customColors = CustomThemeColors(theme: .shared)
    @State private var showEmptyTrashConfirmation = false
    @AppStorage(ShellPrefs.lockOnResignKey) private var lockOnResign = true
    @AppStorage(SpotlightIndexer.enabledKey) private var spotlightTitles = false
    @AppStorage(GlobalHotkey.enabledKey) private var globalHotkeyEnabled = true
    @AppStorage(ReadingPreferences.maxWidthKey) private var readingMaxWidth = ReadingPreferences.defaultMaxWidth
    @AppStorage(ReadingPreferences.fontDesignKey) private var readingFontDesign = "default"
    @AppStorage(ReadingPreferences.showCoverKey) private var readingShowCover = true
    /// Font family and line width shared by the reader and the editor ("" = per mode / custom width).
    @AppStorage(ReadingPreferences.textFamilyKey) private var textFamily = ""
    @AppStorage(ReadingPreferences.lineWidthKey) private var lineWidth = ""
    @AppStorage(QuickCapture.insertedKey) private var menuBarQuickCapture = true
    @AppStorage(TodayCheckinPrefs.showKey) private var showCheckinOnToday = true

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
            Button("Delete \(vm.trashedEntries.count) \(vm.trashedEntries.count == 1 ? "entry" : "entries") Forever", role: .destructive) {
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
                    .foregroundColor(theme.secondaryTextColor)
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
        case .updates: if W2EngUpdateChecker.shared.isSupported { updatesCard(card) }
        }
    }

    // MARK: Appearance

    private func themeCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Each card previews the sidebar, an entry card and the accent color. Use Custom Colors below to make your own."
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(ThemePresets.all) { preset in
                    themePresetButton(preset)
                }
            }
            if let preset = theme.currentPreset {
                SettingsRowDivider()
                SettingsRow(
                    title: "Accent override",
                    subtitle: theme.accentOverrides[preset.name] == nil ? "Using \(preset.name)'s default accent" : "Custom accent for \(preset.name)"
                ) {
                    HStack(spacing: 8) {
                        ColorPicker("Accent for \(preset.name)", selection: accentOverrideBinding(for: preset), supportsOpacity: false)
                            .labelsHidden()
                        if theme.accentOverrides[preset.name] != nil {
                            SettingsPillButton(title: "Reset", icon: "arrow.counterclockwise", prominent: false) {
                                theme.setAccentOverride(nil, for: preset.name)
                            }
                        }
                    }
                }
            }
        }
    }

    private func textSizeCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Scales the sidebar, lists, reader and labels. The editor keeps its own size control and scales with this too."
        ) {
            SettingsRow(title: "Text size") {
                Picker("Text size", selection: Binding(
                    get: { TextSizeSettings.shared.size },
                    set: { TextSizeSettings.shared.set($0) }
                )) {
                    ForEach(UITextSize.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: SettingsControlWidth.wideSegmented)
            }
        }
    }

    private func systemAppearanceCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "When on, Omega Journal switches between your light and dark theme whenever macOS does."
        ) {
            SettingsRow(title: "Match macOS light and dark mode") {
                Toggle("Match macOS light and dark mode", isOn: Binding(
                    get: { theme.followSystem },
                    set: { theme.setFollowSystem($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if theme.followSystem {
                SettingsRowDivider()
                SettingsRow(title: "Theme in light mode") {
                    Picker("Theme in light mode", selection: Binding(
                        get: { theme.lightPresetName },
                        set: { theme.setPair(light: $0) }
                    )) {
                        ForEach(ThemePresets.lightPresets) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
                SettingsRowDivider()
                SettingsRow(title: "Theme in dark mode") {
                    Picker("Theme in dark mode", selection: Binding(
                        get: { theme.darkPresetName },
                        set: { theme.setPair(dark: $0) }
                    )) {
                        ForEach(ThemePresets.darkPresets) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
            }
        }
    }

    private func readingCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Font and line width apply to reading and writing alike. A narrower column is easier on the eyes for long entries."
        ) {
            SettingsRow(title: "Font", subtitle: "Reading and writing") {
                Picker("Font", selection: $textFamily) {
                    Text("Set separately").tag("")
                    ForEach(W2EditTextFamily.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .labelsHidden()
                .frame(width: SettingsControlWidth.menu)
            }
            // The reader's own style only matters while the font is set
            // separately (the editor's is in its Focus settings).
            if textFamily.isEmpty {
                SettingsRowDivider()
                SettingsRow(title: "Reader font style", subtitle: "The editor's font is in its Focus settings") {
                    Picker("Reading font style", selection: $readingFontDesign) {
                        ForEach(ReadingPreferences.fontDesignOptions, id: \.raw) { option in
                            Text(option.label).tag(option.raw)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: SettingsControlWidth.segmented)
                }
            }
            SettingsRowDivider()
            SettingsRow(title: "Line width", subtitle: "Reading and writing") {
                Picker("Line width", selection: $lineWidth) {
                    ForEach(W2EditLineWidth.allCases) { Text($0.label).tag($0.rawValue) }
                    Text("Custom").tag("")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: SettingsControlWidth.segmented)
            }
            // The free slider only applies while the line width is Custom.
            if lineWidth.isEmpty {
                SettingsRowDivider()
                SettingsRow(title: "Custom width", subtitle: "\(Int(ReadingPreferences.clampedWidth(readingMaxWidth))) pt") {
                    Slider(value: $readingMaxWidth, in: ReadingPreferences.widthRange, step: 20)
                        .frame(width: SettingsControlWidth.slider)
                        .accessibilityLabel("Reading maximum width")
                }
            }
            SettingsRowDivider()
            SettingsRow(title: "Cover image", subtitle: "Show an entry's first image above its title") {
                Toggle("Show cover image", isOn: $readingShowCover).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    private func customColorsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
            SettingsRow(title: "Accent") {
                ColorPicker("Accent color", selection: $customColors.accent, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Background") {
                ColorPicker("Background color", selection: $customColors.background, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Sidebar") {
                ColorPicker("Sidebar color", selection: $customColors.sidebar, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Cards") {
                ColorPicker("Card color", selection: $customColors.card, supportsOpacity: false)
                    .labelsHidden()
            }
            if customContrast < ContrastChecker.minimumBodyRatio {
                SettingsRowDivider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(theme.warningColor)
                        .accessibilityHidden(true)
                    Text("Low contrast: body text on these colors is \(String(format: "%.1f", customContrast)):1 (WCAG recommends at least 4.5:1). Try a darker or lighter background.")
                        .font(OmegaTheme.metaFont)
                        .foregroundColor(theme.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            SettingsRowDivider()
            HStack {
                Spacer()
                SettingsPillButton(title: "Apply Custom Theme", icon: "checkmark.circle.fill", prominent: true) {
                    theme.applyCustom(
                        accent: customColors.accent,
                        background: customColors.background,
                        sidebar: customColors.sidebar,
                        card: customColors.card
                    )
                }
            }
            .padding(.top, 6)
        }
    }

    private var customContrast: Double {
        ThemeManager.contrast(background: customColors.background, sidebar: customColors.sidebar, card: customColors.card)
    }

    private func accentOverrideBinding(for preset: ThemePreset) -> Binding<Color> {
        Binding(
            get: { theme.accentOverride(for: preset.name) ?? Color(hex: preset.accent) ?? theme.accentColor },
            set: { theme.setAccentOverride($0, for: preset.name) }
        )
    }

    /// Swatch card with a live mini-preview (sidebar, card, text lines, accent).
    private func themePresetButton(_ preset: ThemePreset) -> some View {
        let isSelected = theme.themeName == preset.name
        let accent = Color(hex: theme.effectiveAccentHex(for: preset)) ?? theme.accentColor
        let bg = Color(hex: preset.background) ?? .black
        let sidebar = Color(hex: preset.sidebar) ?? .black
        let card = Color(hex: preset.card) ?? .black
        let text = Color(hex: preset.body) ?? .white
        let secondary = Color(hex: preset.secondary) ?? .gray
        return Button { theme.applyTheme(named: preset.name) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 26)
                        .overlay(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Capsule().fill(accent).frame(width: 14, height: 4)
                                Capsule().fill(secondary.opacity(0.6)).frame(width: 14, height: 3)
                                Capsule().fill(secondary.opacity(0.6)).frame(width: 10, height: 3)
                            }
                            .padding(.top, 8)
                        }
                    ZStack(alignment: .topLeading) {
                        bg
                        VStack(alignment: .leading, spacing: 5) {
                            Capsule().fill(text).frame(width: 46, height: 5)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(card)
                                .frame(height: 24)
                                .overlay(alignment: .leading) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Capsule().fill(text.opacity(0.85)).frame(width: 52, height: 3)
                                        Capsule().fill(secondary).frame(width: 36, height: 3)
                                    }
                                    .padding(.leading, 6)
                                }
                            Capsule().fill(accent).frame(width: 30, height: 6)
                        }
                        .padding(8)
                    }
                }
                .frame(height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.borderColor, lineWidth: 1))

                HStack(spacing: 6) {
                    Text(preset.name)
                        .font(OmegaTheme.font(.caption, isSelected ? .semibold : .medium))
                        .foregroundColor(theme.titleTextColor)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(OmegaTheme.font(.caption))
                            .foregroundColor(theme.accentColor)
                    }
                }
                Text(preset.blurb)
                    .font(OmegaTheme.metaFont)
                    .foregroundColor(theme.secondaryTextColor)
                    .lineLimit(1)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? theme.accentColor.opacity(0.14) : theme.cardColor.opacity(0.4))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isSelected ? theme.accentColor : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.name) theme, \(preset.isDark ? "dark" : "light")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Writing

    private func goalsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Your progress shows on Today. Click a target to type a new one, then press Return or click away to save."
        ) {
            ForEach(Array(goals.goals.enumerated()), id: \.element.id) { index, goal in
                if index > 0 { SettingsRowDivider() }
                SettingsRow(title: goal.type.rawValue, subtitle: goal.displayProgress, icon: goal.type.icon) {
                    GoalTargetField(
                        target: goal.target,
                        unit: goal.type.unit,
                        label: "\(goal.type.rawValue) target"
                    ) { newValue in
                        goals.updateGoal(type: goal.type, target: newValue)
                    }
                }
            }
        }
    }

    private func dailyCheckinCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Check-in values and habits are stored as plain numbers, like moods and dates. Insights uses them to look for patterns with your writing."
        ) {
            SettingsRow(
                title: "Show check-in on Today",
                subtitle: "Sleep, energy, stress, your own metrics and habits, folded into one line under today's writing."
            ) {
                Toggle("Show check-in on Today", isOn: $showCheckinOnToday)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    private func quickCaptureCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Quick notes are saved as normal entries tagged #quick."
        ) {
            SettingsRow(
                title: "Menu bar quick capture",
                subtitle: "Jot a thought from the menu bar without opening the journal."
            ) {
                Toggle("Menu bar quick capture", isOn: $menuBarQuickCapture)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(
                title: "New-entry shortcut from any app (⌥⌘J)",
                subtitle: "Opens Omega Journal with a fresh entry."
            ) {
                Toggle("New-entry shortcut from any app", isOn: $globalHotkeyEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: globalHotkeyEnabled) { _, _ in GlobalHotkey.shared.syncRegistration() }
            }
        }
    }

    // MARK: Privacy

    private func protectionCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
            SettingsRow(
                title: "Encrypted on disk",
                subtitle: "Entry text, attachments, and automatic backups (AES-256-GCM; the key lives in your Keychain)."
            ) { Image(systemName: "checkmark.shield.fill").foregroundColor(.green).accessibilityHidden(true) }
            SettingsRowDivider()
            SettingsRow(
                title: "Stored as plain metadata",
                subtitle: "Titles, tags, moods, dates, word counts, check-ins and habits — so search and filters stay fast. Anyone signed in to your Mac account could read these."
            ) { Image(systemName: "info.circle").foregroundColor(theme.secondaryTextColor).accessibilityHidden(true) }
        }
    }

    private func hiddenEntriesCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
            icon: card.icon,
            footnote: "Hidden entries are masked everywhere in the app and need Touch ID or your password to reveal."
        ) {
            SettingsRow(
                title: "Lock hidden entries when I switch apps",
                subtitle: "Re-masks hidden entries whenever Omega Journal loses focus."
            ) {
                Toggle("Lock hidden entries when I switch apps", isOn: $lockOnResign)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(title: "Show tips", subtitle: "Short hints about ⌘K, hidden entries and Ask. Each shows once.") {
                W2ShellShowTipsToggle().labelsHidden().toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(
                title: "Show entry titles in Spotlight",
                subtitle: "Off by default. Only titles of non-hidden entries are indexed — never bodies or tags."
            ) {
                Toggle("Show entry titles in Spotlight", isOn: $spotlightTitles)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: spotlightTitles) { _, on in
                        vm.setSpotlightTitlesIndexed(on)
                    }
            }
        }
    }

    // MARK: Data

    private func exportCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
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

    private func importCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: card.title,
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

    private func storageCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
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
                subtitle: SettingsStorageLocation.displayFolder(
                    forDatabasePath: vm.journalDatabaseURL.path, home: AppEnvironment.realHomeDirectory.path)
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

    private func emptyTrashCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
            SettingsRow(
                title: "Empty Trash",
                subtitle: EmptyTrashCopy.cardSubtitle(count: vm.trashedEntries.count, notebookName: vm.activeJournal?.name)
            ) {
                SettingsPillButton(title: "Empty Trash", icon: "trash", destructive: true) {
                    showEmptyTrashConfirmation = true
                }
            }
        }
    }

    // MARK: About

    private var aboutHeader: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accentColor, theme.accentColor.opacity(0.5)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 72, height: 72)
                Text("Ω")
                    .font(OmegaTheme.font(.heading, .bold, design: .serif))
                    .foregroundColor(theme.onAccentColor)
            }
            Text("Omega Journal")
                .font(OmegaTheme.font(.heading, .semibold))
                .foregroundColor(theme.titleTextColor)
            Text("A fast, private, local-first journal for macOS.")
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.secondaryTextColor)
            Text("Version \(appVersion)")
                .font(OmegaTheme.font(.meta, design: .rounded))
                .foregroundColor(theme.secondaryTextColor.opacity(0.8))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func shortcutsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 6
            ) {
                // Built from the shell's shortcut map, so the list can't drift from the menus.
                ForEach(Array(W2ShellShortcutHelp.rows.enumerated()), id: \.offset) { shortcut($0.element.keys, $0.element.label) }
            }
            .padding(.vertical, 3)
        }
    }

    private func updatesCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: card.title, icon: card.icon) {
            W2EngUpdateSettingsRow()
        }
    }

    private func shortcut(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 8) {
            Text(keys)
                .font(OmegaTheme.font(.meta, design: .rounded))
                .foregroundColor(theme.bodyTextColor)
                .fixedSize()
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(theme.secondaryTextColor.opacity(0.13)))
            Text(label)
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.secondaryTextColor)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }
}

// MARK: - Empty Trash wording

/// Empty Trash empties the Trash of the notebook scope in use (every notebook
/// when none is picked). The Settings card and both confirmation dialogs say
/// which, so the count shown is the count deleted.
enum EmptyTrashCopy {
    nonisolated static func cardSubtitle(count: Int, notebookName: String?) -> String {
        let entries = "\(count) \(count == 1 ? "entry" : "entries")"
        let attachments = count == 1 ? "its attachments" : "their attachments"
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
