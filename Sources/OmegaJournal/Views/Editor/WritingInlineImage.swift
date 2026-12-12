import SwiftUI
import AppKit
import OmegaJournalCore

/// Inline image for a `![](omega-attachment://file#w=N)` line: decrypted and
/// downsampled off the main actor through `W2BrowseThumbnailCache` (capped at
/// `maxPixel`, purged when hidden entries lock), never the full-size photo.
struct InlineAttachmentImage: View {
    let attachment: Attachment?
    let alt: String
    let requestedWidth: Int?
    let db: DatabaseManager
    /// The entry is hidden (its image is never kept once the session locks).
    var isHidden: Bool = false
    /// Absolute source line in the entry body; nil disables resizing.
    var onResize: ((Int?) -> Void)?
    private let theme = ThemeManager.shared
    @State private var loaded: NSImage?
    @State private var failed = false

    /// Longest side of the decoded image, in pixels.
    static let maxPixel = 1600
    /// Height reserved while the first decode runs, so the text below doesn't jump far.
    static let placeholderHeight: CGFloat = 180

    var body: some View {
        // A cached image draws on the first frame (no placeholder, no jump).
        let image = loaded ?? attachment.flatMap { W2BrowseThumbnailCache.shared.cached(id: $0.id, maxPixel: Self.maxPixel) }
        Group {
            if let image {
                GeometryReader { geo in
                    let natural = Double(image.size.width)
                    let w = ImageRefs.displayWidth(requested: requestedWidth, natural: natural, available: Double(geo.size.width))
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: CGFloat(w))
                        .clipShape(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contextMenu { resizeMenu }
                        .accessibilityLabel(alt.isEmpty ? "Image" : alt)
                }
                .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                .frame(maxWidth: CGFloat(max(requestedWidth ?? 100_000, 40)), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if attachment != nil && !failed {
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                    .fill(theme.cardColor.opacity(0.35))
                    .frame(maxWidth: CGFloat(max(requestedWidth ?? 100_000, 40)))
                    .frame(height: Self.placeholderHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(alt.isEmpty ? "Image, loading" : "\(alt), loading")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                    Text(attachment == nil ? "Image not attached" : "Image unavailable")
                }
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.secondaryTextColor)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip).fill(theme.cardColor.opacity(0.5)))
            }
        }
        .task(id: attachment?.id) { await load() }
    }

    @ViewBuilder private var resizeMenu: some View {
        if let onResize {
            Button("Small") { onResize(ImageRefs.presetWidths[0]) }
            Button("Medium") { onResize(ImageRefs.presetWidths[1]) }
            Button("Large") { onResize(ImageRefs.presetWidths[2]) }
            Button("Original size") { onResize(nil) }
        }
    }

    private func load() async {
        guard let attachment else { return }
        let cache = W2BrowseThumbnailCache.shared
        if let hit = cache.cached(id: attachment.id, maxPixel: Self.maxPixel) { loaded = hit; return }
        failed = false
        let image = await cache.thumbnail(for: attachment, in: db, maxPixel: Self.maxPixel, isHidden: isHidden)
        guard !Task.isCancelled else { return }
        loaded = image
        failed = image == nil
    }
}
