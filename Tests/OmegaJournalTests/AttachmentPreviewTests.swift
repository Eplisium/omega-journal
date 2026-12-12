import Testing
import AppKit
import Foundation
@testable import OmegaJournal

@Suite("Attachment preview helpers")
@MainActor
struct AttachmentPreviewTests {
    private func pngData(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    // Thumbnails moved to W2BrowseThumbnailCache (off-main, purged on lock);
    // these pin the same capping rules on its decoder.
    @Test("thumbnails are capped to the max pixel size, keeping aspect")
    func thumbnailCap() throws {
        let t = try #require(W2BrowseDecodedThumbnail.make(from: pngData(width: 2000, height: 1000), maxPixel: 300))
        #expect(max(t.pixelWidth, t.pixelHeight) <= 300)
        #expect(t.pixelWidth == 300 && t.pixelHeight == 150)
    }

    @Test("small images are not upscaled; garbage yields nil")
    func smallAndGarbage() throws {
        let t = try #require(W2BrowseDecodedThumbnail.make(from: pngData(width: 40, height: 20), maxPixel: 300))
        #expect(t.pixelWidth == 40)
        #expect(W2BrowseDecodedThumbnail.make(from: Data([1, 2, 3]), maxPixel: 300) == nil)
    }

    @Test("inline images use the shared cache, which a lock purge empties")
    func inlineImagesPurgedOnLock() async throws {
        let cache = W2BrowseThumbnailCache.shared
        let id = "inline-test-\(UUID().uuidString)"
        let png = pngData(width: 2400, height: 1200)
        let image = try #require(await cache.thumbnail(key: id, maxPixel: InlineAttachmentImage.maxPixel) { png })
        #expect(image.representations.first?.pixelsWide == InlineAttachmentImage.maxPixel)
        #expect(cache.cached(id: id, maxPixel: InlineAttachmentImage.maxPixel) === image)
        cache.purge()
        #expect(cache.cached(id: id, maxPixel: InlineAttachmentImage.maxPixel) == nil)
    }

    @Test("temp file and its private folder are removed after the delay")
    func tempCleanup() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omega-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("pic.png")
        try Data([1]).write(to: file)
        AttachmentPreview.scheduleTempCleanup(of: file, after: 0.15)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await TestWait.until(timeout: .seconds(15)) { !FileManager.default.fileExists(atPath: dir.path) })
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}
