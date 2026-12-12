import SwiftUI
import OmegaJournalCore

// MARK: - Content View

struct ContentView: View {
    @LazyState private var vm: JournalViewModel
    private let theme = ThemeManager.shared
    @State private var sidebarSelection: SidebarItem? = .today
    @State private var showTemplatePicker = false
    @State private var onboarding = OnboardingState()
    @SceneStorage("shell.sidebarSelection") private var storedSelection = SidebarItem.today.storageKey
    @State private var didRestoreSelection = false
    @State private var showLegacyImportOffer = false
    /// This window's menu commands (published with `focusedSceneValue`).
    @State private var commands = W2ShellWindowCommands()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window's undo manager: Edit ▸ Undo / ⌘Z drive library actions.
    @Environment(\.undoManager) private var undoManager

    /// The model is built lazily, once per window (see `LazyState`); tests
    /// pass one on a private database.
    init(viewModel: @autoclosure @escaping () -> JournalViewModel = JournalViewModel()) {
        _vm = LazyState(wrappedValue: viewModel())
    }

    var body: some View {
        ZStack {
            if vm.isZenMode, let entry = vm.editingEntry {
                // Zen mode takes over the whole window — no chrome, just the page.
                Self.zenEditor(vm: vm, entry: entry)
                    .transition(.opacity.combined(with: .scale(scale: 1.02)))
            } else {
                mainSplitView
            }

            if vm.showCommandPalette {
                CommandPaletteView(vm: vm, selection: $sidebarSelection)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        // One toast surface for the whole window — every workspace, zen mode
        // and above the palette (the detail pane used to be the only host).
        .modifier(WindowToastHost(vm: vm))
        // "This Week" is a day window: its sidebar badge moves at midnight.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in vm.refreshLibraryCounts() }
        .onAppear { vm.attachUndoManager(undoManager) }
        .onChange(of: undoManager) { _, manager in vm.attachUndoManager(manager) }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: vm.isZenMode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: vm.showCommandPalette)
        .onChange(of: vm.showCommandPalette) { _, open in if open { W2ShellTips.commandPaletteUsed() } }
        .tint(theme.accentColor)
        .preferredColorScheme(theme.colorScheme)
        .background(theme.backgroundColor)
        .environment(vm)
        .sheet(isPresented: $showTemplatePicker) {
            TemplatePickerView(vm: vm)
        }
        .sheet(isPresented: $onboarding.isPresentingTour) {
            OnboardingTourView(onboarding: onboarding) {
                sidebarSelection = .all
                vm.createEntry()
            }
        }
        .sheet(isPresented: $onboarding.isPresentingWhatsNew) {
            WhatsNewView(onboarding: onboarding)
        }
        .onAppear {
            // ContentView only exists after the launch gate adopted the key,
            // so reading the database here is safe. A sandboxed build with an
            // empty journal first offers to import the earlier version's
            // journal; onboarding waits until that offer is answered.
            if vm.shouldOfferLegacyImport() {
                showLegacyImportOffer = true
            } else {
                onboarding.evaluateOnLaunch(hasEntries: !vm.entries.isEmpty)
            }
            // Quit asks every window (W2ShellWindowRegistry), not just the newest.
            // The Settings window edits the most recently shown journal window.
            SettingsHost.shared.register(vm)
            // After the first frame: tag reconcile, trash purge, indexes and
            // the daily backup (off-main). Idempotent per database.
            DispatchQueue.main.async { vm.db.runDeferredMaintenance() }
            // Retire the pre-1.0 daily reminder once (no UI could turn it off).
            W2ShellContentLaunch.runOnce(vm: vm)
        }
        .onDisappear { SettingsHost.shared.unregister(vm) }
        .alert("Bring over your earlier journal?", isPresented: $showLegacyImportOffer) {
            Button("Choose Folder…") {
                JournalViewModel.markLegacyImportOfferHandled()
                // Let the alert finish dismissing before the open panel runs.
                DispatchQueue.main.async {
                    vm.chooseAndImportLegacyJournal()
                    onboarding.evaluateOnLaunch(hasEntries: !vm.entries.isEmpty)
                }
            }
            Button("Not Now", role: .cancel) {
                JournalViewModel.markLegacyImportOfferHandled()
                onboarding.evaluateOnLaunch(hasEntries: !vm.entries.isEmpty)
            }
        } message: {
            Text("If you used Omega Journal downloaded from GitHub, you can import that journal into this one. You can also do this later in Settings › Data.")
        }
        .modifier(W2ShellCommandPublishing(vm: vm, commands: commands, selection: $sidebarSelection,
                                           showTemplatePicker: $showTemplatePicker))
        .modifier(W2ShellWindowRegistration(vm: vm, commands: commands))
        .modifier(W2ShellHiddenRelock(vm: vm))
        .modifier(W2ShellMainWindowTitle(vm: vm, selection: sidebarSelection))
        .modifier(ShellEntryCommands(vm: vm, selection: $sidebarSelection))
        .modifier(AskJournalPresenter(vm: vm, selection: $sidebarSelection))
        .modifier(ShellLifecycle(vm: vm, selection: $sidebarSelection, showTemplatePicker: $showTemplatePicker,
                                 storedSelection: $storedSelection, didRestore: $didRestoreSelection))
        .modifier(ShellReviewRequests(vm: vm, selection: $sidebarSelection))
        // Shortcuts / widget commands and the widget's privacy-safe snapshot (Intents/).
        .modifier(AppCommandHandling(vm: vm, selection: $sidebarSelection))
        .modifier(WidgetSnapshotPublishing(vm: vm))
    }

    /// Zen-mode editor. Keyed by entry id (as DetailView does) so switching or
    /// creating an entry rebuilds the editor instead of carrying the previous
    /// entry's @State (title/body/tags) into the next one and autosaving it there.
    static func zenEditor(vm: JournalViewModel, entry: JournalEntry) -> some View {
        EditorView(vm: vm, entry: entry)
            .id(entry.id)
    }

    /// ONE split view for every workspace. The window used to swap between a
    /// three-column split (Library) and a two-column one (Today, Calendar,
    /// Insights, On This Day); each swap rebuilt the sidebar column, so a
    /// dragged sidebar width snapped back to 232pt, its scroll jumped to the
    /// top, and the list header moved between the title-bar row and below
    /// it. Now the sidebar column is never rebuilt and only the pane to its
    /// right changes (`Self.workspacePane`).
    private var mainSplitView: some View {
        NavigationSplitView {
            SidebarView(vm: vm, selection: $sidebarSelection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 300)
        } detail: {
            Self.workspacePane(vm: vm, selection: $sidebarSelection)
                .frame(minWidth: ShellListColumn.paneMinWidth)
        }
        .navigationSplitViewStyle(.balanced)
        .ojGlassWindowToolbar()
    }

    /// What sits right of the sidebar for the current destination.
    @ViewBuilder
    static func workspacePane(vm: JournalViewModel, selection: Binding<SidebarItem?>) -> some View {
        switch ShellColumns.forWorkspace(usesEntryCollection: (selection.wrappedValue?.workspace ?? .today).usesEntryCollection) {
        case .listAndDetail:
            JournalColumnsView(vm: vm, selection: selection)
        case .page:
            ReflectionWorkspaceView(vm: vm, selection: selection)
        }
    }
}

// MARK: - Journal columns (list | detail)

/// Entry list and entry detail side by side, with a draggable divider. The
/// list width is the user's (persisted), clamped by `ShellListColumn` so the
/// reader/editor keeps the room it was designed for at 940pt.
struct JournalColumnsView: View {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?
    private let theme = ThemeManager.shared
    @AppStorage(ShellListColumn.storageKey) private var storedWidth = ShellListColumn.idealWidth
    /// Live width while dragging; persisted once on release.
    @State private var dragWidth: Double?
    @State private var dragOrigin: Double?

    var body: some View {
        GeometryReader { geo in
            let available = Double(geo.size.width)
            let width = ShellListColumn.width(stored: dragWidth ?? storedWidth, available: available)
            HStack(spacing: 0) {
                EntryListView(vm: vm, selection: $selection)
                    .frame(width: width)
                divider(width: width, available: available)
                    .zIndex(1) // grab area overlaps both columns
                DetailView(vm: vm, selection: $selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func divider(width: Double, available: Double) -> some View {
        Rectangle()
            .fill(theme.secondaryTextColor.opacity(0.18))
            .frame(width: ShellListColumn.dividerWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                // Wider invisible grab area than the 1pt line.
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let origin = dragOrigin ?? width
                                dragOrigin = origin
                                dragWidth = ShellListColumn.dragged(from: origin, by: Double(value.translation.width),
                                                                    available: available)
                            }
                            .onEnded { _ in
                                if let dragWidth { storedWidth = dragWidth }
                                dragWidth = nil
                                dragOrigin = nil
                            }
                    )
            }
            .accessibilityElement()
            .accessibilityLabel("Entry list width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: storedWidth = ShellListColumn.clampStored(width + ShellListColumn.step)
                case .decrement: storedWidth = ShellListColumn.clampStored(width - ShellListColumn.step)
                @unknown default: break
                }
            }
    }
}

// MARK: - Sidebar Item

enum SidebarItem: Hashable {
    case today
    case all
    case favorites
    case thisWeek
    case mood(Mood)
    case insights
    case calendar
    case map
    case onThisDay
    case archive
    case hidden
    case trash
    case tag(String)
    case smartFolder(String)

    var title: String {
        switch self {
        case .today: "Today"
        case .all: "All Entries"
        case .favorites: "Favorites"
        case .thisWeek: "This Week"
        case .mood(let m): m.label
        case .insights: "Insights"
        case .calendar: "Calendar"
        case .map: "Map"
        case .onThisDay: "On This Day"
        case .archive: "Archive"
        case .hidden: "Hidden"
        case .trash: "Trash"
        case .tag(let t): "#\(t)"
        case .smartFolder: "Smart Folder"
        }
    }

    var icon: String {
        switch self {
        case .today: "sun.max"
        case .all: "tray.full"
        case .favorites: "star"
        case .thisWeek: "calendar.badge.clock"
        case .mood(let m): m.icon
        case .insights: "chart.line.uptrend.xyaxis"
        case .calendar: "calendar"
        case .map: "map"
        case .onThisDay: "clock.arrow.circlepath"
        case .archive: "archivebox"
        case .hidden: "lock.fill"
        case .trash: "trash"
        case .tag: "number"
        case .smartFolder: "folder.badge.gearshape"
        }
    }

    /// Stable string for @SceneStorage state restoration.
    var storageKey: String {
        switch self {
        case .today: "today"
        case .all: "all"
        case .favorites: "favorites"
        case .thisWeek: "thisWeek"
        case .mood(let m): "mood:\(m.rawValue)"
        case .insights: "insights"
        case .calendar: "calendar"
        case .map: "map"
        case .onThisDay: "onThisDay"
        case .archive: "archive"
        case .hidden: "hidden"
        case .trash: "trash"
        case .tag(let t): "tag:\(t)"
        case .smartFolder(let id): "smart:\(id)"
        }
    }

    /// Restores a selection. `.hidden` is never restored — a relaunch must
    /// not open straight onto private entries.
    init?(storageKey: String) {
        switch storageKey {
        case "today": self = .today
        case "all": self = .all
        case "favorites": self = .favorites
        case "thisWeek": self = .thisWeek
        case "insights": self = .insights
        case "calendar": self = .calendar
        case "map": self = .map
        case "onThisDay": self = .onThisDay
        case "archive": self = .archive
        case "hidden": self = .all
        case "trash": self = .trash
        default:
            if storageKey.hasPrefix("mood:"), let raw = Int(storageKey.dropFirst(5)), let m = Mood(rawValue: raw) {
                self = .mood(m)
            } else if storageKey.hasPrefix("tag:"), storageKey.count > 4 {
                self = .tag(String(storageKey.dropFirst(4)))
            } else if storageKey.hasPrefix("smart:"), storageKey.count > 6 {
                self = .smartFolder(String(storageKey.dropFirst(6)))
            } else {
                return nil
            }
        }
    }

    /// Collection filters stay inside the Journal workspace. Reflective pages
    /// intentionally take over the content area instead of inheriting the list.
    var workspace: JournalWorkspace {
        switch self {
        case .today: .today
        case .calendar: .calendar
        case .map: .map
        case .insights: .insights
        case .onThisDay: .onThisDay
        case .all, .favorites, .thisWeek, .mood, .archive, .hidden, .trash, .tag, .smartFolder: .journal
        }
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let newEntry = Notification.Name("OmegaJournal.newEntry")
    static let newFromTemplate = Notification.Name("OmegaJournal.newFromTemplate")
    static let focusSearch = Notification.Name("OmegaJournal.focusSearch")
    static let lockHiddenEntries = Notification.Name("OmegaJournal.lockHiddenEntries")
    static let selectNextEntry = Notification.Name("OmegaJournal.selectNextEntry")
    static let selectPreviousEntry = Notification.Name("OmegaJournal.selectPreviousEntry")
    static let showShortcuts = Notification.Name("OmegaJournal.showShortcuts")
    static let quitTimeSave = Notification.Name("OmegaJournal.quitTimeSave")
}

// MARK: - Drop import filter

enum ShellImportFilter {
    /// File URLs that look like markdown documents (.md / .markdown).
    static func markdownFiles(in urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL && ["md", "markdown"].contains($0.pathExtension.lowercased()) }
    }
}

// MARK: - Entry keyboard navigation

enum ShellEntryNavigation {
    /// Next/previous id in `ids` relative to `current`; clamps at the ends and
    /// selects the first entry when nothing (or something not listed) is selected.
    static func step(_ delta: Int, from current: String?, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let i = ids.firstIndex(of: current) else {
            return delta >= 0 ? ids.first : ids.last
        }
        return ids[min(max(i + delta, 0), ids.count - 1)]
    }
}

// MARK: - Drops and Quick Capture

/// Markdown drops and Quick Capture delivery, kept out of ContentView.body so
/// the main view chain stays cheap for the type checker. Menu commands run on
/// the focused window directly (`W2ShellWindowCommands`); the broadcast
/// receivers they replaced are gone.
struct ShellEntryCommands: ViewModifier {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let markdown = ShellImportFilter.markdownFiles(in: urls)
                guard !markdown.isEmpty else { return false }
                selection = .all
                vm.importMarkdown(from: markdown)
                return true
            }
            .onReceive(NotificationCenter.default.publisher(for: .quickCapture)) { _ in
                vm.drainQuickCaptureInbox()
            }
            // Captures made before this window existed (launch gate) are queued.
            .onAppear { vm.drainQuickCaptureInbox() }
    }
}

// MARK: - Navigation / lifecycle receivers

struct ShellLifecycle: ViewModifier {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?
    @Binding var showTemplatePicker: Bool
    @Binding var storedSelection: String
    @Binding var didRestore: Bool

    func body(content: Content) -> some View {
        content
        .onAppear {
            guard !didRestore else { return }
            didRestore = true
            selection = SidebarItem(storageKey: storedSelection) ?? .today
        }
        .onChange(of: selection) { _, next in
            if let next { storedSelection = next.storageKey }
            if next == .hidden { W2ShellTips.hiddenEntriesOpened() }
            // A bulk selection is meaningful only within the collection in
            // which it was made. Never carry it into another library/storage
            // destination or a reflective workspace.
            vm.clearBulkSelection()
            guard let next, !next.workspace.usesEntryCollection, vm.isEditing else { return }
            vm.flushPendingSave()
            vm.stopEditing()
        }
        .onReceive(NotificationCenter.default.publisher(for: .newEntry)) { note in
            guard W2ShellCommandRouting.accepts(note, vm: vm) else { return }
            selection = .all
            vm.createEntry()
        }
        .onReceive(NotificationCenter.default.publisher(for: .newFromTemplate)) { note in
            guard W2ShellCommandRouting.accepts(note, vm: vm) else { return }
            selection = .all
            showTemplatePicker = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .lockHiddenEntries)) { _ in
            // Every window obeys: the first locks the shared session, the
            // others close a hidden entry's editor (W2ShellHiddenRelock).
            W2ShellWindowRegistry.closeHiddenEditor(vm)
            vm.lockHiddenEntries()
        }

        .onReceive(NotificationCenter.default.publisher(for: .quitTimeSave)) { _ in
            // Quit is in progress and this call runs synchronously — flush
            // regardless of the `isEditing` guard used for workspace switches,
            // otherwise the final keystrokes of an edit session are lost.
            vm.flushPendingSave()
        }
    }
}

// MARK: - Review reminder receiver

/// Tapping a weekly/monthly review notification queues it in `ReviewRequestInbox` and
/// posts `.reviewRequested` (see `NotificationPresenter`); open Today and save that
/// period's review. A click that launched the app arrives before this view exists,
/// so the shell also drains the inbox when it first appears.
struct ShellReviewRequests: ViewModifier {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .reviewRequested)) { _ in handlePending() }
            .onAppear { handlePending() }
    }

    private func handlePending() {
        guard let request = ReviewRequestInbox.take(),
              JournalViewModel.reviewPeriod(fromRequest: request) != nil else { return }
        selection = .today
        vm.handleReviewRequest(userInfo: request)
    }
}
