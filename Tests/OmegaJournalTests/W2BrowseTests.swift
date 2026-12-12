import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
import OmegaJournalCore

// MARK: - Instant row selection

@Suite("W2 browse · row click routing")
struct W2BrowseRowClickTests {
    typealias C = W2BrowseRowClick

    @Test("the first click selects at once; the second opens the editor")
    func singleThenDouble() {
        #expect(C.action(clickCount: 1, isBulkSelecting: false, isTrash: false) == .select)
        #expect(C.action(clickCount: 2, isBulkSelecting: false, isTrash: false) == .edit)
        // Triple-click doesn't open a second editor.
        #expect(C.action(clickCount: 3, isBulkSelecting: false, isTrash: false) == .none)
    }

    @Test("keyboard / accessibility activation (no click count) selects")
    func zeroCountSelects() {
        #expect(C.action(clickCount: 0, isBulkSelecting: false, isTrash: false) == .select)
    }

    @Test("Trash rows never open the editor")
    func trashNoEdit() {
        #expect(C.action(clickCount: 1, isBulkSelecting: false, isTrash: true) == .select)
        #expect(C.action(clickCount: 2, isBulkSelecting: false, isTrash: true) == .none)
    }

    @Test("bulk mode toggles on every click, even a fast second one")
    func bulkToggles() {
        for count in 0...3 {
            #expect(C.action(clickCount: count, isBulkSelecting: true, isTrash: false) == .toggleBulk)
            #expect(C.action(clickCount: count, isBulkSelecting: true, isTrash: true) == .toggleBulk)
        }
    }
}

// MARK: - Thumbnail cache

@Suite("W2 browse · thumbnail cache")
struct W2BrowseThumbnailCacheTests {
    /// A solid-colour PNG of the given pixel size.
    static func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPurple.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// Thread-safe call counter for the off-main `read` closure.
    nonisolated final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func hit() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    @Test("downsamples to the requested pixel size, keeping aspect ratio")
    func downsamples() throws {
        let decoded = try #require(W2BrowseDecodedThumbnail.make(from: Self.png(width: 1200, height: 600), maxPixel: 88))
        #expect(decoded.pixelWidth == 88)
        #expect(decoded.pixelHeight == 44)
        // Never upscales a small source.
        let small = try #require(W2BrowseDecodedThumbnail.make(from: Self.png(width: 20, height: 10), maxPixel: 88))
        #expect(small.pixelWidth == 20)
        #expect(W2BrowseDecodedThumbnail.make(from: Data("not an image".utf8), maxPixel: 88) == nil)
    }

    @Test("keyed by id + pixel size; a hit doesn't read again")
    func cachesByKey() async {
        let cache = W2BrowseThumbnailCache(observeLock: false)
        let reads = Reads()
        let data = Self.png(width: 400, height: 400)
        let first = await cache.thumbnail(key: "a", maxPixel: 64) { reads.hit(); return data }
        #expect(first != nil)
        #expect(cache.cached(id: "a", maxPixel: 64) != nil)
        _ = await cache.thumbnail(key: "a", maxPixel: 64) { reads.hit(); return data }
        #expect(reads.count == 1)
        // A different size is its own entry.
        #expect(cache.cached(id: "a", maxPixel: 128) == nil)
        _ = await cache.thumbnail(key: "a", maxPixel: 128) { reads.hit(); return data }
        #expect(reads.count == 2)
        #expect(W2BrowseThumbnailCache.cacheKey(id: "a", maxPixel: 64) != W2BrowseThumbnailCache.cacheKey(id: "a", maxPixel: 128))
    }

    @Test("concurrent requests for one key share one read")
    func coalesces() async {
        let cache = W2BrowseThumbnailCache(observeLock: false)
        let reads = Reads()
        let data = Self.png(width: 300, height: 300)
        async let a = cache.thumbnail(key: "x", maxPixel: 50) { reads.hit(); Thread.sleep(forTimeInterval: 0.05); return data }
        async let b = cache.thumbnail(key: "x", maxPixel: 50) { reads.hit(); Thread.sleep(forTimeInterval: 0.05); return data }
        let (ia, ib) = await (a, b)
        #expect(ia != nil && ib != nil)
        #expect(reads.count == 1)
    }

    @Test("failures are remembered (no re-decoding a broken file every render)")
    func remembersFailures() async {
        let cache = W2BrowseThumbnailCache(observeLock: false)
        let reads = Reads()
        #expect(await cache.thumbnail(key: "bad", maxPixel: 40) { reads.hit(); return Data("nope".utf8) } == nil)
        #expect(cache.hasFailed(id: "bad", maxPixel: 40))
        #expect(await cache.thumbnail(key: "bad", maxPixel: 40) { reads.hit(); return Data("nope".utf8) } == nil)
        #expect(reads.count == 1)
    }

    @Test("purge (hidden lock) drops everything, including loads in flight")
    func purgeDropsInFlight() async {
        let cache = W2BrowseThumbnailCache(observeLock: false)
        let data = Self.png(width: 300, height: 300)
        _ = await cache.thumbnail(key: "kept", maxPixel: 40) { data }
        #expect(cache.cached(id: "kept", maxPixel: 40) != nil)

        // The load blocks until the purge happened, so it is in flight for sure.
        let started = TestFlag()
        let release = DispatchSemaphore(value: 0)
        let pending = Task { @MainActor in
            await cache.thumbnail(key: "slow", maxPixel: 40) { started.set(); release.wait(); return data }
        }
        #expect(await TestWait.until { started.value })
        cache.purge()
        release.signal()
        #expect(await pending.value == nil)
        #expect(cache.cached(id: "slow", maxPixel: 40) == nil)
        #expect(cache.cached(id: "kept", maxPixel: 40) == nil)
    }

    @Test("a locked hidden entry's thumbnail is not stored")
    func respectsAllowStore() async {
        let cache = W2BrowseThumbnailCache(observeLock: false)
        let data = Self.png(width: 100, height: 100)
        let image = await cache.thumbnail(key: "hidden", maxPixel: 40, allowStore: { false }) { data }
        #expect(image == nil)
        #expect(cache.cached(id: "hidden", maxPixel: 40) == nil)
    }
}

// MARK: - List / heatmap / palette perf

@Suite("W2 browse · render perf seams", .serialized)
struct W2BrowsePerfTests {
    final class SelectionBox { var value: SidebarItem? }

    @Test("one list body evaluates the library filter once")
    func displayedOncePerBody() {
        TestHost.prepare()
        let vm = JournalViewModel()
        let box = SelectionBox(); box.value = .all
        let view = EntryListView(vm: vm, selection: Binding(get: { box.value }, set: { box.value = $0 }))
        EntryListView.displayedEvaluations = 0
        _ = view.body
        #expect(EntryListView.displayedEvaluations == 1)
    }

    @Test("heatmap hover doesn't re-run the grid body")
    func heatmapHoverIsolated() async throws {
        TestHost.prepare()
        let focus = W2BrowseHeatmapFocus()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: HeatmapView(info: [:], focus: focus).frame(width: 900, height: 300))
        window.contentView?.layoutSubtreeIfNeeded()
        await TestHost.drain(window, rounds: 1, every: .milliseconds(15))
        let before = focus.gridBodyEvaluations
        #expect(before >= 1)

        let today = Calendar.current.startOfDay(for: Date())
        for offset in 0..<20 {
            focus.hover(Calendar.current.date(byAdding: .day, value: -offset, to: today)!, inside: true)
            await TestHost.drain(window, rounds: 1, every: .milliseconds(15))
        }
        focus.hovered = nil
        await TestHost.drain(window, rounds: 1, every: .milliseconds(15))
        #expect(focus.gridBodyEvaluations == before)
    }

    @Test("the memo rebuilds only when its key changes")
    func memo() {
        let memo = W2BrowseMemo<String, [Int]>()
        var builds = 0
        let a = memo.value(for: "q") { builds += 1; return [1, 2] }
        // Highlight moves: same key → cached results, no rebuild.
        for _ in 0..<10 { _ = memo.value(for: "q") { builds += 1; return [] } }
        #expect(a == [1, 2])
        #expect(builds == 1)
        #expect(memo.builds == 1)
        _ = memo.value(for: "qu") { builds += 1; return [3] }
        #expect(builds == 2)
        memo.reset()
        _ = memo.value(for: "qu") { builds += 1; return [3] }
        #expect(builds == 3)
    }
}

// MARK: - Calendar / Insights / Map copy

@Suite("W2 browse · calendar, insights, map")
struct W2BrowseSurfaceCopyTests {
    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 1
        return c
    }

    @Test("day inspector heading: weekday caption + a short one-line date")
    func dayHeading() {
        let date = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 12))!
        let h = W2BrowseDayHeading(date: date, calendar: Self.utc, locale: Locale(identifier: "en_US"))
        #expect(h.caption == "Sunday")
        #expect(h.title == "Nov 29, 2026")
        // The old single line was "Sunday, November 29, 2026" (wrapped mid-date).
        #expect(h.title.count < "Sunday, November 29, 2026".count)
    }

    @Test("mood series: weekly averages of daily averages, oldest first")
    func weeklyMood() {
        let cal = Self.utc
        func day(_ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: 9))! }
        // Week of Sun Nov 1: days 2 (avg 4) and 3 (avg 2) → 3. Week of Nov 8: day 10 (5) → 5.
        let weeks = W2BrowseMoodSeries.weekly([(day(10), 5), (day(2), 4), (day(3), 2)], calendar: cal)
        #expect(weeks.count == 2)
        #expect(weeks[0].start == cal.date(from: DateComponents(year: 2026, month: 11, day: 1))!)
        #expect(weeks[0].average == 3)
        #expect(weeks[0].days == 2)
        #expect(weeks[1].average == 5)
        #expect(W2BrowseMoodSeries.weekly([], calendar: cal).isEmpty)
    }

    @Test("mood series has a spoken summary for VoiceOver")
    func moodSummary() {
        let cal = Self.utc
        let d1 = cal.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 11, day: 16))!
        let weeks = W2BrowseMoodSeries.weekly([(d1, 3), (d2, 4.4)], calendar: cal)
        let label: (Int) -> String = { ["", "Awful", "Bad", "Okay", "Good", "Great"][$0] }
        #expect(W2BrowseMoodSeries.summary(weeks, label: label) == "Mood over time: weekly average from Okay to Good across 2 weeks.")
        #expect(W2BrowseMoodSeries.summary([], label: label) == "No mood check-ins in this period.")
    }

    @Test("words-written detail fits one tile line")
    func wordsDetailShort() {
        let s = UIInsightsCopy.wordsDetail(entryCount: 9, averagePerEntry: 16, locale: Locale(identifier: "en_US"))
        #expect(s == "9 entries · ~16 each")
        #expect(s.count <= 24)
    }

    @Test("map empty state explains how places get there")
    func mapEmpty() {
        #expect(W2BrowseMapCopy.emptyTitle == "Add a place to an entry to see it here")
        #expect(W2BrowseMapCopy.emptyMessage(namedOnly: 0).contains("Add context"))
        #expect(W2BrowseMapCopy.emptyMessage(namedOnly: 1).hasPrefix("1 entry names a place"))
        #expect(W2BrowseMapCopy.emptyMessage(namedOnly: 3).hasPrefix("3 entries name a place"))
    }
}

// MARK: - Sidebar type-select

@Suite("W2 browse · sidebar type-select")
struct W2BrowseTypeSelectTests {
    let titles = ["Today", "All Entries", "Favorites", "This Week", "Calendar", "Insights", "Map", "#travel", "Trash"]

    @Test("typing a prefix jumps to the first match")
    func prefix() {
        var t = W2BrowseTypeSelect()
        #expect(t.type("c", at: 0, titles: titles, current: 0) == 4)
        var u = W2BrowseTypeSelect()
        #expect(u.type("t", at: 0, titles: titles, current: nil) == 0)
        #expect(u.type("h", at: 0.2, titles: titles, current: 0) == 3) // "th" → This Week
    }

    @Test("repeating a letter cycles through matches")
    func cycles() {
        var t = W2BrowseTypeSelect()
        let a = t.type("t", at: 0, titles: titles, current: nil)!
        let b = t.type("t", at: 0.3, titles: titles, current: a)!
        let c = t.type("t", at: 0.6, titles: titles, current: b)!
        #expect([a, b, c] == [Int](arrayLiteral: 0, 3, 7))   // Today → This Week → #travel
        #expect(t.type("t", at: 0.9, titles: titles, current: c) == 8)  // → Trash
    }

    @Test("a pause restarts the prefix; tags match without '#'; case/diacritics folded")
    func resetAndFold() {
        var t = W2BrowseTypeSelect()
        #expect(t.type("m", at: 0, titles: titles, current: nil) == 6)
        #expect(t.type("I", at: 5, titles: titles, current: 6) == 5)
        var u = W2BrowseTypeSelect()
        #expect(u.type("tra", at: 0, titles: titles, current: nil) == 7)
        var v = W2BrowseTypeSelect()
        #expect(v.type("é", at: 0, titles: ["Écrire", "Map"], current: nil) == 0)
        #expect(v.type("z", at: 3, titles: titles, current: nil) == nil)
    }
}

// MARK: - Design tokens

@Suite("W2 browse · design tokens and contrast")
struct W2BrowseTokenTests {
    @Test("spacing and radius scales are strictly increasing, on a 2-pt grid")
    func scales() {
        for scale in [OmegaTheme.Spacing.all, OmegaTheme.Radius.all] {
            #expect(scale == scale.sorted())
            #expect(Set(scale).count == scale.count)
            #expect(scale.allSatisfy { $0.truncatingRemainder(dividingBy: 2) == 0 })
        }
        #expect(OmegaTheme.Spacing.s == 8)
        #expect(OmegaTheme.Radius.card == OmegaTheme.cardRadius)
    }

    @Test("icon buttons share one component: ActionButton labels never read a symbol id")
    func actionButtonLabel() {
        #expect(ActionButton.accessibilityLabel(tooltip: "Delete Forever", icon: "trash.slash") == "Delete Forever")
        #expect(ActionButton.accessibilityLabel(tooltip: "", icon: "paperclip") == "Paperclip")
        #expect(OmegaIconButton.Size.regular.side == OmegaTheme.Control.iconButton)
        #expect(OmegaIconButton.Size.large.side == OmegaTheme.Control.largeIconButton)
    }

    @Test("sidebar material: solid theme colour under Reduce Transparency / Increase Contrast")
    func sidebarMaterial() {
        #expect(W2BrowseSidebarBackground.tintOpacity(reduceTransparency: true, increasedContrast: false) == 1)
        #expect(W2BrowseSidebarBackground.tintOpacity(reduceTransparency: false, increasedContrast: true) == 1)
        #expect(W2BrowseSidebarBackground.tintOpacity(reduceTransparency: false, increasedContrast: false) < 1)
    }

    @Test("prominent buttons go opaque in an inactive window, only when prominent")
    func inactiveSolid() {
        #expect(W2BrowseProminentContrast.usesSolidFill(windowIsActive: false, isProminent: true))
        #expect(!W2BrowseProminentContrast.usesSolidFill(windowIsActive: true, isProminent: true))
        #expect(!W2BrowseProminentContrast.usesSolidFill(windowIsActive: false, isProminent: false))
    }

    @Test("every preset's prominent label keeps ≥ 4.5:1 on its opaque accent")
    func presetContrast() throws {
        for preset in ThemePresets.all {
            let accent = try #require(ThemeRGB(hex: preset.accent))
            #expect(W2BrowseProminentContrast.ratio(accent: accent) >= ContrastChecker.minimumBodyRatio,
                    "\(preset.name) accent \(preset.accent)")
        }
        // The bug: white label on the inactive grey glass (~#d4d4d4) on Paper.
        let paperAccent = try #require(ThemeRGB(hex: "#6b3fd6"))
        #expect(ContrastChecker.ratio(.white, try #require(ThemeRGB(hex: "#d4d4d4"))) < 2)
        #expect(W2BrowseProminentContrast.label(on: paperAccent) == ThemeRGB.white)
        #expect(W2BrowseProminentContrast.ratio(accent: paperAccent) >= 4.5)
    }
}

// MARK: - Plain search snippets

@Suite("W2 browse · plain search snippets")
struct W2BrowseSnippetTests {
    static func record(_ body: String, hidden: Bool = false) -> SearchQuery.Record {
        SearchQuery.Record(id: "e", title: "T", body: body, tags: [], moodName: "good", moodValue: 4,
                           createdAt: Date(timeIntervalSince1970: 0), isHidden: hidden)
    }

    @Test("snippets come from plain text: no task brackets, headings or stamps")
    func plain() throws {
        let body = "## Today\n- [ ] Call mom\n- [x] Water the plants\n\n<!-- stamp: loc=Lisbon;geo=38.7,-9.1 -->"
        let s = try #require(W2BrowseSnippet.forRecord(Self.record(body), terms: ["call"], hiddenLocked: false))
        #expect(!s.text.contains("[ ]"))
        #expect(!s.text.contains("[x]"))
        #expect(!s.text.contains("##"))
        #expect(!s.text.contains("stamp"))
        #expect(s.text.contains("○ Call mom"))
        let highlighted = (s.text as NSString).substring(with: try #require(s.highlights.first))
        #expect(highlighted.lowercased() == "call")
    }

    @Test("a term found only in Markdown syntax still gets a snippet (raw fallback)")
    func fallback() {
        let s = W2BrowseSnippet.forRecord(Self.record("- [x] done"), terms: ["[x]"], hiddenLocked: false)
        #expect(s?.text.contains("[x]") == true)
    }

    @Test("locked hidden entries never get a snippet")
    func masked() {
        #expect(W2BrowseSnippet.forRecord(Self.record("secret call", hidden: true), terms: ["call"], hiddenLocked: true) == nil)
        #expect(W2BrowseSnippet.forRecord(Self.record("secret call", hidden: true), terms: ["call"], hiddenLocked: false) != nil)
    }
}
