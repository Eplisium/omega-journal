import SwiftUI
import OmegaJournalCore

// MARK: - Sidebar sections
//
// The sidebar's self-contained parts as their own structs, so e.g. a goal
// progress update re-runs only the goals card, not the whole sidebar.

/// A collapsible sidebar group: caps title + chevron, optional trailing
/// accessory while expanded, then its rows.
struct SidebarDisclosureSection<Trailing: View, Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    private let theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, isExpanded: Binding<Bool>, @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self._isExpanded = isExpanded
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        OmegaEyebrow(verbatim: title)
                        Image(systemName: "chevron.right")
                            .font(OmegaTheme.font(.meta, .bold))
                            .foregroundStyle(theme.secondaryTextColor)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title.capitalized) section")
                .accessibilityValue(isExpanded ? "expanded" : "collapsed")
                .accessibilityHint("Double tap to \(isExpanded ? "collapse" : "expand")")
                if isExpanded { trailing() }
            }
            .padding(.horizontal, OmegaTheme.Spacing.s)
            .padding(.top, OmegaTheme.Spacing.ms)
            .padding(.bottom, OmegaTheme.Spacing.xs)

            if isExpanded { content() }
        }
    }
}

/// The small icon button beside a section title (add notebook, manage tags…).
struct SidebarSectionAddButton: View {
    let label: String
    var icon: String = "plus"
    let action: () -> Void
    private let theme = ThemeManager.shared

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.meta, .semibold))
                .foregroundStyle(theme.secondaryTextColor)
                .frame(width: OmegaTheme.scaled(20), height: OmegaTheme.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .omegaTooltip(label)
    }
}

// MARK: Tags (nested, colored, drop targets)

struct SidebarTagsSection: View {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?
    @Binding var isExpanded: Bool
    @Binding var showAll: Bool
    @Binding var collapsedRaw: String
    @Binding var dropTarget: String?
    @Binding var showTagManager: Bool

    private let theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SidebarDisclosureSection(title: "Tags", isExpanded: $isExpanded, trailing: {
            SidebarSectionAddButton(label: "Manage tags", icon: "slider.horizontal.3") { showTagManager = true }
        }) {
            ForEach(visibleTagNodes) { node in
                tagRow(node)
            }
            let total = allTagNodes.count
            if total > SidebarView.collapsedTagLimit {
                Button {
                    withAnimation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion)) { showAll.toggle() }
                } label: {
                    Text(showAll ? "Show fewer" : "Show all \(total) tags")
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, OmegaTheme.Spacing.s)
                        .padding(.vertical, OmegaTheme.Spacing.xs)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var allTagNodes: [TagNode] {
        TagTree.flatten(vm.tagTree, collapsed: collapsedTags)
    }

    /// The selected tag always stays visible, even when the list is shortened.
    private var visibleTagNodes: [TagNode] {
        Self.visibleNodes(allTagNodes, showAll: showAll, selection: selection)
    }

    /// The tag rows on screen (also the sidebar's keyboard order): the first
    /// `collapsedTagLimit` unless expanded, plus the selected tag.
    static func visibleNodes(_ all: [TagNode], showAll: Bool, selection: SidebarItem?) -> [TagNode] {
        if showAll || all.count <= SidebarView.collapsedTagLimit { return Array(all.prefix(200)) }
        var shown = Array(all.prefix(SidebarView.collapsedTagLimit))
        if case .tag(let path) = selection, !shown.contains(where: { $0.path == path }),
           let selected = all.first(where: { $0.path == path }) {
            shown.append(selected)
        }
        return shown
    }

    /// Folded tag paths, stored newline-separated.
    static func collapsed(_ raw: String) -> Set<String> {
        Set(raw.split(separator: "\n").map(String.init))
    }

    private var collapsedTags: Set<String> { Self.collapsed(collapsedRaw) }

    private func tagRow(_ node: TagNode) -> some View {
        let item = SidebarItem.tag(node.path)
        let color = vm.color(forTag: node.path) ?? theme.accentColor
        let hasChildren = !node.children.isEmpty
        let folded = collapsedTags.contains(node.path)
        return HStack(spacing: 0) {
            SidebarRowButton(
                title: node.name, icon: nil, dot: color, badge: node.totalCount, indent: node.depth,
                isSelected: selection == item, tint: color, theme: theme, isDropTarget: dropTarget == "tag:\(node.path)",
                disclosure: hasChildren ? (folded ? .collapsed : .expanded) : nil,
                onDisclosure: { toggleTagFold(node.path) }
            ) {
                selection = item
                vm.selectedEntryId = nil
            }
        }
        .contextMenu {
            Button("Manage Tags…") { showTagManager = true }
            if hasChildren { Button(folded ? "Expand" : "Collapse") { toggleTagFold(node.path) } }
        }
        .dropDestination(for: String.self, action: { items, _ in
            let ids = items.flatMap(EntryDragPayload.decode)
            guard !ids.isEmpty else { return false }
            vm.dropEntries(ids: ids, onTag: node.path)
            return true
        }, isTargeted: { dropTarget = $0 ? "tag:\(node.path)" : (dropTarget == "tag:\(node.path)" ? nil : dropTarget) })
        .accessibilityLabel("Tag \(node.path)")
        .accessibilityValue("\(node.totalCount) \(Plural.word(node.totalCount, "entry", "entries"))")
    }

    private func toggleTagFold(_ path: String) {
        var set = collapsedTags
        if set.contains(path) { set.remove(path) } else { set.insert(path) }
        collapsedRaw = set.sorted().joined(separator: "\n")
    }
}

// MARK: Goals card

/// Today's daily goals. Owns its GoalManager read (the window model's
/// `goals`), so progress updates re-run only this card.
struct SidebarGoalsCard: View {
    private let theme = ThemeManager.shared
    let goals: GoalManager

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            OmegaEyebrow("Today's goals")
                .padding(.horizontal, OmegaTheme.Spacing.xs)

            ForEach(goals.goals.filter { $0.type == .dailyWords || $0.type == .dailyEntries }) { goal in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: goal.isComplete ? "checkmark.circle.fill" : goal.type.icon)
                            .font(OmegaTheme.font(.meta))
                            .foregroundStyle(goal.isComplete ? theme.successColor : theme.accentColor)
                            .accessibilityHidden(true)
                        Text(goal.type.rawValue)
                            .font(OmegaTheme.font(.meta, .medium))
                            .foregroundStyle(theme.bodyTextColor)
                        Spacer()
                        Text(goal.displayProgress)
                            .font(OmegaTheme.font(.meta, design: .rounded))
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.secondaryTextColor.opacity(0.15))
                            Capsule()
                                .fill(goal.isComplete ? theme.successColor : theme.accentColor)
                                .frame(width: max(2, geo.size.width * goal.progress))
                        }
                    }
                    .frame(height: 4)
                }
                .padding(.horizontal, OmegaTheme.Spacing.xs)
            }
        }
        .padding(.vertical, OmegaTheme.Spacing.ms)
        .padding(.top, OmegaTheme.Spacing.sm)
    }
}

// MARK: Footer

/// New Entry + Settings at the bottom of the sidebar.
struct SidebarFooter: View {
    var vm: JournalViewModel
    @Binding var selection: SidebarItem?

    private let theme = ThemeManager.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 6) {
            Button {
                selection = .all
                vm.createEntry()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.pencil").font(OmegaTheme.font(.meta, .semibold))
                    Text("New Entry").font(OmegaTheme.font(.meta, .medium))
                }
                .foregroundStyle(theme.onAccentColor)
                .frame(maxWidth: .infinity)
                .ojUnlessGlass(.primaryAction) { label in
                    label
                        .padding(.vertical, OmegaTheme.Spacing.s)
                        .background(
                            RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                                .fill(theme.accentColor)
                        )
                }
            }
            .ojGlassButtonStyle(prominent: true, height: 32)
            .omegaTooltip("New Entry (⌘N)")

            Button { openSettings() } label: {
                Image(systemName: "gearshape")
                    .font(OmegaTheme.font(.caption))
                    .foregroundStyle(theme.secondaryTextColor)
                    .ojUnlessGlass(.toolbarControl) { icon in
                        icon
                            .frame(width: OmegaTheme.scaled(28), height: OmegaTheme.scaled(28))
                            .background(
                                RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                                    .fill(theme.cardColor.opacity(0.6))
                            )
                    }
            }
            .ojGlassButtonStyle(prominent: false, circle: true, height: 32)
            .accessibilityLabel("Settings")
            .omegaTooltip("Settings (⌘,)")
        }
        .padding(.horizontal, OmegaTheme.Spacing.ms)
        .padding(.vertical, OmegaTheme.Spacing.ms)
    }
}
