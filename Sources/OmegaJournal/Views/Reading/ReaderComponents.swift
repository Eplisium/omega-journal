import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Reader pieces
//
// ReadView's toolbar, header, hidden-content gate and attachments, each
// taking only what it renders. Masking: the header gets `isContentLocked`
// and hides body-derived chips and tags; ReadView shows the attachments and
// backlinks only when the entry is not locked (and the gate instead of the
// body when it is).

/// Restore / Delete Forever in Trash; Edit, favourite, pin, mood, outline,
/// lock and More elsewhere. ⌘P prints from a hidden button.
struct ReaderToolbar: View {
    var vm: JournalViewModel
    let entry: JournalEntry
    let isTrash: Bool
    let isContentLocked: Bool
    let showsOutlineToggle: Bool
    @Binding var showOutline: Bool
    @Binding var showHistory: Bool
    @Binding var showGraph: Bool
    @Binding var showPermanentDeleteConfirmation: Bool

    private let theme = ThemeManager.shared

    var body: some View {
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
                if entry.isHidden && !isContentLocked {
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
}

/// Title, meta chips, tags and the edited line.
struct ReaderHeader: View {
    let entry: JournalEntry
    /// The place/weather summary (nil when none; ignored while locked).
    let stampSummary: String?
    let isContentLocked: Bool

    private let theme = ThemeManager.shared

    /// The chips shown: locked hidden entries show mood + date only — word
    /// count, reading time and the place stamp are body-derived.
    static func chips(for entry: JournalEntry, stampSummary: String?, isContentLocked: Bool) -> [String] {
        A11yDescriptions.readerMetaChips(
            mood: entry.mood.face + " " + entry.mood.label,
            date: entry.createdAt.formatted(date: .long, time: .shortened),
            wordCount: isContentLocked ? 0 : entry.wordCount,
            readingTime: isContentLocked ? "" : entry.readingTime,
            stampSummary: isContentLocked ? nil : stampSummary,
            canShowContent: !isContentLocked)
    }

    /// Tags are shown only while the content is visible.
    static func visibleTags(for entry: JournalEntry, isContentLocked: Bool) -> [String] {
        isContentLocked ? [] : entry.tags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(entry.displayTitle)
                .font(OmegaTheme.font(.title, .bold, design: .serif))
                .foregroundColor(theme.titleTextColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            let chips = Self.chips(for: entry, stampSummary: stampSummary, isContentLocked: isContentLocked)
            FlowLayout(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { index, text in
                    metaChip(text, color: index == 0 ? entry.mood.color : nil)
                }
            }

            let tags = Self.visibleTags(for: entry, isContentLocked: isContentLocked)
            if !tags.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(tags, id: \.self) { tag in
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
}

/// Shown instead of a locked hidden entry's body: lock badge and Unlock.
struct HiddenContentGate: View {
    private let theme = ThemeManager.shared
    private let biometricAuth = BiometricAuth.shared

    /// Black or white, whichever contrasts better with the accent color.
    private var onAccentColor: Color {
        let ns = NSColor(theme.accentColor).usingColorSpace(.sRGB) ?? .systemPurple
        return MarkdownLogic.prefersDarkText(onRed: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent))
            ? .black : .white
    }

    var body: some View {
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
}

/// The attachments list: voice memos with their player, files and images
/// with a thumbnail, Open and (when allowed) Remove. Only shown while the
/// entry's content is visible.
struct ReaderAttachments: View {
    var vm: JournalViewModel
    let attachments: [Attachment]
    let isHidden: Bool
    let canRemove: Bool
    /// Nil when transcripts can't be inserted (Trash, locked).
    let onInsertTranscript: ((String) -> Void)?
    let onRemove: (Attachment) -> Void

    private let theme = ThemeManager.shared

    /// Row thumbnail side, in points.
    static let thumbnailSide: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().opacity(0.2)
            Text("ATTACHMENTS (\(attachments.count))")
                .font(OmegaTheme.font(.meta, .semibold))
                .tracking(0.7)
                .foregroundColor(theme.secondaryTextColor)

            ForEach(attachments) { attachment in
                if attachment.isAudio {
                    HStack(spacing: 9) {
                        AudioMemoRow(attachment: attachment, db: vm.db, onInsertTranscript: onInsertTranscript)
                        removeButton(attachment)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.cardColor.opacity(0.4)))
                } else {
                    fileRow(attachment)
                }
            }
        }
    }

    private func fileRow(_ attachment: Attachment) -> some View {
        HStack(spacing: 9) {
            thumbnail(attachment)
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

            removeButton(attachment)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.cardColor.opacity(0.4)))
    }

    /// Capped, cached thumbnail so re-rendering doesn't re-decrypt and decode
    /// full-size photos every time.
    @ViewBuilder
    private func thumbnail(_ attachment: Attachment) -> some View {
        if attachment.isImage, let image = Self.legacyThumbnail(attachment, db: vm.db) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            fileIcon
        }
    }

    private static func legacyThumbnail(_ attachment: Attachment, db: DatabaseManager) -> NSImage? {
        if let hit = AttachmentPreview.cached(attachment.id) { return hit }
        guard let data = db.readAttachmentData(attachment),
              let image = AttachmentPreview.thumbnail(from: data, maxPixel: 132) else { return nil }
        AttachmentPreview.store(image, for: attachment.id)
        return image
    }

    private var fileIcon: some View {
        Image(systemName: "doc.fill")
            .font(OmegaTheme.font(.heading))
            .foregroundColor(theme.accentColor)
            .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
            .background(RoundedRectangle(cornerRadius: 6).fill(theme.cardColor.opacity(0.6)))
    }

    /// Small "remove" control; asks before deleting. Not shown in Trash.
    @ViewBuilder
    private func removeButton(_ attachment: Attachment) -> some View {
        if canRemove {
            Button { onRemove(attachment) } label: {
                Image(systemName: "xmark.circle")
                    .font(OmegaTheme.font(.caption))
                    .foregroundColor(theme.secondaryTextColor)
            }
            .buttonStyle(.plain)
            .omegaTooltip("Remove…")
            .accessibilityLabel("Remove attachment \(attachment.filename)")
        }
    }
}
