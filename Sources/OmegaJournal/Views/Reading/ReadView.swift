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

    /// Body evaluations (tests).
    static var bodyEvaluations = 0

    var body: some View {
        let _ = Self.bodyEvaluations += 1
        let parts = bodyParts
        VStack(spacing: 0) {
            // macOS 26: the bar floats over the scrolling page (ojHeaderBar).
            if !GlassSupport.usesGlass(.toolbarControl) { headerBar }

            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    coverImage
                    ReaderHeader(entry: entry, stampSummary: parts.stamp.flatMap { $0.isEmpty ? nil : $0.summary },
                                 isContentLocked: isContentLocked)
                    if showOutline, !isContentLocked { outlineList(proxy) }

                    if isContentLocked {
                        HiddenContentGate()
                    } else if entry.body.isEmpty {
                        Text("This entry has no content yet.")
                            .font(OmegaTheme.font(.body))
                            .foregroundStyle(theme.secondaryTextColor)
                            .italic()
                    } else {
                        let link = W2EditReaderCache.linkableTitles(vm)
                        MarkdownBodyView(markdown: parts.rest, style: renderStyle(titles: link.titles),
                                         textColor: theme.bodyTextColor, lineSpacing: bodyLineSpacing,
                                         attachments: entry.attachments, db: vm.db, isHidden: entry.isHidden,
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

                    if !entry.attachments.isEmpty && !isContentLocked {
                        ReaderAttachments(
                            vm: vm, attachments: entry.attachments, isHidden: entry.isHidden,
                            canRemove: canRemoveAttachments,
                            onInsertTranscript: isTrash || isContentLocked ? nil : { insertTranscript($0) },
                            onRemove: { attachmentPendingRemoval = $0 })
                    }

                    if !isTrash && !isContentLocked {
                        BacklinksPanel(vm: vm, entry: entry, showsGraphButton: false) { showGraph = true }
                    }
                }
                .padding(.horizontal, CGFloat(ReadingTextColumn.edgeInset))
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
            Text("CONTENTS").font(OmegaTheme.font(.meta, .semibold)).tracking(0.7).foregroundStyle(theme.secondaryTextColor)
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
                        .foregroundStyle(theme.accentColor)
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

    /// Body without the optional trailing place/weather stamp comment
    /// (memoised: the stamp regex used to run several times per render).
    private var bodyParts: (stamp: EntryStamp?, rest: String) { W2EditReaderCache.bodyParts(of: entry.body) }

    private func resizeImage(atLine line: Int, width: Int?) {
        guard !isTrash, let newBody = ImageRefs.resizing(body: bodyParts.rest, lineIndex: line, width: width) else { return }
        vm.updateBody(EntryStampCodec.join(stamp: bodyParts.stamp, rest: newBody), for: entry)
    }

    private func renderStyle(titles: Set<String>) -> MarkdownRenderStyle {
        .reader(interactiveTasks: !isTrash, resolvedLinkTitles: titles, editorFontSize: editorFontSize,
                textFamily: textFamilyRaw, legacyFontDesign: readingFontDesign)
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

    // MARK: Toolbar

    /// Toolbar plus the unsaved-changes banner. The hairline under the bar
    /// is only drawn for the stacked (pre-glass) layout.
    @ViewBuilder
    private var headerBar: some View {
        let glass = GlassSupport.usesGlass(.toolbarControl)
        VStack(spacing: 0) {
            OJGlassGroup(spacing: 4) {
                ReaderToolbar(vm: vm, entry: entry, isTrash: isTrash, isContentLocked: isContentLocked,
                              showsOutlineToggle: showsOutlineToggle, showOutline: $showOutline,
                              showHistory: $showHistory, showGraph: $showGraph,
                              showPermanentDeleteConfirmation: $showPermanentDeleteConfirmation)
            }
            if !glass { Divider().opacity(0.25) }
            // A failed save stays visible here after the editor (and its
            // toast) are gone. Reason only — safe for locked hidden entries.
            if let reason = vm.unsavedFailureReason(entryId: entry.id) {
                UnsavedEntryBanner(reason: reason, onRetry: { vm.retryFailedSaves() })
                Divider().opacity(0.25)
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
            .foregroundStyle(theme.dangerColor)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SaveUnsavedPresentation.bannerAccessibilityLabel(reason))
            .accessibilityIdentifier("reader-unsaved-banner")
            .layoutPriority(1)
            Spacer(minLength: 4)
            Button(SaveStatusPresentation.retryLabel, action: onRetry)
                .buttonStyle(.plain)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundStyle(theme.accentColor)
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
