import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Reader caches

/// The reader used to re-parse the whole body (twice: image split + blocks),
/// rebuild the outline and the `[[link]]` title set on every SwiftUI render.
/// These small memo tables keep the last results keyed by exactly what they
/// depend on, so a re-render with the same body and styling is free.
@MainActor
enum W2EditReaderCache {
    /// A key for render styling (all its inputs are Hashable).
    struct StyleKey: Hashable {
        let link: Color, code: Color, muted: Color
        let interactiveTasks: Bool
        let titlesGeneration: Int
        let design: Font.Design
        let scale: CGFloat

        init(_ style: MarkdownRenderStyle, titlesGeneration: Int) {
            scale = style.textScale
            link = style.linkColor; code = style.codeColor; muted = style.mutedColor
            interactiveTasks = style.interactiveTasks
            self.titlesGeneration = titlesGeneration
            design = style.fontDesign
        }
    }

    private struct SegmentKey: Hashable {
        let text: String
        let lineOffset: Int
        let style: StyleKey
    }

    /// Bounded LRU of rendered segments (a few entries: reader + split preview).
    private static var segments: [SegmentKey: [MarkdownRenderer.Segment]] = [:]
    private static var segmentOrder: [SegmentKey] = []
    static let segmentCapacity = 24
    /// Renders performed (tests).
    private(set) static var renderCount = 0

    static func renderSegments(_ text: String, style: MarkdownRenderStyle, lineOffset: Int,
                               titlesGeneration: Int) -> [MarkdownRenderer.Segment] {
        let key = SegmentKey(text: text, lineOffset: lineOffset, style: StyleKey(style, titlesGeneration: titlesGeneration))
        if let hit = segments[key] {
            if segmentOrder.last != key, let i = segmentOrder.firstIndex(of: key) {
                segmentOrder.remove(at: i); segmentOrder.append(key)
            }
            return hit
        }
        renderCount += 1
        let rendered = MarkdownRenderer.renderSegments(text, style: style, lineOffset: lineOffset)
        segments[key] = rendered
        segmentOrder.append(key)
        while segmentOrder.count > segmentCapacity { segments[segmentOrder.removeFirst()] = nil }
        return rendered
    }

    // Outline (headings + line count) of the last body shown.
    private static var outline: (body: String, headings: [OutlineHeading], lines: Int)?

    static func outline(of body: String) -> (headings: [OutlineHeading], lines: Int) {
        if let outline, outline.body == body { return (outline.headings, outline.lines) }
        let value = (MarkdownOutline.headings(in: body), MarkdownOutline.lineCount(in: body))
        outline = (body, value.0, value.1)
        return value
    }

    // MARK: Stamp split

    private static var lastParts: (body: String, stamp: EntryStamp?, rest: String)?
    /// Stamp splits computed, per body hash (tests; capped).
    private(set) static var bodyPartsSplits: [Int: Int] = [:]

    /// `EntryStampCodec.split`, remembered for the last body.
    static func bodyParts(of body: String) -> (stamp: EntryStamp?, rest: String) {
        if let hit = lastParts, hit.body == body { return (hit.stamp, hit.rest) }
        if bodyPartsSplits.count > 256 { bodyPartsSplits.removeAll() }
        bodyPartsSplits[body.hashValue, default: 0] += 1
        let parts = EntryStampCodec.split(body)
        lastParts = (body, parts.stamp, parts.rest)
        return parts
    }

    static func reset() {
        segments = [:]; segmentOrder = []; outline = nil; titleSets = [:]
        MarkdownBodyPieces.reset()
        lastParts = nil
    }

    // MARK: Linkable titles

    /// The `[[link]]` title set, cached per view model against a cheap
    /// generation: the count and the (id, title) hash of the lists it reads.
    /// Bodies are not part of it, so typing never rebuilds it.
    private final class TitleSet {
        weak var owner: JournalViewModel?
        let generation: Int
        let titles: Set<String>
        init(owner: JournalViewModel, generation: Int, titles: Set<String>) {
            self.owner = owner; self.generation = generation; self.titles = titles
        }
    }
    private static var titleSets: [ObjectIdentifier: TitleSet] = [:]
    private(set) static var titleBuildCount = 0

    static func titleGeneration(_ vm: JournalViewModel) -> Int {
        var hasher = Hasher()
        hasher.combine(vm.isSessionUnlocked)
        for list in [vm.entries, vm.archivedEntries, vm.hiddenEntries] {
            hasher.combine(list.count)
            for e in list { hasher.combine(e.id); hasher.combine(e.title); hasher.combine(e.isHidden) }
        }
        return hasher.finalize()
    }

    static func linkableTitles(_ vm: JournalViewModel) -> (titles: Set<String>, generation: Int) {
        let generation = titleGeneration(vm)
        let key = ObjectIdentifier(vm)
        if let hit = titleSets[key], hit.owner === vm, hit.generation == generation { return (hit.titles, generation) }
        titleBuildCount += 1
        let titles = vm.linkableTitles()
        titleSets = titleSets.filter { $0.value.owner != nil }
        titleSets[key] = TitleSet(owner: vm, generation: generation, titles: titles)
        return (titles, generation)
    }
}

// MARK: - Cover image (decoded off the main thread)

/// The reader's cover. Decrypt + downsample run off the main actor in the
/// app's one thumbnail cache (`W2BrowseThumbnailCache`, shared with list
/// rows): bounded, purged when hidden entries lock, and it never stores a
/// locked hidden entry's image. This only holds what the reader shows.
@MainActor
@Observable
final class W2EditCoverLoader {
    /// Longest side of the decoded cover, in pixels.
    static let maxPixel = 1400
    private(set) var image: NSImage?
    private(set) var attachmentId: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func load(_ attachment: Attachment?, db: DatabaseManager, isHidden: Bool,
              cache: W2BrowseThumbnailCache = .shared) {
        guard let attachment else {
            task?.cancel(); task = nil
            if image != nil { image = nil }
            attachmentId = nil
            return
        }
        if attachmentId == attachment.id, image != nil { return }
        attachmentId = attachment.id
        task?.cancel()
        if let hit = cache.cached(id: attachment.id, maxPixel: Self.maxPixel) { image = hit; return }
        image = nil
        task = Task { [weak self] in
            let decoded = await cache.thumbnail(for: attachment, in: db, maxPixel: Self.maxPixel, isHidden: isHidden)
            guard !Task.isCancelled, let self, self.attachmentId == attachment.id else { return }
            self.image = decoded
        }
    }
}
