import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OmegaJournalCore

// MARK: - Editor

struct EditorView: View {
    @Bindable var vm: JournalViewModel
    let entry: JournalEntry

    private let theme = ThemeManager.shared
    @State private var controller = MarkdownEditorController()

    @State private var title: String
    /// The body text, its stamp, counts and preview copy. `body` never reads
    /// the text (only `hasText`, `stamp` and `externalRevision`), so typing
    /// re-renders the footer and the save hook, not the editor.
    @LazyState private var textModel: EditorTextModel
    @State private var mood: Mood
    @State private var tags: [String]
    @State private var tagInput = ""
    @State private var showTagField = false
    /// Tag editor popover used by the single chrome row.
    @State private var showTagPopover = false
    /// Ideal widths of the single chrome row (text / icon mode picker),
    /// measured from hidden copies; 0 until measured.
    @State private var singleRowWidth: Double = 0
    @State private var singleRowIconWidth: Double = 0
    @AppStorage(ReadingPreferences.editorTypewriterKey) private var isTypewriter = false
    @AppStorage(ReadingPreferences.editorDimParagraphsKey) private var dimOthers = false
    @AppStorage(ReadingPreferences.editorFontKey) private var fontChoiceRaw = EditorFontChoice.system.rawValue
    @AppStorage(ReadingPreferences.editorLineHeightKey) private var lineHeight = WritingFocusLogic.defaultLineHeight
    @AppStorage(ReadingPreferences.editorColumnWidthKey) private var columnWidth = WritingFocusLogic.defaultColumnWidth
    @State private var fontSize: Double
    @FocusState private var titleFocused: Bool
    @FocusState private var tagFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectionWords = 0

    // Writing session (footer): timer, sprint, goal ring.
    @State private var sessionStart = Date()
    @State private var sessionStartWords: Int
    @State private var otherWordsToday = 0
    @State private var sprint: WritingSprint?
    @State private var sprintNotified = false

    @State private var showStampPopover = false
    @State private var showFocusPopover = false
    @State private var showRecorder = false
    @State private var showHistory = false
    @State private var showContext = false

    // On-device writing help: shown only when switched on AND Apple Intelligence is
    // available, never for hidden entries (re-checked on every request).
    @State private var assistOffered = false
    @State private var writingHelp = WritingHelpModel()
    @State private var showWritingHelp = false
    @State private var goDeeper = GoDeeperModel()
    @State private var showGoDeeper = false
    /// The voice memo being transcribed (sheet).
    @State private var transcribing: Attachment?

    // Slash / [[ popover.
    @State private var suggestion: EditorSuggestion?
    @State private var suggestionIndex = 0

    // Split layout: measured content width, and the visible tab when Split
    // falls back to one pane at a time in a narrow column.
    @State private var contentWidth: Double = 0
    @State private var splitTabShowsPreview = false

    init(vm: JournalViewModel, entry: JournalEntry) {
        self.vm = vm
        self.entry = entry
        // Memoized: SwiftUI runs this init on every parent render.
        let seed = W2EditEditorSeed.seed(id: entry.id, body: entry.body)
        _title = State(initialValue: entry.title)
        _textModel = LazyState(wrappedValue: EditorTextModel(seed: seed))
        _mood = State(initialValue: entry.mood)
        _tags = State(initialValue: entry.tags)
        _fontSize = State(initialValue: vm.editorFontSize)
        _sessionStartWords = State(initialValue: seed.words)
    }

    @AppStorage(ReadingPreferences.textFamilyKey) private var textFamilyRaw = ""
    @AppStorage(ReadingPreferences.lineWidthKey) private var lineWidthRaw = ""
    @AppStorage(ReadingPreferences.maxWidthKey) private var readingMaxWidth = ReadingPreferences.defaultMaxWidth
    /// The shared family (Settings › Reading or the editor's View menu) wins
    /// over the editor-only font choice.
    private var fontChoice: EditorFontChoice {
        W2EditTextFamily(rawValue: textFamilyRaw)?.editorChoice ?? EditorFontChoice.from(raw: fontChoiceRaw)
    }
    /// Width of the text itself, shared with the reader (`ReadingPreferences`).
    private var textColumnWidth: Double {
        ReadingPreferences.editorTextWidth(lineWidth: lineWidthRaw, legacyColumn: columnWidth,
                                           legacyMaxWidth: readingMaxWidth)
    }
    /// The text column as `MarkdownTextEditor` measures it (with line padding).
    private var editorColumn: Double { textColumnWidth + 2 * W2EditTextColumn.lineFragmentPadding }
    private var editorNSFont: NSFont { ReadingPreferences.editorFont(fontChoice, size: fontSize) }

    static let fontSizes: [Double] = [13, 15, 17, 19, 22]

    /// The preset size `delta` steps from the one nearest `current`.
    static func steppedFontSize(_ current: Double, by delta: Int) -> Double {
        let sizes = fontSizes
        let idx = sizes.enumerated().min { abs($0.element - current) < abs($1.element - current) }?.offset ?? 1
        return sizes[max(0, min(sizes.count - 1, idx + delta))]
    }

    private func stepFontSize(_ delta: Int) { fontSize = Self.steppedFontSize(fontSize, by: delta) }

    /// Built once per theme colours, not per render (`NSColor(Color)` ×4).
    private var palette: MarkdownEditorPalette {
        MarkdownEditorPalette.cached(bodyText: theme.bodyTextColor, secondaryText: theme.secondaryTextColor,
                                     accent: theme.accentColor, colorScheme: colorScheme)
    }

    /// The body holds something other than whitespace. Stops at the first
    /// such character (the old check trimmed a copy of the whole body).
    static func hasText(_ body: String) -> Bool { EditorTextModel.hasText(body) }

    /// The stamp popover edits the model's stamp.
    private var stampBinding: Binding<EntryStamp> {
        let model = textModel
        return Binding(get: { model.stamp }, set: { model.stamp = $0 })
    }

    /// Esc closes transient UI first; a stray Esc never leaves the editor.
    private func handleEscape() -> Bool {
        if controller.isFindBarVisible { controller.hideFindBar(); return true }
        if vm.isZenMode { withAnimation(reduceMotion ? nil : .default) { vm.isZenMode = false }; return true }
        if showTagField { showTagField = false; tagInput = ""; controller.focus(); return true }
        if showTagPopover { showTagPopover = false; tagInput = ""; controller.focus(); return true }
        return false
    }

    /// Body evaluations (tests compare it with `EditorChrome.evaluations`).
    static var bodyEvaluations = 0
    var body: some View {
        let _ = Self.bodyEvaluations += 1
        VStack(spacing: 0) {
            if !vm.isZenMode {
                editorChrome
                Divider().opacity(0.25)
            }

            contentArea

            Divider().opacity(0.25)
            statusBar
        }
        .background(theme.backgroundColor)
        // Every text change autosaves (counts and the debounced preview copy
        // are the model's job).
        .background(EditorTextChangeObserver(model: textModel) { persist() })
        .onExitCommand { _ = handleEscape() }
        .background(shortcutButtons)
        .onChange(of: title) { _, _ in persist() }
        .onChange(of: mood) { _, _ in persist() }
        .onChange(of: tags) { _, _ in persist() }
        // A tag rename/delete elsewhere rewrites this editor's tag list the
        // same way, so the next keystroke can't save the old tag back.
        .onChange(of: vm.tagRewriteGeneration) { _, _ in
            guard let rewrite = vm.lastTagRewrite else { return }
            let rewritten = rewrite.apply(to: tags)
            if rewritten != tags { tags = rewritten }
        }
        .onChange(of: textModel.stamp) { _, _ in persist() }
        .onChange(of: fontSize) { _, new in
            vm.editorFontSize = new
        }
        .onDisappear {
            textModel.cancelPendingWork()
            writingHelp.cancel()
            goDeeper.cancel()
            vm.flushPendingSave()
            // Edit session over: take a (throttled) version-history snapshot of the in-memory entry,
            // which `autoSave` keeps current. Hidden entries' revisions are sealed like their bodies.
            if let current = vm.entry(id: entry.id) { vm.snapshotRevision(of: current) }
        }
        // Ticks only while a sprint runs (it used to tick every second for
        // every open editor, and re-created its timer on each render).
        .task(id: sprint.map { "\($0.startedAt.timeIntervalSinceReferenceDate)/\($0.minutes)" }) {
            while let sprint, !sprintNotified, !Task.isCancelled {
                if sprint.isFinished(at: Date()) {
                    sprintNotified = true
                    vm.showToast("Sprint complete — +\(sprint.wordsWritten(currentWords: textModel.wordCount)) words")
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .formatCommand)) { note in
            // Menu shortcuts only format the body when it (or nothing text-like) has focus,
            // and only in the window the menu command was sent to.
            guard W2ShellCommandRouting.accepts(note, vm: vm) else { return }
            if let cmd = note.object as? MarkdownCommand { controller.applyMenuCommand(cmd) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .smartAssistSettingChanged)) { _ in refreshAssistOffer() }
        // Hiding the entry while it's open withdraws writing help at once.
        .onChange(of: liveEntry.isHidden) { _, _ in refreshAssistOffer() }
        .onReceive(NotificationCenter.default.publisher(for: .suggestTitleAndTags)) { note in
            if W2ShellCommandRouting.accepts(note, vm: vm) { openWritingHelp() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .goDeeperInEntry)) { note in
            if W2ShellCommandRouting.accepts(note, vm: vm) { openGoDeeper() }
        }
        .sheet(item: $transcribing) { memo in
            MemoTranscriptPanel(attachment: memo, db: vm.db, onInsert: { insertTranscript($0) },
                                onClose: { transcribing = nil })
        }
        .onAppear {
            refreshAssistOffer()
            if title.isEmpty { titleFocused = true }
            loadGoalBaseline()
            vm.snapshotRevisionBaselineIfNeeded(of: entry)
        }
    }

    // MARK: Goal ring

    private var entryCountsTowardToday: Bool { Self.countsTowardToday(createdAt: entry.createdAt) }

    /// The daily goal counts entries dated today — not earlier days and not
    /// future-dated ones (same `[startOfToday, endOfToday)` window as
    /// `wordCountSum`), so a planned entry open in the editor never moves the ring.
    static func countsTowardToday(createdAt: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        createdAt >= calendar.startOfDay(for: now)
            && createdAt < DatabaseManager.endOfToday(now: now, calendar: calendar)
    }

    /// Words written today in OTHER entries (the goal counts entries created today, like the Today view).
    private func loadGoalBaseline() {
        let total = vm.db.wordCountSum(since: Calendar.current.startOfDay(for: Date()), includeHidden: BiometricAuth.shared.isAuthenticated)
        otherWordsToday = max(0, total - (entryCountsTowardToday ? entry.wordCount : 0))
    }

    // MARK: Chrome (one row when it fits)

    /// Which chrome layout the column width allows: one row (text or icon
    /// mode picker) or the two-row fallback. Uses the measured ideal width
    /// of the single row against the editor column width (`contentWidth`),
    /// which the chrome never changes, so the choice can't feed back on
    /// itself. Until both are measured it shows two rows.
    static func chromeLayout(columnWidth: Double, singleRowWidth: Double, singleRowIconWidth: Double) -> EditorChromeLayout {
        guard columnWidth > 0 else { return .twoRows }
        if singleRowWidth > 0, singleRowWidth <= columnWidth { return .singleRow(iconModes: false) }
        if singleRowIconWidth > 0, singleRowIconWidth <= columnWidth { return .singleRow(iconModes: true) }
        return .twoRows
    }

    /// The editor's chrome. When the column is wide enough it is ONE row —
    /// Done, mood, everyday formatting + Format menu, Tags, mode and tools —
    /// so the text starts higher. Narrower columns fall back to two rows
    /// (tools above formatting + tags), whose top row itself narrows in
    /// steps (`topBarVariants`). The format row is a horizontal ScrollView,
    /// which must never sit inside a `ViewThatFits` (AppKit loops on update
    /// constraints and aborts), so the choice is made from measured widths.
    /// `EditorChrome` never sees the body (only `hasText`), so typing skips it.
    /// Popovers and sheets are attached here, once, for either layout.
    private var editorChrome: some View {
        EditorChrome(
            vm: vm, controller: controller, contentWidth: contentWidth,
            singleRowWidth: $singleRowWidth, singleRowIconWidth: $singleRowIconWidth,
            mood: $mood, tags: $tags, tagInput: $tagInput, showTagField: $showTagField,
            showTagPopover: $showTagPopover, fontSize: $fontSize, showFocusPopover: $showFocusPopover,
            showStampPopover: $showStampPopover, showRecorder: $showRecorder, showContext: $showContext,
            transcribing: $transcribing, tagFieldFocused: $tagFieldFocused,
            hasText: textModel.hasText, stampIsEmpty: textModel.stamp.isEmpty, assistOffered: assistOffered,
            showWritingHelp: showWritingHelp, showsSource: paneLayout.showsSource,
            attachments: entry.attachments,
            actions: EditorChromeActions(
                done: { vm.stopEditing() },
                openWritingHelp: { openWritingHelp() },
                openGoDeeper: { openGoDeeper() },
                attachFile: { attachFile() },
                openHistory: {
                    vm.flushPendingSave()
                    if let current = vm.entry(id: entry.id) { vm.snapshotRevision(of: current) }
                    showHistory = true
                },
                enterZen: { withAnimation(reduceMotion ? nil : .default) { vm.isZenMode = true } }))
        .equatable()
        // Popovers/sheets live outside the layout switch so they're attached
        // once, anchored at the trailing tools.
        .overlay(alignment: .topTrailing) {
            Color.clear.frame(width: 110, height: 1)
                .popover(isPresented: $showFocusPopover, arrowEdge: .bottom) { WritingFocusSettingsView() }
                .background(Color.clear.popover(isPresented: $showStampPopover, arrowEdge: .bottom) { EntryStampEditor(stamp: stampBinding) })
                .background(Color.clear.popover(isPresented: $showRecorder, arrowEdge: .bottom) { AudioRecorderPopover(vm: vm, entry: entry) })
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .padding(.top, 34)
        }
        .sheet(isPresented: $showHistory) {
            RevisionHistoryView(vm: vm, entry: vm.entry(id: entry.id) ?? entry) { newTitle, newBody in
                title = newTitle
                textModel.replace(storedBody: newBody)
            }
        }
        .sheet(isPresented: $showContext) {
            ContextSheet(service: .shared) { transform, photos in
                applyContext(transform)
                for p in photos {
                    insertImageReference(for: vm.addAttachment(to: entry, data: p.data, filename: p.filename, mimeType: p.mimeType))
                }
            }
        }
        // Automatic context for a brand-new, still-empty entry — only when
        // the user turned that on (and the sources) in Settings › Writing.
        .task(id: entry.id) { await addAutomaticContextIfWanted() }
    }

    // MARK: Top bar (two-row layout)

    /// Top bar layouts from widest to narrowest. The last one folds Focus and
    /// Attach into the More menu, so the bar fits the narrowest detail column
    /// (414pt) even with the writing-help button, and never clips.
    struct TopBarVariant: Hashable {
        let compactMood: Bool, iconModes: Bool, compactTools: Bool
    }

    static let topBarVariants: [TopBarVariant] = [
        TopBarVariant(compactMood: false, iconModes: false, compactTools: false),
        TopBarVariant(compactMood: true, iconModes: false, compactTools: false),
        TopBarVariant(compactMood: true, iconModes: true, compactTools: false),
        TopBarVariant(compactMood: true, iconModes: true, compactTools: true),
    ]

    /// Hidden buttons that carry editor-local shortcuts (font size, task toggle).
    private var shortcutButtons: some View {
        ZStack {
            Button("Larger Text") { stepFontSize(1) }.keyboardShortcut("=", modifiers: .command)
            Button("Smaller Text") { stepFontSize(-1) }.keyboardShortcut("-", modifiers: .command)
            Button("Find and Replace in Entry") { controller.showFind(replace: true) }.keyboardShortcut("f", modifiers: [.command, .option, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: Content

    private var paneMode: EditorPaneMode {
        switch vm.editorMode {
        case .write: .write
        case .split: .split
        case .preview: .preview
        }
    }

    private var paneLayout: EditorPaneLayout {
        EditorLayoutPolicy.layout(mode: paneMode, availableWidth: contentWidth, tabShowsPreview: splitTabShowsPreview)
    }

    /// The writing pane keeps one structural position in every mode, so
    /// write → split → preview → write never rebuilds the NSTextView: caret,
    /// selection, scroll position and undo all survive. In Preview the source
    /// stays mounted underneath (hidden, unfocusable) and the preview covers it.
    private var contentArea: some View {
        let layout = paneLayout
        return VStack(spacing: 0) {
            if case .tabbed(let showingPreview) = layout {
                splitTabs(showingPreview: showingPreview)
                Divider().opacity(0.25)
            }
            HStack(spacing: 0) {
                ZStack {
                    writingPane
                        .opacity(layout.showsSource ? 1 : 0)
                        .allowsHitTesting(layout.showsSource)
                        .accessibilityHidden(!layout.showsSource)
                    if layout.previewCoversSource {
                        previewPane
                            .background(theme.backgroundColor)
                    }
                }
                .frame(maxWidth: .infinity)
                if layout == .sideBySide {
                    Divider().opacity(0.25)
                    previewPane
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { contentWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in contentWidth = w }
            }
        )
        .onChange(of: layout.showsSource) { _, shows in
            // Coming back from the preview: the caret is where the writer left it.
            if shows && !vm.isZenMode { DispatchQueue.main.async { controller.focus() } }
        }
        // Writing help hangs off the top-trailing corner of the page (present in
        // Zen mode too, where the toolbar is hidden).
        .overlay(alignment: .topTrailing) {
            Color.clear.frame(width: 1, height: 1)
                .padding(.trailing, 28)
                .popover(isPresented: $showWritingHelp, arrowEdge: .top) {
                    WritingHelpPopover(model: writingHelp, currentTitle: title, currentTags: tags,
                                       onRetry: { startWritingHelp() },
                                       onApply: { applyWritingHelp() },
                                       onClose: { showWritingHelp = false })
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .onChange(of: showWritingHelp) { _, shown in if !shown { writingHelp.cancel() } }
        .overlay(alignment: .bottomTrailing) {
            if showGoDeeper {
                GoDeeperPanel(model: goDeeper,
                              onInsert: { question, style in insertFollowUp(question, style: style) },
                              onRetry: { startGoDeeper() },
                              onClose: { closeGoDeeper() })
                    .padding(16)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showGoDeeper)
    }

    /// Split in a column too narrow for two readable panes: one pane at a time.
    private func splitTabs(showingPreview: Bool) -> some View {
        HStack(spacing: 8) {
            Picker("Split pane", selection: $splitTabShowsPreview) {
                Text("Source").tag(false)
                Text("Preview").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Split pane")
            Text("Widen to see both")
                .font(OmegaTheme.font(.meta))
                .foregroundStyle(theme.secondaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var writingPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if vm.isZenMode {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .default) { vm.isZenMode = false }
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(OmegaTheme.font(.caption))
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                    .omegaTooltip("Exit Zen Mode")
                    .accessibilityLabel("Exit Zen mode")
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }

            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(OmegaTheme.font(.title, .bold, design: .serif))
                .foregroundStyle(theme.titleTextColor)
                .focused($titleFocused)
                .disabled(!paneLayout.showsSource)
                .accessibilityLabel("Entry title")
                // Same column and edge inset as the reader's title, so
                // Read ↔ Edit doesn't move it (Zen keeps its own margins).
                .padding(.horizontal, vm.isZenMode ? 20 : CGFloat(W2EditTextColumn.edgeInset))
                .frame(maxWidth: vm.isZenMode ? .infinity : CGFloat(textColumnWidth + 2 * W2EditTextColumn.edgeInset),
                       alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.top, vm.isZenMode ? 10 : 18)
                .padding(.bottom, 6)

            MarkdownTextEditor(
                text: .constant(""),
                font: editorNSFont,
                lineSpacing: CGFloat(WritingFocusLogic.lineSpacing(fontSize: fontSize, lineHeight: lineHeight)),
                isTypewriterMode: isTypewriter,
                isFocusMode: dimOthers,
                columnWidth: vm.isZenMode && columnWidth <= 0 && lineWidthRaw.isEmpty ? 0 : editorColumn,
                minimumSideInset: vm.isZenMode ? 8 : CGFloat(W2EditTextColumn.edgeInset - W2EditTextColumn.lineFragmentPadding),
                onSuggestion: { newValue in
                    if newValue != suggestion { suggestionIndex = 0 }
                    suggestion = newValue
                },
                onSuggestionKey: { handleSuggestionKey($0) },
                controller: controller,
                palette: palette,
                onCommandReturn: { vm.stopEditing() },
                onEscape: { handleEscape() },
                onSelectionWords: { selectionWords = $0 },
                onPasteImage: { data, ext in pasteImage(data, ext: ext) },
                isActive: paneLayout.showsSource,
                selectionMemoryKey: entry.id,
                textModel: textModel,
                textModelRevision: textModel.externalRevision
            )
            .overlay(alignment: .topLeading) {
                if let popover = suggestionPopover { popover }
            }
            .overlay(alignment: .topLeading) {
                EditorPlaceholder(model: textModel) {
                    Text("Write something…")
                        .font(Font(editorNSFont))
                        .foregroundStyle(theme.secondaryTextColor.opacity(0.6))
                        .padding(.horizontal, vm.isZenMode ? 13 : CGFloat(W2EditTextColumn.edgeInset))
                        .frame(maxWidth: vm.isZenMode ? .infinity : CGFloat(textColumnWidth + 2 * W2EditTextColumn.edgeInset),
                               alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: vm.isZenMode ? .leading : .center)
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, vm.isZenMode ? 12 : 0)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: vm.isZenMode ? 760 : .infinity)
        .frame(maxWidth: .infinity)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    /// Dragging files from Finder onto the editor attaches them.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                guard let url, url.isFileURL else { return }
                Task { @MainActor in attachURLs([url]) }
            }
        }
        return true
    }

    private var previewPane: some View {
        EditorPreviewHost(model: textModel, vm: vm, title: title, attachments: entry.attachments,
                          isHidden: entry.isHidden)
    }

    // MARK: Status bar

    private var statusBar: some View {
        EditorFooterHost(
            model: textModel, vm: vm, selectionWords: selectionWords, attachmentCount: entry.attachments.count,
            sessionStart: sessionStart, sessionStartWords: sessionStartWords,
            otherWordsToday: otherWordsToday, countsTowardToday: entryCountsTowardToday,
            sprint: sprint, assistOffered: assistOffered,
            onStartSprint: { minutes, words in
                sprint = WritingSprint(minutes: minutes, startedAt: Date(), startWords: words)
                sprintNotified = false
            },
            onStopSprint: { sprint = nil },
            onGoDeeper: { openGoDeeper() })
    }

    // MARK: Slash / wiki suggestions

    private var suggestionItems: [SuggestionItem] {
        guard let suggestion else { return [] }
        switch suggestion {
        case .slash(let ctx, _):
            var items = SlashCommands.filter(ctx.query, in: SlashCommands.visible(assistOffered: assistOffered))
                .filter { $0.kind != .template }
                .map { SuggestionItem(id: $0.id, icon: $0.icon, title: $0.title, subtitle: $0.subtitle, action: .command($0.kind)) }
            let q = ctx.query.trimmingCharacters(in: .whitespaces)
            let templates = vm.templates.filter { !$0.body.isEmpty && (q.isEmpty || OmegaCore.fuzzyScore(q, $0.name) != nil) }
            items += templates.prefix(q.isEmpty ? 3 : 6).map {
                SuggestionItem(id: "tpl-" + $0.id, icon: $0.icon, title: $0.name, subtitle: "Insert template", action: .template($0.id))
            }
            return items
        case .wiki(let ctx, _):
            let titles = vm.linkCandidateTitles(excluding: entry.id)
            return MarkdownLogic.wikiTitleSuggestions(query: ctx.query, from: titles, limit: 8)
                .map { SuggestionItem(id: "wiki-" + $0, icon: "link", title: $0, subtitle: "Link to entry", action: .wiki($0)) }
        }
    }

    private var suggestionPopover: AnyView? {
        guard let suggestion else { return nil }
        let items = suggestionItems
        guard !items.isEmpty else { return nil }
        let rect = suggestion.caretRect
        return AnyView(
            SuggestionPopoverView(items: items, selected: min(suggestionIndex, items.count - 1)) { pick($0) }
                .offset(x: max(8, rect.minX), y: rect.maxY + 6)
        )
    }

    private func handleSuggestionKey(_ key: SuggestionKey) -> Bool {
        let items = suggestionItems
        guard !items.isEmpty else { return false }
        switch key {
        case .up: suggestionIndex = (suggestionIndex - 1 + items.count) % items.count; return true
        case .down: suggestionIndex = (suggestionIndex + 1) % items.count; return true
        case .accept: pick(items[min(suggestionIndex, items.count - 1)]); return true
        case .dismiss: return false
        }
    }

    private func pick(_ item: SuggestionItem) {
        guard let current = suggestion else { return }
        suggestion = nil
        let text = controller.text
        switch (current, item.action) {
        case (.slash(let ctx, _), .command(let kind)) where kind.isAssist:
            // Writing help: remove the "/query" token, then open the panel.
            controller.apply(MarkdownLogic.slashEdit(context: ctx, expansion: SlashExpansion(text: "", caretOffset: 0)))
            DispatchQueue.main.async {
                if kind == .suggestTitleTags { openWritingHelp() } else { openGoDeeper() }
            }
        case (.slash(let ctx, _), .command(let kind)):
            let lineStart = (text as NSString).lineRange(for: NSRange(location: ctx.range.location, length: 0)).location
            let before = (text as NSString).substring(with: NSRange(location: lineStart, length: ctx.range.location - lineStart))
            let atStart = before.trimmingCharacters(in: .whitespaces).isEmpty
            let tctx = TemplateContext(date: Date(), prompt: "", moodLabel: mood.label)
            guard let exp = SlashCommands.expansion(
                for: kind,
                dateText: TemplateExpander.value(for: "date", context: tctx) ?? "",
                timeText: TemplateExpander.value(for: "time", context: tctx) ?? "",
                moodText: "\(mood.emoji) \(mood.label)", atLineStart: atStart) else { return }
            let edit = MarkdownLogic.slashEdit(context: ctx, expansion: exp)
            controller.apply(edit, selecting: exp.selectionLength, at: edit.range.location + exp.caretOffset)
        case (.slash(let ctx, _), .template(let id)):
            guard let template = vm.templates.first(where: { $0.id == id }) else { return }
            let expanded = TemplateExpander.expand(template.body, context: TemplateContext(
                date: Date(), prompt: PromptGenerator.today(), moodLabel: mood.label))
            let exp = SlashExpansion(text: expanded, caretOffset: (expanded as NSString).length, selectionLength: 0)
            controller.apply(MarkdownLogic.slashEdit(context: ctx, expansion: exp))
            for tag in template.tags where !tags.contains(tag) { tags.append(tag) }
        case (.wiki(let ctx, _), .wiki(let title)):
            controller.apply(MarkdownLogic.wikiCompletionEdit(in: text, context: ctx, title: title))
        default: break
        }
    }

    // MARK: Writing help

    private var liveEntry: JournalEntry { vm.entry(id: entry.id) ?? entry }

    private func refreshAssistOffer() {
        let offered = SmartAssist.isOffered(for: liveEntry, db: vm.db, unlocked: BiometricAuth.shared.isAuthenticated)
        if offered != assistOffered { assistOffered = offered }
        if !offered {
            showWritingHelp = false
            closeGoDeeper()
        }
    }

    private func openWritingHelp() {
        refreshAssistOffer()
        guard assistOffered else { return }
        startWritingHelp()
        showWritingHelp = true
    }

    private func startWritingHelp() {
        writingHelp.start(body: textModel.text, isHidden: liveEntry.isHidden, enabled: SmartAssist.isEnabled(vm.db),
                          currentTitle: title, currentTags: tags, hiddenAllowed: SmartAssist.hiddenAllowed(vm.db, unlocked: BiometricAuth.shared.isAuthenticated))
    }

    /// Applies the kept parts through the editor's own fields: title and tags
    /// via their state (autosave picks them up like typing), the summary as an
    /// undoable edit at the top of the body.
    private func applyWritingHelp() {
        defer { showWritingHelp = false }
        let body = textModel.text
        guard let out = writingHelp.applied(to: AssistDraft(title: title, body: body, tags: tags)) else { return }
        if out.title != title { title = out.title }
        if out.tags != tags { tags = out.tags }
        if out.body != body {
            let prefix = out.body.hasSuffix(body) ? String(out.body.dropLast(body.count)) : ""
            if !prefix.isEmpty, controller.text == body {
                let caret = (controller.caretLocation ?? 0) + (prefix as NSString).length
                controller.apply(CompletionEdit(range: NSRange(location: 0, length: 0), replacement: prefix, caret: caret))
            } else {
                textModel.replace(out.body)
            }
        }
        vm.showToast("Writing help applied")
    }

    private func openGoDeeper() {
        refreshAssistOffer()
        guard assistOffered else { return }
        startGoDeeper()
        showGoDeeper = true
    }

    private func startGoDeeper() {
        goDeeper.start(body: textModel.text, isHidden: liveEntry.isHidden, enabled: SmartAssist.isEnabled(vm.db),
                       hiddenAllowed: SmartAssist.hiddenAllowed(vm.db, unlocked: BiometricAuth.shared.isAuthenticated))
    }

    private func closeGoDeeper() {
        goDeeper.cancel()
        showGoDeeper = false
    }

    private func insertFollowUp(_ question: String, style: AssistFollowUps.InsertStyle) {
        insertBlock { atLineStart in AssistFollowUps.insertion(question, style: style, atLineStart: atLineStart) }
        closeGoDeeper()
    }

    private func insertTranscript(_ transcript: String) {
        insertBlock { atLineStart in TranscriptText.block(transcript, atLineStart: atLineStart) }
        vm.showToast("Transcript added to the entry")
    }

    /// Inserts block text at the caret (end of the entry when there's no caret).
    private func insertBlock(_ make: (Bool) -> String) {
        let text = controller.text
        let ns = text as NSString
        let body = textModel.text
        guard text == body else {
            // No live text view (e.g. not laid out yet): append through the model.
            let block = make(body.isEmpty || body.hasSuffix("\n"))
            textModel.replace(body + block)
            return
        }
        let loc = min(controller.caretLocation ?? ns.length, ns.length)
        let atLineStart = loc == 0 || ns.character(at: loc - 1) == 10
        controller.insert(make(atLineStart))
        controller.focus()
    }

    // MARK: Actions

    private func persist() {
        var updated = entry
        updated.title = title
        updated.body = textModel.storedBody
        updated.mood = mood
        updated.tags = tags
        vm.autoSave(updated)
    }

    /// Runs a context transform (place stamp, today's events) over the full
    /// body — text plus stamp — and splits the result back into the editor's
    /// separate body and stamp state.
    private func applyContext(_ transform: (String) -> String) {
        textModel.replace(storedBody: transform(textModel.storedBody))
    }

    private func addAutomaticContextIfWanted() async {
        let service = ContextService.shared
        guard vm.newDraftId == entry.id, textModel.text.isEmpty, textModel.stamp.isEmpty,
              service.autoOnNewEntry, !service.enabled.isEmpty else { return }
        let snap = await service.gather(.newEntry)
        guard !Task.isCancelled, !snap.isEmpty, vm.editingEntryId == entry.id else { return }
        let withContext = ContextService.apply(snap, to: textModel.storedBody)
        let parts = EntryStampCodec.split(withContext)
        // Context the editor added by itself is not user content: Done on a
        // draft holding only this still discards it. Noted before the change
        // below triggers the autosave, with the body `persist` writes.
        vm.noteAutomaticContext(onDraft: entry.id,
                                body: EntryStampCodec.join(stamp: parts.stamp ?? EntryStamp(), rest: parts.rest))
        textModel.replace(storedBody: withContext)
    }

    /// Pasted images become attachments (there is no inline image storage in the body).
    private func pasteImage(_ data: Data, ext: String) -> Bool {
        guard data.count <= Self.maxAttachmentBytes else {
            vm.showToast("Pasted image is too large to attach (limit \(Self.maxAttachmentBytes / 1_048_576) MB)", isError: true)
            return true
        }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let mime = ext == "png" ? "image/png" : "image/tiff"
        let name = "Pasted image \(stamp).\(ext)"
        insertImageReference(for: vm.addAttachment(to: entry, data: data, filename: name, mimeType: mime))
        return true
    }

    /// The inline reference for a just-saved attachment: images only, keyed by
    /// the STORED filename (sanitized and unique per entry — the name the
    /// preview/reader resolve), and nothing when the save failed.
    static func inlineImageMarkdown(for saved: Attachment?) -> String? {
        guard let saved, saved.isImage else { return nil }
        return ImageRefs.markdown(alt: "", filename: saved.filename)
    }

    /// Drops a `![](omega-attachment://name)` line at the caret so the image renders inline in the
    /// preview and reader (the attachment itself stays encrypted on disk).
    private func insertImageReference(for saved: Attachment?) {
        guard let reference = Self.inlineImageMarkdown(for: saved) else { return }
        let text = controller.text
        let loc = controller.caretLocation ?? (text as NSString).length
        let atLineStart = loc == 0 || (text as NSString).character(at: min(loc, (text as NSString).length) - 1) == 10
        controller.insert((atLineStart ? "" : "\n") + reference + "\n")
    }

    /// Largest single attachment accepted (files are encrypted and stored in-app).
    static let maxAttachmentBytes = 25 * 1024 * 1024

    private func attachFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "Attach files to this entry"
        guard panel.runModal() == .OK else { return }
        attachURLs(panel.urls)
    }

    private func attachURLs(_ urls: [URL]) {
        let limit = Self.maxAttachmentBytes
        let target = entry
        Task {
            for url in urls {
                // Read off the main thread so large files don't freeze the editor.
                let loaded: Result<Data, AttachError> = await Task.detached(priority: .userInitiated) {
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    if size > limit { return .failure(.tooLarge(url.lastPathComponent)) }
                    guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable(url.lastPathComponent)) }
                    if data.count > limit { return .failure(.tooLarge(url.lastPathComponent)) }
                    return .success(data)
                }.value
                switch loaded {
                case .success(let data):
                    let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    insertImageReference(for: vm.addAttachment(to: target, data: data, filename: url.lastPathComponent, mimeType: type))
                case .failure(.tooLarge(let name)):
                    vm.showToast("\(name) is too large to attach (limit \(limit / 1_048_576) MB)", isError: true)
                case .failure(.unreadable(let name)):
                    vm.showToast("Couldn't read \(name)", isError: true)
                }
            }
        }
    }

    private enum AttachError: Error { case tooLarge(String), unreadable(String) }
}

extension Notification.Name {
    static let formatCommand = Notification.Name("OmegaJournal.formatCommand")
}

/// The editor chrome's layout for the current column width.
enum EditorChromeLayout: Equatable {
    /// Everything on one row; `iconModes` swaps the mode picker's labels for icons.
    case singleRow(iconModes: Bool)
    /// Tools on top, formatting and tags below.
    case twoRows
}
