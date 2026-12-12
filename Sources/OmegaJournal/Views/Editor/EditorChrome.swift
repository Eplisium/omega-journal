import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Editor chrome
//
// The toolbar above the text: Done, mood, formatting, tags, mode picker and
// tools. It never sees the body text — only `hasText` — and compares its
// values in `==` (closures excluded), so `.equatable()` skips its body on a
// keystroke: typing re-renders EditorView, not every button, menu and the two
// hidden measuring rows. Popovers and sheets stay on EditorView's container,
// attached once for either layout.

/// What the chrome asks the editor to do. Excluded from `EditorChrome.==`:
/// the closures read EditorView's state through its storage, so an older copy
/// still acts on current values.
struct EditorChromeActions {
    var done: () -> Void
    var openWritingHelp: () -> Void
    var openGoDeeper: () -> Void
    var attachFile: () -> Void
    var openHistory: () -> Void
    var enterZen: () -> Void
}

struct EditorChrome: View, Equatable {
    @Bindable var vm: JournalViewModel
    let controller: MarkdownEditorController
    /// Column width the layout choice is made against (`EditorView.contentWidth`).
    let contentWidth: Double
    @Binding var singleRowWidth: Double
    @Binding var singleRowIconWidth: Double
    @Binding var mood: Mood
    @Binding var tags: [String]
    @Binding var tagInput: String
    @Binding var showTagField: Bool
    @Binding var showTagPopover: Bool
    @Binding var fontSize: Double
    @Binding var showFocusPopover: Bool
    @Binding var showStampPopover: Bool
    @Binding var showRecorder: Bool
    @Binding var showContext: Bool
    @Binding var transcribing: Attachment?
    var tagFieldFocused: FocusState<Bool>.Binding
    /// The body holds something other than whitespace (Go Deeper needs text).
    let hasText: Bool
    let stampIsEmpty: Bool
    let assistOffered: Bool
    let showWritingHelp: Bool
    let showsSource: Bool
    let attachments: [Attachment]
    let actions: EditorChromeActions

    @AppStorage(ReadingPreferences.editorTypewriterKey) private var isTypewriter = false
    @AppStorage(ReadingPreferences.editorDimParagraphsKey) private var dimOthers = false
    @AppStorage(ReadingPreferences.editorColumnWidthKey) private var columnWidth = WritingFocusLogic.defaultColumnWidth
    @AppStorage(ReadingPreferences.textFamilyKey) private var textFamilyRaw = ""
    @AppStorage(ReadingPreferences.lineWidthKey) private var lineWidthRaw = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let theme = ThemeManager.shared

    /// Body evaluations (tests: typing must not re-render the chrome).
    static var evaluations = 0

    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.vm === b.vm && a.controller === b.controller && a.contentWidth == b.contentWidth
                && a.singleRowWidth == b.singleRowWidth && a.singleRowIconWidth == b.singleRowIconWidth
                && a.mood == b.mood && a.tags == b.tags && a.tagInput == b.tagInput
                && a.showTagField == b.showTagField && a.showTagPopover == b.showTagPopover
                && a.fontSize == b.fontSize && a.showFocusPopover == b.showFocusPopover
                && a.showStampPopover == b.showStampPopover && a.showRecorder == b.showRecorder
                && a.showContext == b.showContext && a.transcribing == b.transcribing
                && a.hasText == b.hasText && a.stampIsEmpty == b.stampIsEmpty
                && a.assistOffered == b.assistOffered && a.showWritingHelp == b.showWritingHelp
                && a.showsSource == b.showsSource && a.attachments == b.attachments
        }
    }

    var body: some View {
        let _ = Self.evaluations += 1
        Group {
            switch EditorView.chromeLayout(columnWidth: contentWidth, singleRowWidth: singleRowWidth,
                                           singleRowIconWidth: singleRowIconWidth) {
            case .singleRow(let iconModes):
                singleChromeRow(iconModes: iconModes)
            case .twoRows:
                VStack(spacing: 0) {
                    topBar
                    Divider().opacity(0.25)
                    formattingToolbar
                }
            }
        }
        // Never let the chrome widen the column: with a fixed-size row the
        // column (and so `contentWidth`) would grow to fit it and keep the
        // single row chosen at any window width.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        // Hidden, fixed-size copies report the single row's ideal widths.
        .background(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                singleChromeRow(iconModes: false, measuring: true)
                    .fixedSize()
                    .background(GeometryReader { geo in
                        Color.clear
                            .onAppear { singleRowWidth = geo.size.width }
                            .onChange(of: geo.size.width) { _, w in singleRowWidth = w }
                    })
                singleChromeRow(iconModes: true, measuring: true)
                    .fixedSize()
                    .background(GeometryReader { geo in
                        Color.clear
                            .onAppear { singleRowIconWidth = geo.size.width }
                            .onChange(of: geo.size.width) { _, w in singleRowIconWidth = w }
                    })
            }
            .hidden()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .frame(width: 0, height: 0, alignment: .topLeading)
            .clipped()
        }
    }

    private var currentAttachments: [Attachment] { attachments }

    /// Everything on one line. Fixed-size pieces only (no scroll view), so
    /// its measured ideal width says exactly when it fits. `measuring`
    /// copies are hidden and carry no popover.
    private func singleChromeRow(iconModes: Bool, measuring: Bool = false) -> some View {
        HStack(spacing: 8) {
            doneButton
            moodMenu
                .ojGlassCluster(horizontal: 10, vertical: 7)
            HStack(spacing: 2) {
                group(MarkdownCommand.toolbarPrimary)
                    .disabled(!showsSource)
                formatMenu
            }
            .fixedSize()
            tagsButton(measuring: measuring)
            Spacer(minLength: 4)
            modePicker(iconOnly: iconModes)
            toolsCluster(compactTools: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GlassSupport.usesGlass(.toolbarControl) ? 7 : 9)
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: mood)
    }

    /// Tags in the single row: a labeled button (with the count) that opens
    /// the same chips + field in a popover, so typing a tag never changes
    /// which layout is showing.
    private func tagsButton(measuring: Bool) -> some View {
        Button { showTagPopover.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "number").font(OmegaTheme.font(.meta))
                Text(tags.isEmpty ? "Tags" : "Tags \(tags.count)").font(OmegaTheme.font(.meta, .medium))
            }
            .foregroundStyle(theme.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(theme.accentColor.opacity(0.14)))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help(tags.isEmpty ? "Add tags" : tags.map { "#\($0)" }.joined(separator: " "))
        .accessibilityLabel(tags.isEmpty ? "Tags, none. Add tag" : "Tags: \(tags.joined(separator: ", ")). Edit tags")
        .popover(isPresented: measuring ? .constant(false) : $showTagPopover, arrowEdge: .bottom) {
            // The popover is its own window: it needs its own focus state,
            // set once it is on screen, for typing to land in the field.
            EditorFocusOnAppear { focus in
                VStack(alignment: .leading, spacing: 8) {
                    if !tags.isEmpty {
                        HStack(spacing: 4) { tagChips }
                    }
                    HStack(spacing: 4) {
                        tagField(focus: focus)
                    }
                }
                .padding(12)
                .frame(minWidth: 220, alignment: .leading)
            }
        }
    }

    /// Done — back to reading.
    private var doneButton: some View {
        Button {
            actions.done()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(OmegaTheme.font(.meta, .semibold))
                Text("Done").font(OmegaTheme.font(.caption, .medium))
            }
            .foregroundStyle(theme.accentColor)
            .fixedSize()
        }
        .ojGlassButtonStyle(prominent: false)
        .layoutPriority(2)
        .accessibilityLabel("Done editing")
        .help("Done (⌘↩)")
    }

    // MARK: Top bar (two-row layout)

    /// Picks the widest top bar that fits. At the 940pt minimum window the
    /// detail column is ~458pt; the old single layout needed ~540pt of
    /// fixed-size controls, so the whole split view overflowed the window and
    /// clipped prose, the formatting row and the save status on the right.
    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            topBarRow(EditorView.topBarVariants[0])
            topBarRow(EditorView.topBarVariants[1])
            topBarRow(EditorView.topBarVariants[2])
            topBarRow(EditorView.topBarVariants[3])
        }
        .padding(.horizontal, 14)
        .padding(.vertical, GlassSupport.usesGlass(.toolbarControl) ? 7 : 9)
    }

    private func topBarRow(_ variant: EditorView.TopBarVariant) -> some View {
        HStack(spacing: 10) {
            doneButton

            if !GlassSupport.usesGlass(.toolbarControl) { Divider().frame(height: 16).opacity(0.25) }

            Group { if variant.compactMood { moodMenu } else { moodRow } }
                .ojGlassCluster(horizontal: variant.compactMood ? 10 : 4, vertical: variant.compactMood ? 7 : 4)

            Spacer(minLength: 4)

            modePicker(iconOnly: variant.iconModes)

            toolsCluster(compactTools: variant.compactTools)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: mood)
    }

    /// Writing help, Focus, Attach, Add context and More (Focus/Attach/
    /// context fold into More when `compactTools`).
    private func toolsCluster(compactTools: Bool) -> some View {
        HStack(spacing: 4) {
            if assistOffered {
                ActionButton(icon: "sparkles", color: theme.accentColor, active: showWritingHelp, tooltip: "Suggest title & tags (on this Mac)") {
                    actions.openWritingHelp()
                }
                .accessibilityLabel("Suggest title and tags")
            }

            if !compactTools {
                ActionButton(icon: "text.alignleft", color: theme.accentColor, active: isTypewriter || dimOthers || columnWidth > 0, tooltip: "Focus & typography") {
                    showFocusPopover.toggle()
                }
                .accessibilityLabel("Focus and typography")

                ActionButton(icon: "paperclip", color: theme.accentColor, active: !currentAttachments.isEmpty, tooltip: "Attach file") {
                    actions.attachFile()
                }
                .accessibilityLabel(currentAttachments.isEmpty ? "Attach file" : "Attach file, \(currentAttachments.count) attached")

                ActionButton(icon: "location.viewfinder", color: theme.accentColor, active: false, tooltip: "Add context") {
                    showContext = true
                }
                .accessibilityLabel("Add context")
            }

            moreMenu(includesPrimaryTools: compactTools)
        }
        .ojGlassCluster()
    }

    private var moodRow: some View {
        HStack(spacing: 2) {
            ForEach(Mood.allCases) { m in
                Button { mood = m } label: {
                    Text(m.emoji)
                        .font(OmegaTheme.font(.bodyLarge))
                        .frame(width: 26, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(mood == m ? m.color.opacity(0.28) : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(mood == m ? m.color.opacity(0.65) : .clear, lineWidth: 1)
                        )
                        .scaleEffect(mood == m && !reduceMotion ? 1.05 : 1.0)
                }
                .buttonStyle(.plain)
                .omegaTooltip(m.label)
                .accessibilityLabel("Mood: \(m.label)")
                .accessibilityAddTraits(mood == m ? .isSelected : [])
            }
        }
    }

    private var moodMenu: some View {
        Menu {
            ForEach(Mood.allCases) { m in
                Button("\(m.emoji)  \(m.label)") { mood = m }
            }
        } label: {
            Text(mood.emoji).font(OmegaTheme.font(.bodyLarge))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Mood: \(mood.label). Change mood")
    }

    /// Labeled Write / Split / Preview; icon-only (still named for VoiceOver
    /// and tooltips) when the column is too narrow for the words.
    private func modePicker(iconOnly: Bool) -> some View {
        Picker("Editor mode", selection: $vm.editorMode) {
            ForEach(JournalViewModel.EditorMode.allCases) { m in
                if iconOnly {
                    Label(m.rawValue, systemImage: m.icon).labelStyle(.iconOnly).tag(m)
                } else {
                    Text(m.rawValue).tag(m)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Match the height of the glass controls beside it on macOS 26.
        .controlSize(GlassSupport.usesGlass(.toolbarControl) ? .large : .regular)
        .fixedSize()
        .omegaTooltip("Write, split view, or preview")
        .accessibilityLabel("Editor mode")
    }

    /// Less frequent tools share one menu: place/weather, voice memo, history,
    /// text size, find & replace and Zen. Their keyboard shortcuts still work
    /// (hidden buttons + app menus) and are shown here.
    private func moreMenu(includesPrimaryTools: Bool) -> some View {
        Menu {
            if includesPrimaryTools {
                Button { showFocusPopover = true } label: {
                    Label("Focus & Typography…", systemImage: "text.alignleft")
                }
                Button { actions.attachFile() } label: {
                    Label(currentAttachments.isEmpty ? "Attach File…" : "Attach File… (\(currentAttachments.count) attached)",
                          systemImage: "paperclip")
                }
                Button { showContext = true } label: {
                    Label("Add Context…", systemImage: "location.viewfinder")
                }
                Divider()
            }
            if assistOffered {
                Button { actions.openWritingHelp() } label: {
                    Label("Suggest Title & Tags…", systemImage: "sparkles")
                }
                Button { actions.openGoDeeper() } label: {
                    Label("Go Deeper…", systemImage: "text.bubble")
                }
                .disabled(!hasText)
                Divider()
            }
            Button { showStampPopover = true } label: {
                Label(stampIsEmpty ? "Add Place & Weather…" : "Edit Place & Weather…", systemImage: "mappin.and.ellipse")
            }
            Button { showRecorder = true } label: {
                Label("Record Voice Memo…", systemImage: "mic")
            }
            transcribeMenu
            Button { actions.openHistory() } label: {
                Label("Version History…", systemImage: "clock.arrow.circlepath")
            }
            Divider()
            Menu {
                ForEach(EditorView.fontSizes, id: \.self) { size in
                    Button {
                        fontSize = size
                    } label: {
                        if Int(fontSize) == Int(size) { Label("\(Int(size)) pt", systemImage: "checkmark") }
                        else { Text("\(Int(size)) pt") }
                    }
                }
                Divider()
                Button("Larger  ⌘=") { fontSize = EditorView.steppedFontSize(fontSize, by: 1) }
                Button("Smaller  ⌘-") { fontSize = EditorView.steppedFontSize(fontSize, by: -1) }
            } label: {
                Label("Text Size (\(Int(fontSize)) pt)", systemImage: "textformat.size")
            }
            // Shared with the reader (Settings › Reading writes the same keys).
            Menu {
                ForEach(ReadingTextFamily.allCases) { family in
                    Button { textFamilyRaw = family.rawValue } label: {
                        if textFamilyRaw == family.rawValue { Label(family.label, systemImage: "checkmark") }
                        else { Text(family.label) }
                    }
                }
            } label: {
                Label("Font", systemImage: "textformat")
            }
            .help("Font for reading and writing")
            Menu {
                ForEach(ReadingLineWidth.allCases) { width in
                    Button { lineWidthRaw = width.rawValue } label: {
                        if lineWidthRaw == width.rawValue { Label(width.label, systemImage: "checkmark") }
                        else { Text(width.label) }
                    }
                }
            } label: {
                Label("Line Width", systemImage: "arrow.left.and.right.text.vertical")
            }
            .help("Line width for reading and writing")
            Button { controller.showFind(replace: true) } label: {
                Label("Find and Replace…  ⌥⇧⌘F", systemImage: "magnifyingglass")
            }
            .disabled(!showsSource)
            Button { actions.enterZen() } label: {
                Label("Zen Mode  ⇧⌘↩", systemImage: "arrow.up.left.and.arrow.down.right")
            }
        } label: {
            // The Label title is what VoiceOver reads for a Menu (a modifier
            // label on the Menu itself is ignored).
            Label("More editor tools", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(OmegaTheme.font(.bodyLarge, .medium))
                .foregroundStyle(Color.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More: place & weather, voice memo, version history, text size, font, line width, find & replace, Zen mode")
        .accessibilityLabel("More editor tools")
    }

    /// "Transcribe Voice Memo" (one memo) or a submenu (several). Hidden when
    /// on-device transcription isn't available or there's no memo.
    @ViewBuilder
    private var transcribeMenu: some View {
        let memos = currentAttachments.filter(\.isAudio).sorted { $0.createdAt > $1.createdAt }
        if !memos.isEmpty && MemoTranscription.availability.isAvailable {
            if memos.count == 1, let memo = memos.first {
                Button { transcribing = memo } label: {
                    Label("Transcribe Voice Memo…", systemImage: "text.bubble")
                }
            } else {
                Menu {
                    ForEach(memos) { memo in
                        Button(memo.createdAt.formatted(date: .abbreviated, time: .shortened)) { transcribing = memo }
                    }
                } label: {
                    Label("Transcribe Voice Memo", systemImage: "text.bubble")
                }
            }
        }
    }

    // MARK: Formatting toolbar

    /// Everyday formatting as icons, then one labeled Format menu holding
    /// every command (with its shortcut), then tags. The old row of 15 icons
    /// scrolled the Tags control out of a narrow column.
    private var formattingToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                group(MarkdownCommand.toolbarPrimary)
                    .disabled(!showsSource)
                formatMenu
                Divider().frame(height: 14).opacity(0.25).padding(.horizontal, 3)

                Button { showTagField.toggle(); if showTagField { tagFieldFocused.wrappedValue = true } } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "number").font(OmegaTheme.font(.meta))
                        Text("Tags").font(OmegaTheme.font(.meta, .medium))
                    }
                    .foregroundStyle(theme.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showTagField ? "Hide tag field" : "Add tag")

                tagChips

                if showTagField { tagField(focus: tagFieldFocused) }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(theme.cardColor.opacity(0.3))
    }

    /// The entry's tags as removable chips.
    private var tagChips: some View {
        ForEach(tags, id: \.self) { tag in
            HStack(spacing: 3) {
                Text("#\(tag)").font(OmegaTheme.font(.meta))
                Button { tags.removeAll { $0 == tag } } label: {
                    Image(systemName: "xmark").font(OmegaTheme.font(.meta, .bold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(tag)")
            }
            .accessibilityElement(children: .contain)
            .foregroundStyle(theme.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(theme.accentColor.opacity(0.12)))
        }
    }

    /// New-tag field plus matching suggestions.
    @ViewBuilder
    private func tagField(focus: FocusState<Bool>.Binding) -> some View {
        TextField("tag", text: $tagInput)
            .textFieldStyle(.plain)
            .font(OmegaTheme.font(.meta))
            .frame(width: 70)
            .foregroundStyle(theme.titleTextColor)
            .focused(focus)
            .accessibilityLabel("New tag")
            .onSubmit { commitTag() }

        ForEach(tagSuggestions, id: \.self) { s in
            Button { tagInput = s; commitTag() } label: {
                Text("#\(s)").font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Capsule().strokeBorder(theme.secondaryTextColor.opacity(0.4), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Suggested tag \(s)")
        }
    }

    private var tagSuggestions: [String] {
        TagPath.suggestions(prefix: tagInput, from: vm.allTags.map(\.tag), excluding: tags, limit: 5)
    }

    private func commitTag() {
        // Commas are the text-column separator; a comma inside a tag name would
        // be misparsed as two tags on the next reconcile. Strip them at input.
        let t = TagPath.normalize(tagInput) ?? ""
        if !t.isEmpty && !tags.contains(t) { tags.append(t) }
        tagInput = ""
    }

    private var formatMenu: some View {
        Menu {
            ForEach(Array(MarkdownCommand.formatMenuSections.enumerated()), id: \.offset) { index, section in
                if index > 0 { Divider() }
                ForEach(section, id: \.label) { cmd in
                    Button { controller.apply(cmd) } label: {
                        Label("\(cmd.label)  \(cmd.shortcutHint)", systemImage: cmd.icon)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("Format").font(OmegaTheme.font(.meta, .medium))
                Image(systemName: "chevron.down").font(OmegaTheme.font(.meta))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(theme.bodyTextColor)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Format")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 4)
        .disabled(!showsSource)
        .help("All formatting commands and their shortcuts")
        .accessibilityLabel("Format")
    }

    private func group(_ commands: [MarkdownCommand]) -> some View {
        ForEach(commands, id: \.label) { cmd in
            Button { controller.apply(cmd) } label: {
                Image(systemName: cmd.icon)
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundStyle(theme.bodyTextColor)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .omegaTooltip("\(cmd.label) (\(cmd.shortcutHint))")
            .accessibilityLabel(cmd.label)
        }
    }
}

/// Hosts content with its own focus state and focuses it a tick after it
/// appears — for popovers, whose separate window ignores the parent's
/// `@FocusState`.
struct EditorFocusOnAppear<Content: View>: View {
    @FocusState private var focused: Bool
    let content: (FocusState<Bool>.Binding) -> Content

    var body: some View {
        content($focused)
            .onAppear { DispatchQueue.main.async { focused = true } }
    }
}
