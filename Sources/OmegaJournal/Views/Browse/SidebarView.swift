import SwiftUI
import OmegaJournalCore

// MARK: - Sidebar

struct SidebarView: View {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?
    private let theme = ThemeManager.shared
    private var auth: BiometricAuth { vm.auth }

    // Collapsed/expanded state of every section persists across launches.
    @AppStorage(ShellPrefs.sidebarLibraryExpanded) private var libraryExpanded = true
    @AppStorage(ShellPrefs.sidebarReflectExpanded) private var reflectExpanded = true
    @AppStorage(ShellPrefs.sidebarNotebooksExpanded) private var notebooksExpanded = true
    @AppStorage(ShellPrefs.sidebarSmartExpanded) private var smartExpanded = true
    @AppStorage(ShellPrefs.sidebarTagsExpanded) private var tagsExpanded = true
    @AppStorage(ShellPrefs.sidebarMoodsExpanded) private var moodsExpanded = false
    @AppStorage(ShellPrefs.sidebarStorageExpanded) private var storageExpanded = true
    /// Newline-separated tag paths whose children are folded away.
    @AppStorage(ShellPrefs.sidebarCollapsedTags) private var collapsedTagsRaw = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @State private var smartFolderDraft: SmartFolder?
    @State private var showTagManager = false
    @State private var journalDraft: JournalDraft?
    @State private var dropTarget: String?
    /// Persisted like every other sidebar disclosure, so the long tag list
    /// stays open across launches.
    @AppStorage(ShellSidebarPrefs.showAllTagsKey) private var showAllTags = false
    /// Tags shown before "Show all" — keeps the sidebar scannable.
    static let collapsedTagLimit = 6
    @FocusState private var sidebarFocused: Bool
    @State private var typeSelect = W2BrowseTypeSelect()

    struct JournalDraft: Identifiable { let id = UUID(); var journal: Journal? }

    private var collapsedTags: Set<String> { SidebarTagsSection.collapsed(collapsedTagsRaw) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.25)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("Today") {
                        ForEach(SidebarItem.Section.today.items, id: \.self) { row($0) }
                    }

                    disclosureSection("Library", isExpanded: $libraryExpanded) {
                        ForEach(SidebarItem.Section.library.items, id: \.self) { row($0) }
                    }

                    disclosureSection("Reflect", isExpanded: $reflectExpanded) {
                        ForEach(SidebarItem.Section.reflect.items, id: \.self) { row($0) }
                    }

                    if !vm.smartFolders.filter(\.isPinned).isEmpty { pinnedSection }

                    notebooksSection

                    smartFoldersSection

                    // Storage sits above the open-ended lists so Archive / Hidden /
                    // Trash never get pushed below the fold by a long tag list.
                    disclosureSection("Storage", isExpanded: $storageExpanded) {
                        // Storage rows carry extras (drop target, tip), so they are
                        // listed by hand; `keyboardOrder` reads the same table group.
                        row(.archive, dropTargetId: "archive") { ids in
                            vm.dropEntriesOnArchive(ids: ids)
                        }
                        row(.hidden)
                            .w2ShellTip(W2ShellHiddenEntriesTip(), arrowEdge: .leading)
                        row(.trash)
                    }

                    disclosureSection("Moods", isExpanded: $moodsExpanded) {
                        ForEach(Mood.allCases) { mood in
                            if (vm.sidebarBadge(for: .mood(mood)) ?? 0) > 0 { row(.mood(mood)) }
                        }
                    }

                    if !vm.tagTree.isEmpty {
                        SidebarTagsSection(vm: vm, selection: $selection, isExpanded: $tagsExpanded,
                                           showAll: $showAllTags, collapsedRaw: $collapsedTagsRaw,
                                           dropTarget: $dropTarget, showTagManager: $showTagManager)
                    }

                    SidebarGoalsCard(goals: vm.goals)
                }
                .padding(.horizontal, OmegaTheme.Spacing.ms)
                .padding(.top, OmegaTheme.Spacing.ms)
                // Room for the last row to scroll fully clear of the fade.
                .padding(.bottom, Self.bottomFade + OmegaTheme.Spacing.s)
            }
            .scrollContentBackground(.hidden)
            // Scroll-edge fade: rows dissolve into the footer instead of being
            // cut in half by it (the last tag row looked hidden behind the
            // New Entry bar).
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.bottomFade)
                }
            }
            .focusable()
            // Keeps ↑/↓ selection, but no focus ring boxing the whole sidebar
            // on every click — the selected row's highlight already shows
            // where you are.
            .focusEffectDisabled()
            .focused($sidebarFocused)
            // Keys belong to the command palette while it's open (it floats
            // over the sidebar, which may still hold keyboard focus).
            .onKeyPress(.upArrow) {
                guard !vm.showCommandPalette else { return .ignored }
                moveSelection(-1); return .handled
            }
            .onKeyPress(.downArrow) {
                guard !vm.showCommandPalette else { return .ignored }
                moveSelection(1); return .handled
            }
            .onKeyPress(.home) { vm.showCommandPalette ? .ignored : jump(toFirst: true) }
            .onKeyPress(.end) { vm.showCommandPalette ? .ignored : jump(toFirst: false) }
            // Type-select like a system sidebar: "ca" → Calendar, "t" "t" cycles.
            .onKeyPress(characters: .alphanumerics, phases: .down) { press in
                guard !vm.showCommandPalette,
                      press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                return typeSelect(press.characters)
            }

            Divider().opacity(0.25)
            SidebarFooter(vm: vm, selection: $selection)
        }
        .background(W2BrowseSidebarBackground(tint: theme.sidebarColor))
        .sheet(item: $smartFolderDraft) { draft in
            SmartFolderEditor(vm: vm, folder: draft) { saved in
                if let saved { selection = .smartFolder(saved.id) }
            }
        }
        .sheet(isPresented: $showTagManager) {
            // Rename/merge/delete results toast while the manager stays open.
            TagManagerView(vm: vm)
                .modifier(WindowToastHost(vm: vm))
        }
        .sheet(item: $journalDraft) { draft in
            NotebookEditor(vm: vm, journal: draft.journal)
        }
        // Opens the native Settings window (one per app, not per window) on About.
        .onChange(of: vm.windowRequests.latest) { _, _ in
            guard vm.windowRequests.take(.showShortcuts) else { return }
            SettingsNavigation.shared.section = .about
            openSettings()
        }
    }

    /// Keyboard navigation through the destinations that are on screen, in
    /// on-screen order. Rows in collapsed sections are skipped (they used to
    /// be selected invisibly), and expanded mood rows are reachable too.
    private var keyboardOrder: [SidebarItem] {
        typealias G = ShellSidebarKeyboard.Group<SidebarItem>
        var groups: [G] = [
            G(SidebarItem.Section.today.items),
            G(SidebarItem.Section.library.items, isExpanded: libraryExpanded),
            G(SidebarItem.Section.reflect.items, isExpanded: reflectExpanded),
            G(vm.smartFolders.filter(\.isPinned).map { .smartFolder($0.id) }),
            G(vm.smartFolders.filter { !$0.isPinned }.map { .smartFolder($0.id) }, isExpanded: smartExpanded),
            G(SidebarItem.Section.storage.items, isExpanded: storageExpanded),
            G(Mood.allCases.map { SidebarItem.mood($0) }.filter { (vm.sidebarBadge(for: $0) ?? 0) > 0 },
              isExpanded: moodsExpanded),
        ]
        if !vm.tagTree.isEmpty {
            let visible = SidebarTagsSection.visibleNodes(
                TagTree.flatten(vm.tagTree, collapsed: collapsedTags), showAll: showAllTags, selection: selection)
            groups.append(G(visible.map { .tag($0.path) }, isExpanded: tagsExpanded))
        }
        return ShellSidebarKeyboard.order(groups, current: selection)
    }

    /// Fade height at the bottom edge of the sidebar scroll view.
    static let bottomFade: CGFloat = 18

    private func jump(toFirst: Bool) -> KeyPress.Result {
        let order = keyboardOrder
        guard let target = toFirst ? order.first : order.last, target != selection else { return .ignored }
        selection = target
        vm.selectedEntryId = nil
        return .handled
    }

    private func typeSelectTitle(_ item: SidebarItem) -> String { vm.sidebarTitle(for: item) }

    private func typeSelect(_ text: String) -> KeyPress.Result {
        let order = keyboardOrder
        let current = selection.flatMap { order.firstIndex(of: $0) }
        guard let index = typeSelect.type(text, at: ProcessInfo.processInfo.systemUptime,
                                          titles: order.map(typeSelectTitle), current: current) else { return .ignored }
        let target = order[index]
        if target != selection {
            selection = target
            vm.selectedEntryId = nil
        }
        return .handled
    }

    private func moveSelection(_ delta: Int) {
        guard let next = ShellSidebarKeyboard.step(delta, from: selection, in: keyboardOrder),
              next != selection else { return }
        selection = next
        vm.selectedEntryId = nil
    }

    // MARK: Notebooks

    private var notebooksSection: some View {
        disclosureSection("Notebooks", isExpanded: $notebooksExpanded, trailing: {
            sectionAddButton("New notebook") { journalDraft = JournalDraft(journal: nil) }
        }) {
            notebookRow(nil)
            ForEach(vm.journals) { j in notebookRow(j) }
            if !auth.isAuthenticated && vm.hiddenCount > 0 {
                Text("Counts exclude hidden entries while locked.")
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor.opacity(0.8))
                    .padding(.horizontal, OmegaTheme.Spacing.s).padding(.top, OmegaTheme.Spacing.xxs)
            }
        }
    }

    private func notebookRow(_ journal: Journal?) -> some View {
        let isActive = vm.activeJournalId == journal?.id
        let count = journal.map { vm.journalCounts[$0.id] ?? 0 } ?? vm.journalCounts.values.reduce(0, +)
        let color = journal.flatMap { TagColors.rgb(hex: $0.colorHex) }.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? theme.secondaryTextColor
        let name = journal?.name ?? "All notebooks"
        return SidebarRowButton(
            title: name, icon: nil, dot: color, badge: count, indent: 0,
            isSelected: isActive, tint: color, theme: theme, isDropTarget: dropTarget == "nb:\(journal?.id ?? "")",
            style: .scope
        ) {
            vm.setActiveJournal(journal?.id)
        }
        .contextMenu {
            if let journal {
                Button("Edit Notebook…") { journalDraft = JournalDraft(journal: journal) }
                if !journal.isDefault {
                    Divider()
                    Button("Delete Notebook", role: .destructive) { vm.deleteJournal(journal) }
                }
            }
        }
        .dropDestination(for: String.self, action: { items, _ in
            guard let journal else { return false }
            let ids = items.flatMap(EntryDragPayload.decode)
            guard !ids.isEmpty else { return false }
            vm.moveToJournal(ids: ids, journalId: journal.id)
            return true
        }, isTargeted: { dropTarget = $0 ? "nb:\(journal?.id ?? "")" : (dropTarget == "nb:\(journal?.id ?? "")" ? nil : dropTarget) })
        .accessibilityLabel(isActive ? "\(name), current notebook" : "Switch to \(name)")
        .omegaTooltip(isActive ? "Showing \(name)" : "Show only \(name)")
    }

    // MARK: Smart folders

    private var pinnedSection: some View {
        section("Pinned") {
            ForEach(vm.smartFolders.filter(\.isPinned)) { folder in
                row(.smartFolder(folder.id))
                    .contextMenu { folderMenu(folder) }
            }
        }
    }

    @ViewBuilder
    private func folderMenu(_ folder: SmartFolder) -> some View {
        Button(folder.isPinned ? "Unpin from Top" : "Pin to Top") { vm.togglePinSmartFolder(folder) }
        Button("Edit Smart Folder…") { smartFolderDraft = folder }
        Divider()
        Button("Delete Smart Folder", role: .destructive) {
            if selection == .smartFolder(folder.id) { selection = .all }
            vm.deleteSmartFolder(folder)
        }
    }

    private var smartFoldersSection: some View {
        disclosureSection("Smart folders", isExpanded: $smartExpanded, trailing: {
            sectionAddButton("New smart folder") { smartFolderDraft = SmartFolder(name: "") }
        }) {
            if vm.smartFolders.isEmpty {
                Text("Save a search or build a folder from tags, moods, dates and more.")
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.horizontal, OmegaTheme.Spacing.s).padding(.vertical, OmegaTheme.Spacing.xs)
            }
            ForEach(vm.smartFolders.filter { !$0.isPinned }) { folder in
                row(.smartFolder(folder.id))
                    .contextMenu { folderMenu(folder) }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accentColor, theme.accentColor.opacity(0.55)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: OmegaTheme.scaled(26), height: OmegaTheme.scaled(26))
                Text("Ω")
                    .font(OmegaTheme.font(.bodyLarge, .bold, design: .serif))
                    .foregroundStyle(theme.onAccentColor)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Omega Journal")
                    .font(OmegaTheme.font(.body, .semibold, design: .serif))
                    .foregroundStyle(theme.titleTextColor)
                Text("\(vm.entries.count) entries · \(vm.totalWordCount.formatted()) words")
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            Spacer()
        }
        .padding(.horizontal, OmegaTheme.Spacing.ml)
        .padding(.vertical, OmegaTheme.Spacing.m)
    }

    // MARK: Building blocks

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            OmegaEyebrow(verbatim: title)
                .padding(.horizontal, OmegaTheme.Spacing.s)
                .padding(.top, OmegaTheme.Spacing.ms)
                .padding(.bottom, OmegaTheme.Spacing.xs)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func disclosureSection<C: View>(_ title: String, isExpanded: Binding<Bool>,
                                            @ViewBuilder trailing: @escaping () -> some View = { EmptyView() },
                                            @ViewBuilder content: @escaping () -> C) -> some View {
        SidebarDisclosureSection(title: title, isExpanded: isExpanded, trailing: trailing, content: content)
    }

    private func sectionAddButton(_ label: String, icon: String = "plus", action: @escaping () -> Void) -> some View {
        SidebarSectionAddButton(label: label, icon: icon, action: action)
    }

    /// A destination row: title, icon and badge come from the destination
    /// table (`SidebarItem.descriptor`, `vm.sidebarBadge(for:)`).
    private func row(_ item: SidebarItem, dropTargetId: String? = nil,
                     onDrop: (([String]) -> Void)? = nil) -> some View {
        let base = SidebarRowButton(
            title: vm.sidebarTitle(for: item), icon: item.icon, dot: nil, badge: vm.sidebarBadge(for: item), indent: 0,
            isSelected: selection == item, tint: tint(for: item), theme: theme,
            isDropTarget: dropTargetId != nil && dropTarget == dropTargetId
        ) {
            selection = item
            vm.selectedEntryId = nil
        }
        return Group {
            if let onDrop {
                base.dropDestination(for: String.self, action: { items, _ in
                    let ids = items.flatMap(EntryDragPayload.decode)
                    guard !ids.isEmpty else { return false }
                    onDrop(ids)
                    return true
                }, isTargeted: { on in dropTarget = on ? dropTargetId : (dropTarget == dropTargetId ? nil : dropTarget) })
            } else {
                base
            }
        }
    }

    private func tint(for item: SidebarItem) -> Color {
        if case .mood(let m) = item { return m.color }
        if case .trash = item { return theme.dangerColor }
        return theme.accentColor
    }
}

// MARK: - Sidebar Row

struct SidebarRowButton: View {
    enum Disclosure { case expanded, collapsed }
    /// `.destination` rows are where you are (filled highlight). `.scope` rows
    /// filter the current destination (notebooks) and show a checkmark instead,
    /// so two rows never look like competing "current page" selections.
    enum Style { case destination, scope }

    let title: String
    let icon: String?
    let dot: Color?
    let badge: Int?
    let indent: Int
    let isSelected: Bool
    let tint: Color
    let theme: ThemeManager
    var isDropTarget = false
    var disclosure: Disclosure? = nil
    var onDisclosure: (() -> Void)? = nil
    var style: Style = .destination
    let action: () -> Void

    private var showsFill: Bool { isSelected && style == .destination }

    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 4) {
            if indent > 0 { Spacer().frame(width: CGFloat(indent) * 12) }
            if let disclosure {
                Button { onDisclosure?() } label: {
                    Image(systemName: "chevron.right")
                        .font(OmegaTheme.font(.meta, .bold))
                        .foregroundStyle(theme.secondaryTextColor)
                        .rotationEffect(.degrees(disclosure == .expanded ? 90 : 0))
                        .frame(width: OmegaTheme.scaled(12), height: OmegaTheme.scaled(16))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(disclosure == .expanded ? "Collapse \(title)" : "Expand \(title)")
            } else if dot != nil {
                Spacer().frame(width: OmegaTheme.scaled(12))
            }
            Button(action: action) {
                HStack(spacing: 8) {
                    if let dot {
                        Circle().fill(dot).frame(width: 8, height: 8).frame(width: OmegaTheme.scaled(15))
                    } else if let icon {
                        Image(systemName: icon)
                            .font(OmegaTheme.font(.meta, .medium))
                            .foregroundStyle(isSelected ? tint : theme.secondaryTextColor)
                            .frame(width: OmegaTheme.scaled(15))
                    }
                    Text(title)
                        .font(OmegaTheme.font(.caption, isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? theme.titleTextColor : theme.bodyTextColor)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isSelected && style == .scope {
                        Image(systemName: "checkmark")
                            .font(OmegaTheme.font(.meta, .bold))
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                    }
                    if let badge, badge > 0 {
                        // Subtle: plain tabular number, no capsule unless selected.
                        Text("\(badge)")
                            .font(OmegaTheme.font(.meta, .regular, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(showsFill ? tint : theme.secondaryTextColor.opacity(0.8))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, OmegaTheme.Spacing.s)
        .padding(.vertical, OmegaTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip, style: .continuous)
                .fill(isDropTarget ? tint.opacity(0.28) : (showsFill ? tint.opacity(0.16) : (hover ? theme.titleTextColor.opacity(0.05) : .clear)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip, style: .continuous)
                .strokeBorder(isDropTarget ? tint.opacity(0.8) : .clear, lineWidth: 1.5)
        )
        .overlay(alignment: .leading) {
            if showsFill {
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.hairline)
                    .fill(tint)
                    .frame(width: 2.5, height: OmegaTheme.scaled(14))
                    .offset(x: -1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityValue(badge.map { $0 > 0 ? "\($0) \($0 == 1 ? "entry" : "entries")" : "" } ?? "")
        .onHover { hover = $0 }
        .animation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion), value: hover)
        .animation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion), value: isDropTarget)
    }
}
