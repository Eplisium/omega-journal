import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Read View

struct ReadView: View {
    var vm: JournalViewModel
    let entry: JournalEntry
    var isTrash: Bool = false

    private let theme = ThemeManager.shared
    private let biometricAuth = BiometricAuth.shared
    @State private var showPermanentDeleteConfirmation = false
    @State private var showHistory = false
    @State private var showGraph = false
    @AppStorage(ReadingPreferences.showCoverKey) private var showCover = true
    @State private var showOutline = false
    /// Attachment awaiting removal confirmation (removal is permanent).
    @State private var attachmentPendingRemoval: Attachment?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ReadingPreferences.fontDesignKey) private var readingFontDesign = "default"
    @AppStorage(ReadingPreferences.maxWidthKey) private var readingMaxWidth = ReadingPreferences.defaultMaxWidth
    @AppStorage(ReadingPreferences.textFamilyKey) private var textFamilyRaw = ""
    @AppStorage(ReadingPreferences.lineWidthKey) private var lineWidthRaw = ""
    @AppStorage(ReadingPreferences.editorLineHeightKey) private var lineHeight = WritingFocusLogic.defaultLineHeight
    @State private var cover = W2EditCoverLoader()

    /// Reader column width from Settings › Reading › Maximum width, clamped
    /// to the supported range (bad/zero stored values → the default), or the
    /// shared line width (Narrow / Medium / Wide) once one is chosen.
    var readerMaxWidth: CGFloat {
        CGFloat(ReadingPreferences.readerFrameWidth(lineWidth: lineWidthRaw, legacyMaxWidth: readingMaxWidth))
    }

    /// Body size and line height follow the editor's, so Read ↔ Edit keeps
    /// the text the same size and leading.
    private var editorFontSize: Double { vm.editorFontSize }
    private var bodyLineSpacing: CGFloat {
        CGFloat(WritingFocusLogic.lineSpacing(fontSize: editorFontSize, lineHeight: lineHeight))
    }

    var body: some View {
        VStack(spacing: 0) {
            // macOS 26: the bar floats over the scrolling page (ojHeaderBar).
            if !GlassSupport.usesGlass(.toolbarControl) { headerBar }

            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    coverImage
                    header
                    if showOutline, !isContentLocked { outlineList(proxy) }

                    if entry.isHidden && !biometricAuth.isAuthenticated {
                        hiddenContentOverlay
                    } else if entry.body.isEmpty {
                        Text("This entry has no content yet.")
                            .font(OmegaTheme.font(.body))
                            .foregroundColor(theme.secondaryTextColor)
                            .italic()
                    } else {
                        let link = W2EditReaderCache.linkableTitles(vm)
                        MarkdownBodyView(markdown: bodyParts.rest, style: renderStyle(titles: link.titles),
                                         textColor: theme.bodyTextColor, lineSpacing: bodyLineSpacing,
                                         attachments: entry.attachments, db: vm.db,
                                         onResizeImage: isTrash ? nil : { line, width in resizeImage(atLine: line, width: width) },
                                         titlesGeneration: link.generation)
                            .id("reader-body")
                            .environment(\.openURL, OpenURLAction { url in
                                if let title = MarkdownLogic.wikiLinkTitle(from: url) {
                                    vm.openLinkedEntry(titled: title)
                                    return .handled
                                }
                                guard let line = MarkdownLogic.taskLine(from: url) else { return .systemAction }
                                toggleTask(atLine: line)
                                return .handled
                            })
                    }

                    if !entry.attachments.isEmpty && !(entry.isHidden && !biometricAuth.isAuthenticated) {
                        attachmentsSection
                    }

                    if !isTrash && !isContentLocked {
                        BacklinksPanel(vm: vm, entry: entry, showsGraphButton: false) { showGraph = true }
                    }
                }
                .padding(.horizontal, CGFloat(W2EditTextColumn.edgeInset))
                .padding(.vertical, 26)
                // Readable measure: Settings › Reading › Maximum width.
                .frame(maxWidth: readerMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            }
            .ojHeaderBar { headerBar }
        }
        .sheet(isPresented: $showGraph) {
            GraphView(vm: vm) { vm.select($0) }
        }
        .task(id: coverAttachment?.id) { cover.load(coverAttachment, db: vm.db, isHidden: entry.isHidden) }
        .background(theme.backgroundColor)
        .sheet(isPresented: $showHistory) {
            RevisionHistoryView(vm: vm, entry: entry)
        }
        .confirmationDialog(
            "Delete this entry forever?",
            isPresented: $showPermanentDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Forever", role: .destructive) {
                vm.deleteForever(entry)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone. The entry and its attachments will be permanently removed.")
        }
        .confirmationDialog(
            EditorReaderAttachmentPolicy.confirmationTitle(filename: attachmentPendingRemoval?.filename ?? ""),
            isPresented: Binding(get: { attachmentPendingRemoval != nil },
                                 set: { if !$0 { attachmentPendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: attachmentPendingRemoval
        ) { attachment in
            Button(EditorReaderAttachmentPolicy.confirmButton, role: .destructive) {
                vm.deleteAttachment(attachment)
                attachmentPendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { attachmentPendingRemoval = nil }
        } message: { _ in
            Text(EditorReaderAttachmentPolicy.confirmationMessage)
        }
    }

    private var canRemoveAttachments: Bool {
        EditorReaderAttachmentPolicy.canRemove(isTrash: isTrash, isContentLocked: isContentLocked)
    }

    /// Small "remove" control; asks before deleting. Not shown in Trash.
    @ViewBuilder
    private func removeAttachmentButton(_ attachment: Attachment) -> some View {
        if canRemoveAttachments {
            Button { attachmentPendingRemoval = attachment } label: {
                Image(systemName: "xmark.circle")
                    .font(OmegaTheme.font(.caption))
                    .foregroundColor(theme.secondaryTextColor)
            }
            .buttonStyle(.plain)
            .omegaTooltip("Remove…")
            .accessibilityLabel("Remove attachment \(attachment.filename)")
        }
    }

    // MARK: Cover

    /// First image attachment, wide and cropped. Never shown for a locked hidden entry.
    @ViewBuilder
    private var coverImage: some View {
        if showCover, !isContentLocked, let att = coverAttachment, cover.attachmentId == att.id,
           let image = cover.image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: OmegaTheme.Radius.card, style: .continuous))
                .accessibilityLabel("Cover image: \(att.filename)")
        }
    }

    /// The attachment the cover shows (nil when off or locked); decoded off
    /// the main thread through the shared thumbnail cache (`W2EditCoverLoader`).
    private var coverAttachment: Attachment? {
        guard showCover, !isContentLocked else { return nil }
        return entry.attachments.first(where: \.isImage)
    }

    // MARK: Outline (table of contents)

    private var isContentLocked: Bool { entry.isHidden && !biometricAuth.isAuthenticated }

    private var outline: [OutlineHeading] { W2EditReaderCache.outline(of: entry.body).headings }

    private var showsOutlineToggle: Bool {
        !isContentLocked && MarkdownOutline.shouldShow(headings: outline, wordCount: entry.wordCount)
    }

    /// Jumps proportionally to where the heading sits in the text. The renderer emits one text run per
    /// block, so an exact per-heading anchor isn't available; this lands within a screen of the heading.
    private func outlineList(_ proxy: ScrollViewProxy) -> some View {
        let lines = W2EditReaderCache.outline(of: entry.body).lines
        return VStack(alignment: .leading, spacing: 2) {
            Text("CONTENTS").font(OmegaTheme.font(.meta, .semibold)).tracking(0.7).foregroundColor(theme.secondaryTextColor)
                .accessibilityAddTraits(.isHeader)
            ForEach(outline) { h in
                Button {
                    let ratio = min(1, max(0, Double(h.line) / Double(lines)))
                    withAnimation(OmegaTheme.Motion.standard.animation(reduceMotion: reduceMotion)) {
                        proxy.scrollTo("reader-body", anchor: UnitPoint(x: 0, y: ratio))
                    }
                } label: {
                    Text(h.title)
                        .font(OmegaTheme.font(.caption, h.level == 1 ? .semibold : .regular))
                        .foregroundColor(theme.accentColor)
                        .padding(.leading, CGFloat(max(0, h.level - 1)) * 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to \(h.title)")
            }
        }
        .padding(OmegaTheme.Spacing.m)
        .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).fill(theme.cardColor.opacity(0.4)))
    }

    // MARK: Body rendering & tasks

    /// Body without the optional trailing place/weather stamp comment.
    private var bodyParts: (stamp: EntryStamp?, rest: String) { EntryStampCodec.split(entry.body) }

    private func resizeImage(atLine line: Int, width: Int?) {
        guard !isTrash, let newBody = ImageRefs.resizing(body: bodyParts.rest, lineIndex: line, width: width) else { return }
        vm.updateBody(EntryStampCodec.join(stamp: bodyParts.stamp, rest: newBody), for: entry)
    }

    private func renderStyle(titles: Set<String>) -> MarkdownRenderStyle {
        MarkdownRenderStyle(
            linkColor: theme.accentColor, codeColor: theme.accentColor,
            mutedColor: theme.secondaryTextColor, interactiveTasks: !isTrash,
            resolvedLinkTitles: titles,
            fontDesign: ReadingPreferences.readerDesign(family: textFamilyRaw, legacy: readingFontDesign),
            textScale: W2EditTextColumn.textScale(editorFontSize: editorFontSize))
    }

    /// Toggles a task checkbox via the VM's immediate-mutation path (flushes pending autosave first).
    private func toggleTask(atLine line: Int) {
        guard !isTrash, let newBody = MarkdownLogic.togglingTask(inBody: bodyParts.rest, lineIndex: line) else { return }
        vm.updateBody(EntryStampCodec.join(stamp: bodyParts.stamp, rest: newBody), for: entry)
    }

    /// Appends a memo transcript to the stored body (the place/weather stamp
    /// stays last) through the VM's immediate-mutation path. Never offered for
    /// Trash or a locked hidden entry.
    private func insertTranscript(_ transcript: String) {
        guard !isTrash, !isContentLocked else { return }
        let current = vm.entry(id: entry.id) ?? entry
        let body = TranscriptText.appending(transcript, to: current.body)
        guard body != current.body else { return }
        vm.updateBody(body, for: current)
    }

    /// Black or white, whichever contrasts better with the accent color.
    private var onAccentColor: Color {
        let ns = NSColor(theme.accentColor).usingColorSpace(.sRGB) ?? .systemPurple
        return MarkdownLogic.prefersDarkText(onRed: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent))
            ? .black : .white
    }

    // MARK: Toolbar

    /// Toolbar plus the unsaved-changes banner. The hairline under the bar
    /// is only drawn for the stacked (pre-glass) layout.
    @ViewBuilder
    private var headerBar: some View {
        let glass = GlassSupport.usesGlass(.toolbarControl)
        VStack(spacing: 0) {
            OJGlassGroup(spacing: 4) { toolbar }
            if !glass { Divider().opacity(0.25) }
            // A failed save stays visible here after the editor (and its
            // toast) are gone. Reason only — safe for locked hidden entries.
            if let reason = vm.unsavedFailureReason(entryId: entry.id) {
                UnsavedEntryBanner(reason: reason, onRetry: { vm.retryFailedSaves() })
                Divider().opacity(0.25)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: GlassSupport.usesGlass(.toolbarControl) ? 10 : 4) {
            if isTrash {
                Button {
                    vm.restoreFromTrash(entry)
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundColor(theme.accentColor)
                        .ojUnlessGlass(.toolbarControl) { label in
                            label
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.accentColor.opacity(0.15)))
                        }
                }
                .ojGlassButtonStyle(prominent: false)

                Spacer()

                Text("\(max(0, DatabaseManager.trashRetentionDays - entry.daysInTrash)) days until permanent deletion")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)

                ActionButton(icon: "trash.slash", color: .red, active: true, tooltip: "Delete Forever", isDestructive: true) {
                    showPermanentDeleteConfirmation = true
                }
                    .accessibilityLabel("Delete Forever")
                    .ojGlassCluster()
            } else {
                // Primary actions are labeled and few; everything else lives in
                // one labeled "More" menu, with destructive actions separated.
                Button {
                    vm.startEditing(entry)
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(theme.onAccentColor)
                        .ojUnlessGlass(.primaryAction) { label in
                            label
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(theme.accentColor))
                        }
                }
                .ojGlassButtonStyle(prominent: true)
                .omegaTooltip("Edit (⌘↩)")
                .accessibilityLabel("Edit")
                .accessibilityHint("Command-Return")

                HStack(spacing: 4) {
                    ActionButton(icon: entry.isFavorite ? "star.fill" : "star", color: .yellow, active: entry.isFavorite, tooltip: entry.isFavorite ? "Unfavorite" : "Favorite") {
                        vm.toggleFavorite(entry)
                    }
                        .accessibilityLabel(entry.isFavorite ? "Unfavorite" : "Favorite")
                    ActionButton(icon: entry.isPinned ? "pin.fill" : "pin", color: theme.accentColor, active: entry.isPinned, tooltip: entry.isPinned ? "Unpin" : "Pin") {
                        vm.togglePin(entry)
                    }
                        .accessibilityLabel(entry.isPinned ? "Unpin" : "Pin")
                }
                .ojGlassCluster()

                Spacer()

                // Mood, outline, lock and More share one trailing cluster.
                HStack(spacing: 4) {
                Menu {
                    ForEach(Mood.allCases) { mood in
                        Button {
                            vm.setMood(mood, for: entry)
                        } label: {
                            Text("\(mood.face)  \(mood.label)")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(entry.mood.face).font(OmegaTheme.font(.body))
                        Text(entry.mood.label).font(OmegaTheme.font(.meta))
                    }
                    .foregroundColor(theme.bodyTextColor)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.leading, GlassSupport.usesGlass(.toolbarControl) ? 8 : 0)
                .accessibilityLabel("Mood: \(entry.mood.label). Change mood")
                if showsOutlineToggle {
                    ActionButton(icon: "list.bullet.indent", color: theme.accentColor, active: showOutline, tooltip: "Table of contents") {
                        showOutline.toggle()
                    }
                    .accessibilityLabel("Table of contents")
                }
                if entry.isHidden && biometricAuth.isAuthenticated {
                    ActionButton(icon: "lock.fill", color: theme.accentColor, active: true, tooltip: "Lock hidden entries (⌘L)") {
                        vm.lockHiddenEntries()
                    }
                        .accessibilityLabel("Lock hidden entries (⌘L)")
                }

                moreMenu
                }
                .ojGlassCluster()
            }
        }
        // ⌘P keeps working even though Print moved into the More menu. The
        // zero-size button is still exposed by AppKit in some windows, so it
        // carries a real title instead of an empty one.
        .background(
            Button("Print Entry") { printEntry() }
                .keyboardShortcut("p", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .disabled(isTrash)
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func printEntry() {
        Task {
            guard await vm.revealIfNeeded(entry) else { return }
            ExportManager.printEntry(entry, accent: NSColor(theme.accentColor))
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                Task {
                    guard await vm.revealIfNeeded(entry) else { return }
                    showHistory = true
                }
            } label: { Label("Version History…", systemImage: "clock.arrow.circlepath") }
            if !isTrash && !isContentLocked {
                // Moved here from under the body, where it floated alone.
                Button { showGraph = true } label: {
                    Label("Link Graph…", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .help("See how your entries link together")
            }
            Button { vm.duplicate(entry) } label: { Label("Duplicate", systemImage: "doc.on.doc") }
            Button { vm.copyAsMarkdown(entry) } label: { Label("Copy as Markdown", systemImage: "doc.on.clipboard") }
            Divider()
            Button { printEntry() } label: { Label("Print…  ⌘P", systemImage: "printer") }
            Button {
                Task {
                    guard await vm.revealIfNeeded(entry) else { return }
                    ImportExportPanels.exportCurrentEntry(vm: vm)
                }
            } label: { Label("Export…", systemImage: "square.and.arrow.up") }
            Divider()
            Button { vm.toggleArchive(entry) } label: {
                Label(entry.isArchived ? "Unarchive" : "Archive", systemImage: entry.isArchived ? "tray.and.arrow.up" : "archivebox")
            }
            Button { vm.toggleHidden(entry) } label: {
                Label(entry.isHidden ? "Unhide" : "Hide", systemImage: entry.isHidden ? "lock.open" : "lock")
            }
            Divider()
            Button(role: .destructive) { vm.deleteEntry(entry) } label: {
                Label("Move to Trash", systemImage: "trash")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .font(OmegaTheme.font(.meta, .medium))
                .foregroundColor(theme.secondaryTextColor)
                .padding(.horizontal, GlassSupport.usesGlass(.toolbarControl) ? 6 : 0)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .omegaTooltip("More actions")
        .accessibilityLabel("More actions")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(entry.displayTitle)
                .font(OmegaTheme.font(.title, .bold, design: .serif))
                .foregroundColor(theme.titleTextColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            // Locked hidden entries show mood + date only: word count, reading
            // time and the place stamp are body-derived (Core helper gates them).
            let chips = A11yDescriptions.readerMetaChips(
                mood: entry.mood.face + " " + entry.mood.label,
                date: entry.createdAt.formatted(date: .long, time: .shortened),
                wordCount: isContentLocked ? 0 : entry.wordCount,
                readingTime: isContentLocked ? "" : entry.readingTime,
                stampSummary: isContentLocked ? nil : bodyParts.stamp.flatMap { $0.isEmpty ? nil : $0.summary },
                canShowContent: !isContentLocked)
            FlowLayout(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { index, text in
                    metaChip(text, color: index == 0 ? entry.mood.color : nil)
                }
            }

            if !entry.tags.isEmpty && !(entry.isHidden && !biometricAuth.isAuthenticated) {
                FlowLayout(spacing: 5) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(OmegaTheme.font(.meta, .medium))
                            .foregroundColor(theme.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                            .accessibilityLabel("Tag \(tag)")
                    }
                }
            }

            if entry.updatedAt.timeIntervalSince(entry.createdAt) > 60 {
                Text("Edited \(entry.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor.opacity(0.8))
            }

            Divider().opacity(0.2).padding(.top, 2)
        }
    }

    // MARK: Hidden Content Overlay

    private var hiddenContentOverlay: some View {
        VStack(spacing: 14) {
            Divider().opacity(0.2)

            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [theme.accentColor.opacity(0.25), theme.accentColor.opacity(0.06)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .frame(width: 64, height: 64)
                Image(systemName: "lock.fill")
                    .font(OmegaTheme.font(.title, .light))
                    .foregroundColor(theme.accentColor)
            }

            VStack(spacing: 5) {
                Text("Content Hidden")
                    .font(OmegaTheme.font(.bodyLarge, .semibold, design: .serif))
                    .foregroundColor(theme.titleTextColor)

                Text("Authenticate with \(biometricAuth.biometricType) to view this entry.")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
            }

            Button {
                Task { _ = await biometricAuth.authenticate() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: biometricAuth.biometricType == "Touch ID" ? "touchid" : "lock.open.fill")
                        .font(OmegaTheme.font(.caption))
                    Text("Unlock")
                        .font(OmegaTheme.font(.caption, .semibold))
                }
                .foregroundColor(onAccentColor)
                .ojAccentCapsule(theme.accentColor, horizontal: 20, vertical: 8)
            }
            .ojGlassButtonStyle(prominent: true, height: 36)
            .accessibilityLabel("Unlock entry with \(biometricAuth.biometricType)")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private func metaChip(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(OmegaTheme.font(.meta))
            .lineLimit(1)
            .fixedSize()
            .foregroundColor(color ?? theme.secondaryTextColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule().fill((color ?? theme.secondaryTextColor).opacity(0.12))
            )
    }

    // MARK: Attachments

    /// Capped, cached thumbnail so re-rendering doesn't re-decrypt and decode
    /// full-size photos every time.
    private func attachmentThumbnail(_ attachment: Attachment) -> NSImage? {
        if let hit = AttachmentPreview.cached(attachment.id) { return hit }
        guard let data = vm.db.readAttachmentData(attachment),
              let image = AttachmentPreview.thumbnail(from: data, maxPixel: 132) else { return nil }
        AttachmentPreview.store(image, for: attachment.id)
        return image
    }

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().opacity(0.2)
            Text("ATTACHMENTS (\(entry.attachments.count))")
                .font(OmegaTheme.font(.meta, .semibold))
                .tracking(0.7)
                .foregroundColor(theme.secondaryTextColor)

            ForEach(entry.attachments) { attachment in
                if attachment.isAudio {
                    HStack(spacing: 9) {
                        AudioMemoRow(attachment: attachment, db: vm.db,
                                     onInsertTranscript: isTrash || isContentLocked ? nil : { insertTranscript($0) })
                        removeAttachmentButton(attachment)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.cardColor.opacity(0.4)))
                } else {
                HStack(spacing: 9) {
                    if attachment.isImage, let image = attachmentThumbnail(attachment) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: "doc.fill")
                            .font(OmegaTheme.font(.heading))
                            .foregroundColor(theme.accentColor)
                            .frame(width: 44, height: 44)
                            .background(RoundedRectangle(cornerRadius: 6).fill(theme.cardColor.opacity(0.6)))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachment.filename)
                            .font(OmegaTheme.font(.caption, .medium))
                            .foregroundColor(theme.titleTextColor)
                            .lineLimit(1)
                        Text(attachment.mimeType)
                            .font(OmegaTheme.font(.meta))
                            .foregroundColor(theme.secondaryTextColor)
                    }
                    Spacer()
                    Button {
                        // Attachments are encrypted at rest; decrypt to a
                        // transient temp file for the external app.
                        if let tempURL = vm.db.openAttachmentExternally(attachment) {
                            NSWorkspace.shared.open(tempURL)
                            AttachmentPreview.scheduleTempCleanup(of: tempURL)
                        } else {
                            vm.showToast("Couldn't open attachment", isError: true)
                        }
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .font(OmegaTheme.font(.caption))
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                    .omegaTooltip("Open")
                    .accessibilityLabel("Open attachment \(attachment.filename)")

                    removeAttachmentButton(attachment)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.cardColor.opacity(0.4)))
                }
            }
        }
    }
}

// MARK: - Unsaved banner

/// Persistent, non-blocking "Not saved · reason · Retry" strip shown in the
/// reader while the entry's latest text is only in memory.
struct UnsavedEntryBanner: View {
    let reason: SaveFailureReason
    let onRetry: () -> Void
    /// Test seam: reports the Retry button's frame.
    var onFrame: ((CGRect) -> Void)? = nil

    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(SaveUnsavedPresentation.bannerText(reason))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(OmegaTheme.font(.caption, .medium))
            .foregroundColor(theme.dangerColor)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SaveUnsavedPresentation.bannerAccessibilityLabel(reason))
            .accessibilityIdentifier("reader-unsaved-banner")
            .layoutPriority(1)
            Spacer(minLength: 4)
            Button(SaveStatusPresentation.retryLabel, action: onRetry)
                .buttonStyle(.plain)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundColor(theme.accentColor)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                .accessibilityLabel(SaveStatusPresentation.retryAccessibilityLabel)
                .accessibilityIdentifier("reader-unsaved-retry")
                .help(SaveStatusPresentation.help(.failed(reason)) ?? "")
                .fixedSize()
                .layoutPriority(2)
                .background {
                    if let report = onFrame {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { report(geo.frame(in: .global)) }
                                .onChange(of: geo.frame(in: .global)) { _, f in report(f) }
                        }
                    }
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.dangerColor.opacity(0.10))
    }
}
