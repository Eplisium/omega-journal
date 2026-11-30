import AppKit
import CryptoKit
import ImageIO
import SwiftUI

// MARK: - Async attachment thumbnails

/// Small, downsampled attachment thumbnails for list rows (and any other
/// surface that shows a picture smaller than its source).
///
/// Rows used to read, decrypt and decode the full-size image on the main
/// actor inside `body`, and a miss was never remembered — scrolling a list of
/// photo entries stalled on every redraw. This cache:
/// - reads + decrypts + downsamples OFF the main actor (ImageIO
///   `CGImageSourceCreateThumbnailAtIndex`, never a full decode);
/// - is keyed by attachment id + pixel size, so two sizes never collide;
/// - is an `NSCache` limited by decoded byte cost (and a count cap);
/// - coalesces concurrent requests for one key and remembers failures;
/// - is purged on every hidden-entry lock change, and a load that was in
///   flight across a lock is discarded instead of stored, so no thumbnail
///   derived from a hidden entry outlives the unlocked session.
///
/// Public API (main actor):
/// - `cached(id:maxPixel:)` — synchronous hit or nil (safe in `body`).
/// - `thumbnail(for:in:maxPixel:isHidden:)` — async load for an attachment.
/// - `thumbnail(key:maxPixel:allowStore:read:)` — async load from any
///   `@Sendable` data source (the seam tests use).
/// - `purge()` — drop everything (also runs on lock changes).
@MainActor
final class W2BrowseThumbnailCache {
    static let shared = W2BrowseThumbnailCache()

    /// Default limits: ~48 MB of decoded pixels, 600 thumbnails.
    init(totalCostLimit: Int = 48 * 1024 * 1024, countLimit: Int = 600, observeLock: Bool = true) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
        if observeLock {
            BiometricAuth.shared.observeSessionChanges(owner: self) { [weak self] in self?.purge() }
        }
    }

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<W2BrowseDecodedThumbnail?, Never>] = [:]
    private var failures: Set<String> = []
    /// Bumped by `purge()`; a load started under an older generation is dropped.
    private(set) var generation = 0

    nonisolated static func cacheKey(id: String, maxPixel: Int) -> String { "\(id)#\(maxPixel)" }

    /// Synchronous lookup (no I/O) — safe to call from a view body.
    func cached(id: String, maxPixel: Int) -> NSImage? {
        cache.object(forKey: Self.cacheKey(id: id, maxPixel: maxPixel) as NSString)
    }

    /// True when an earlier load for this key failed (not an image, unreadable).
    func hasFailed(id: String, maxPixel: Int) -> Bool {
        failures.contains(Self.cacheKey(id: id, maxPixel: maxPixel))
    }

    /// Loads (or returns the cached) thumbnail of an image attachment.
    /// Hidden-entry thumbnails are never stored once the session is locked.
    func thumbnail(for attachment: Attachment, in db: DatabaseManager, maxPixel: Int, isHidden: Bool) async -> NSImage? {
        guard attachment.isImage else { return nil }
        if let hit = cached(id: attachment.id, maxPixel: maxPixel) { return hit }
        guard let url = db.attachmentFileURL(id: attachment.id, filename: attachment.filename),
              let key = try? JournalCrypto.key() else { return nil }
        let auth = BiometricAuth.shared
        return await thumbnail(key: attachment.id, maxPixel: maxPixel,
                               allowStore: { !isHidden || auth.isAuthenticated }) {
            let sealed = try Data(contentsOf: url)
            return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)
        }
    }

    /// Core loader: `read` runs off the main actor and returns the image
    /// bytes; the bytes are downsampled there too. `allowStore` is checked on
    /// the main actor once the work finishes.
    func thumbnail(key id: String, maxPixel: Int,
                   allowStore: @escaping @MainActor () -> Bool = { true },
                   read: @escaping @Sendable () throws -> Data) async -> NSImage? {
        let key = Self.cacheKey(id: id, maxPixel: maxPixel)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        guard maxPixel > 0, !failures.contains(key) else { return nil }
        let startGeneration = generation

        let task: Task<W2BrowseDecodedThumbnail?, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task.detached(priority: .utility) {
                guard !Task.isCancelled, let data = try? read() else { return nil }
                return W2BrowseDecodedThumbnail.make(from: data, maxPixel: maxPixel)
            }
            inFlight[key] = task
        }
        let decoded = await task.value
        if inFlight[key] == task { inFlight[key] = nil }

        // A lock (purge) happened while decoding: hand nothing back, store nothing.
        guard generation == startGeneration, allowStore() else { return nil }
        guard let decoded else {
            failures.insert(key)
            return nil
        }
        if let raced = cache.object(forKey: key as NSString) { return raced }
        let image = decoded.nsImage
        cache.setObject(image, forKey: key as NSString, cost: decoded.byteCost)
        return image
    }

    /// Drops every thumbnail, failure and in-flight result.
    func purge() {
        generation += 1
        cache.removeAllObjects()
        failures.removeAll()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }
}

/// A decoded, downsampled CGImage handed from the worker back to the main
/// actor. `CGImage` is immutable once created, so crossing actors is safe.
nonisolated struct W2BrowseDecodedThumbnail: @unchecked Sendable {
    let cgImage: CGImage

    var pixelWidth: Int { cgImage.width }
    var pixelHeight: Int { cgImage.height }
    var byteCost: Int { max(1, cgImage.bytesPerRow * cgImage.height) }

    @MainActor var nsImage: NSImage {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return image
    }

    /// Downsamples `data` so its longest side is at most `maxPixel` (never
    /// upscales, honours EXIF orientation). Nil for non-image data.
    static func make(from data: Data, maxPixel: Int) -> W2BrowseDecodedThumbnail? {
        guard maxPixel > 0,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return W2BrowseDecodedThumbnail(cgImage: cg)
    }
}

// MARK: - Row thumbnail view

/// A fixed-size attachment thumbnail that loads asynchronously through
/// `W2BrowseThumbnailCache`. The frame is reserved up front (no row jump when
/// the picture arrives); a soft placeholder shows until then.
struct W2BrowseAttachmentThumbnail: View {
    let attachment: Attachment
    let db: DatabaseManager
    let side: CGFloat
    let isHidden: Bool
    var cornerRadius: CGFloat = OmegaTheme.Radius.chip

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: NSImage?
    private let theme = ThemeManager.shared

    private var maxPixel: Int { Int((side * max(displayScale, 1)).rounded(.up)) }

    var body: some View {
        let cached = loaded ?? W2BrowseThumbnailCache.shared.cached(id: attachment.id, maxPixel: maxPixel)
        ZStack {
            if let cached {
                Image(nsImage: cached)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                theme.secondaryTextColor.opacity(0.08)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
        .task(id: W2BrowseThumbnailCache.cacheKey(id: attachment.id, maxPixel: maxPixel)) {
            guard cached == nil else { return }
            loaded = await W2BrowseThumbnailCache.shared.thumbnail(
                for: attachment, in: db, maxPixel: maxPixel, isHidden: isHidden)
        }
    }
}
