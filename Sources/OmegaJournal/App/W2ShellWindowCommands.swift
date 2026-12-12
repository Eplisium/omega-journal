import AppKit
import SwiftUI
import OmegaJournalCore

// MARK: - Per-window menu commands
//
// Each journal window (and each one-entry window) owns one
// `W2ShellWindowCommands` and publishes it with `focusedSceneValue`, together
// with a value snapshot of what applies right now. `W2ShellMenuCommands`
// reads the focused window's pair, so the menu bar shows that window's state
// ("Pin" / "Unpin", disabled items) and runs the command on that window only.
// Menu items used to post NotificationCenter broadcasts that every window
// obeyed: with two windows Pin toggled twice and New Entry made two entries.

@MainActor
final class W2ShellWindowCommands {
    weak var vm: JournalViewModel?
    let isEntryWindow: Bool
    /// Set by the window on every render; bindings into its @State.
    var selection: Binding<SidebarItem?>?
    var showTemplatePicker: Binding<Bool>?
    var openWindow: OpenWindowAction?
    /// The entry a one-entry window shows.
    var entryId: String?

    init(isEntryWindow: Bool = false) {
        self.isEntryWindow = isEntryWindow
    }

    /// The entry menu commands act on.
    var targetEntry: JournalEntry? {
        guard let vm else { return nil }
        if isEntryWindow, let entryId { return vm.entry(id: entryId) ?? vm.db.fetchEntry(id: entryId) }
        return vm.selectedEntry
    }

    func state(assistAvailable: Bool) -> W2ShellEntryCommandState {
        guard let vm else { return .none }
        let entry = targetEntry
        return W2ShellEntryCommandState(
            hasEntry: entry != nil,
            isTrashed: entry?.isTrashed ?? false,
            isPinned: entry?.isPinned ?? false,
            isFavorite: entry?.isFavorite ?? false,
            isArchived: entry?.isArchived ?? false,
            isLockedHidden: (entry?.isHidden ?? false) && vm.hiddenLocked,
            isEditing: vm.isEditing,
            isZenMode: vm.isZenMode,
            isPaletteOpen: vm.showCommandPalette,
            showsEntryList: !isEntryWindow && (selection?.wrappedValue?.workspace ?? .today).usesEntryCollection,
            isEntryWindow: isEntryWindow,
            assistAvailable: assistAvailable)
    }

    private func select(_ item: SidebarItem) { selection?.wrappedValue = item }

    // MARK: Perform

    func perform(_ id: W2ShellMenuCommandID) {
        guard let vm else { return }
        if isEntryWindow, W2ShellEntryCommandState.isAppWide(id) {
            // A one-entry window has no list: app-wide commands go to a journal window.
            W2ShellCommandRouting.performAppWide(id, excluding: self)
            return
        }
        switch id {
        case .newEntry:
            select(.all)
            vm.createEntry()
        case .newFromTemplate:
            select(.all)
            showTemplatePicker?.wrappedValue = true
        case .newFromPrompt:
            select(.all)
            vm.createEntryFromPrompt()
        case .importEntries:
            ImportExportPanels.showImportPanel(vm: vm)
        case .openInNewWindow:
            guard let entry = targetEntry, !entry.isTrashed else { return }
            vm.flushPendingSave()
            openWindow?(id: W2ShellEntryWindow.sceneID, value: entry.id)
        case .find:
            find(vm: vm)
        case .searchAllEntries:
            vm.filter = .empty
            focusListSearch(vm: vm, forceLibrary: true)
        case .editEntry:
            guard selection?.wrappedValue != .trash, let entry = targetEntry, !entry.isTrashed else { return }
            vm.startEditing(entry)
        case .togglePin:
            if let entry = targetEntry, !entry.isTrashed { vm.togglePin(entry) }
        case .toggleFavorite:
            if let entry = targetEntry, !entry.isTrashed { vm.toggleFavorite(entry) }
        case .toggleArchive:
            if let entry = targetEntry, !entry.isTrashed { vm.toggleArchive(entry) }
        case .duplicate:
            if let entry = targetEntry, !entry.isTrashed { vm.duplicate(entry) }
        case .exportEntry:
            guard let entry = targetEntry else { return }
            if vm.selectedEntryId != entry.id { vm.select(entry) }
            ImportExportPanels.exportCurrentEntry(vm: vm)
        case .askJournal:
            W2ShellTips.askJournalUsed()
            W2ShellCommandRouting.post(.showAskJournal, to: vm)
        case .suggestTitleAndTags:
            W2ShellCommandRouting.post(.suggestTitleAndTags, to: vm)
        case .goDeeper:
            W2ShellCommandRouting.post(.goDeeperInEntry, to: vm)
        case .nextEntry:
            W2ShellCommandRouting.post(.selectNextEntry, to: vm)
        case .previousEntry:
            W2ShellCommandRouting.post(.selectPreviousEntry, to: vm)
        case .commandPalette:
            vm.showCommandPalette.toggle()
            if vm.showCommandPalette { W2ShellTips.commandPaletteUsed() }
        case .zenMode:
            if vm.editingEntryId != nil { vm.isZenMode.toggle() }
        case .showToday, .showJournal, .showCalendar, .showInsights:
            // The destination table names the place each View-menu command shows.
            if let item = SidebarItem.destination(for: id) { select(item) }
        case .lockHiddenEntries:
            W2ShellWindowRegistry.shared.lockHiddenEntriesEverywhere()
        case .formatBold, .formatItalic, .formatStrikethrough, .formatCode,
             .formatHeading1, .formatHeading2, .formatHeading3,
             .formatBulletList, .formatNumberedList, .formatChecklist, .formatToggleTask, .formatQuote,
             .formatLink, .formatCodeBlock, .formatDivider:
            if let command = Self.markdownCommand(for: id) {
                NotificationCenter.default.post(name: .formatCommand, object: command,
                                                userInfo: [W2ShellCommandRouting.targetKey: vm])
            }
        }
    }

    static func markdownCommand(for id: W2ShellMenuCommandID) -> MarkdownCommand? {
        switch id {
        case .formatBold: .bold
        case .formatItalic: .italic
        case .formatStrikethrough: .strikethrough
        case .formatCode: .code
        case .formatHeading1: .heading1
        case .formatHeading2: .heading2
        case .formatHeading3: .heading3
        case .formatBulletList: .bulletList
        case .formatNumberedList: .numberedList
        case .formatChecklist: .checkbox
        case .formatToggleTask: .toggleTask
        case .formatQuote: .quote
        case .formatLink: .link
        case .formatCodeBlock: .codeBlock
        case .formatDivider: .divider
        default: nil
        }
    }

    private func find(vm: JournalViewModel) {
        if vm.editingEntryId != nil, NSApp.keyWindow?.firstResponder is NSTextView {
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            if NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: item) { return }
        }
        guard !isEntryWindow else { return }
        focusListSearch(vm: vm)
    }

    /// The search field only exists in the Journal workspace, so switch there
    /// first and focus on the next runloop turn once the field is on screen.
    private func focusListSearch(vm: JournalViewModel, forceLibrary: Bool = false) {
        if forceLibrary || !(selection?.wrappedValue?.workspace ?? .today).usesEntryCollection {
            select(.all)
        }
        DispatchQueue.main.async {
            W2ShellCommandRouting.post(.focusSearch, to: vm)
        }
    }
}

// MARK: - Routing helpers

@MainActor
enum W2ShellCommandRouting {
    /// `userInfo` key naming the window model a notification is meant for.
    static let targetKey = "w2shell.targetWindowModel"

    /// Posts a notification meant for one window. Receivers in views that
    /// filter with `accepts(_:vm:)` act only in that window.
    static func post(_ name: Notification.Name, to vm: JournalViewModel, object: Any? = nil) {
        NotificationCenter.default.post(name: name, object: object, userInfo: [targetKey: vm])
    }

    /// Whether the window owning `vm` should act on `note`: the named target
    /// if the poster chose one, else the command-target window (key window
    /// first) — so a broadcast from a view is obeyed once, not per window.
    static func accepts(_ note: Notification, vm: JournalViewModel,
                        registry: W2ShellWindowRegistry = .shared) -> Bool {
        if let target = note.userInfo?[targetKey] as AnyObject? { return target === vm }
        return registry.isCommandTarget(vm)
    }

    /// App-wide command with no (journal) window focused: run it in the
    /// command-target journal window and bring that window forward.
    static func performAppWide(_ id: W2ShellMenuCommandID, excluding: W2ShellWindowCommands? = nil,
                               registry: W2ShellWindowRegistry = .shared) {
        guard let vm = registry.commandTarget(kind: .journal),
              let commands = registry.commands(for: vm), commands !== excluding else { return }
        registry.window(for: vm)?.makeKeyAndOrderFront(nil)
        commands.perform(id)
    }
}

// MARK: - Focused value

struct W2ShellCommandContext: Equatable {
    let state: W2ShellEntryCommandState
    let actions: W2ShellWindowCommands

    static func == (a: W2ShellCommandContext, b: W2ShellCommandContext) -> Bool {
        a.state == b.state && a.actions === b.actions
    }
}

struct W2ShellCommandContextKey: FocusedValueKey {
    typealias Value = W2ShellCommandContext
}

extension FocusedValues {
    var w2ShellCommands: W2ShellCommandContext? {
        get { self[W2ShellCommandContextKey.self] }
        set { self[W2ShellCommandContextKey.self] = newValue }
    }
}

/// Publishes a window's commands to the menu bar. Its own modifier so the
/// observation (selected entry, editing, palette) re-renders only this.
struct W2ShellCommandPublishing: ViewModifier {
    let vm: JournalViewModel
    let commands: W2ShellWindowCommands
    var selection: Binding<SidebarItem?>?
    var showTemplatePicker: Binding<Bool>?
    var entryId: String?
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        commands.vm = vm
        commands.selection = selection
        commands.showTemplatePicker = showTemplatePicker
        commands.openWindow = openWindow
        W2ShellWindowOpener.openWindow = openWindow
        if let entryId { commands.entryId = entryId }
        let state = commands.state(assistAvailable: SmartAssist.availability.isAvailable)
        return content.focusedSceneValue(\.w2ShellCommands, W2ShellCommandContext(state: state, actions: commands))
    }
}

// MARK: - Menu bar

extension W2ShellShortcut {
    var keyboardShortcut: KeyboardShortcut {
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        let equivalent: KeyEquivalent = switch key {
        case .character(let c): KeyEquivalent(c)
        case .returnKey: .return
        case .escape: .escape
        case .delete: .delete
        case .tab: .tab
        case .space: .space
        case .upArrow: .upArrow
        case .downArrow: .downArrow
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        }
        return KeyboardShortcut(equivalent, modifiers: modifiers)
    }
}

/// The app's menus. A `Commands` of its own (not the App body) so focus
/// changes re-render only the menus — the App struct stays free of state
/// that changes during layout (see `QuickCapturePresence`).
struct W2ShellMenuCommands: Commands {
    @FocusedValue(\.w2ShellCommands) private var focused

    private var state: W2ShellEntryCommandState { focused?.state ?? .none }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newEntry)
            item(.newFromTemplate)
            item(.newFromPrompt)
            Divider()
            item(.openInNewWindow)
        }

        CommandGroup(after: .newItem) {
            Divider()
            item(.importEntries)
        }

        CommandMenu("Format") {
            item(.formatBold)
            item(.formatItalic)
            item(.formatStrikethrough)
            item(.formatCode)
            Divider()
            item(.formatHeading1)
            item(.formatHeading2)
            item(.formatHeading3)
            Divider()
            item(.formatBulletList)
            item(.formatNumberedList)
            item(.formatChecklist)
            item(.formatToggleTask)
            item(.formatQuote)
            Divider()
            item(.formatLink)
            item(.formatCodeBlock)
            item(.formatDivider)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            item(.find)
            item(.searchAllEntries)
        }

        CommandMenu("Entry") {
            item(.editEntry)
            item(.togglePin)
            item(.toggleFavorite)
            item(.toggleArchive)
            item(.duplicate)
            item(.exportEntry)
            // On-device writing help (Apple Intelligence). Hidden where it can't run.
            if SmartAssist.availability.isAvailable {
                Divider()
                item(.askJournal)
                item(.suggestTitleAndTags)
                item(.goDeeper)
            }
            Divider()
            item(.nextEntry)
            item(.previousEntry)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            item(.commandPalette)
            item(.zenMode)
            Divider()
            item(.showToday)
            item(.showJournal)
            item(.showCalendar)
            item(.showInsights)
            Divider()
            item(.lockHiddenEntries)
        }

        CommandGroup(replacing: .help) {
            // App Store: support page + privacy policy, no GitHub. Direct: GitHub help/issues + privacy policy.
            ForEach(MASSandboxHelpMenu.items(for: AppEnvironment.channel)) { item in
                Button(item.title) {
                    switch item.action {
                    case .open(let url): NSWorkspace.shared.open(url)
                    case .showShortcuts: NotificationCenter.default.post(name: .showShortcuts, object: nil)
                    }
                }
            }
            Divider()
            Button("Reveal Diagnostics") { W2EngDiagnostics.revealInFinder() }
            // "Check for Updates…" — empty in the App Store build.
            W2EngUpdateMenuItems()
        }
    }

    private func item(_ id: W2ShellMenuCommandID) -> some View {
        Button(state.title(for: id)) { Self.run(id, focused: focused) }
            .keyboardShortcut(W2ShellShortcutMap.shortcut(for: id)?.keyboardShortcut)
            .disabled(!Self.isEnabled(id, focused: focused))
    }

    static func isEnabled(_ id: W2ShellMenuCommandID, focused: W2ShellCommandContext?) -> Bool {
        if let focused { return focused.state.isEnabled(id) }
        // No journal window focused (Settings, Quick Capture): app-wide
        // commands go to the last journal window, if there is one.
        return W2ShellEntryCommandState.isAppWide(id) && W2ShellWindowRegistry.shared.commandTarget(kind: .journal) != nil
    }

    static func run(_ id: W2ShellMenuCommandID, focused: W2ShellCommandContext?) {
        if let focused {
            focused.actions.perform(id)
        } else if W2ShellEntryCommandState.isAppWide(id) {
            W2ShellCommandRouting.performAppWide(id)
        }
    }
}
