import AppKit
import Foundation
import SwiftUI
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Insights renders from memoised snapshots and per-section Equatable views:
/// a period switch re-runs only the sections whose values changed, a resize
/// inside a layout bucket re-runs none, and a result derived while unlocked
/// never answers for the locked scope.
@Suite("Insights rendering and memoisation", .serialized)
@MainActor
struct InsightsRenderingTests {
    private static func entry(_ title: String, daysAgo: Int, mood: Mood = .good, hidden: Bool = false,
                              tags: [String] = []) -> JournalEntry {
        var e = JournalEntry.new()
        e.title = title
        e.body = "Insights render fixture words for \(title)"
        e.mood = mood
        e.tags = tags
        e.isHidden = hidden
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Calendar.current.startOfDay(for: Date()))!
        e.createdAt = day.addingTimeInterval(10 * 3600)
        e.updatedAt = e.createdAt
        return e
    }

    /// Six writing days inside the last week (populated in 7 AND 30 days),
    /// plus one private entry.
    private static var fixture: [JournalEntry] {
        (0..<6).map { entry("IR \($0)", daysAgo: $0, mood: $0.isMultiple(of: 2) ? .good : .great, tags: ["ir"]) }
            + [entry("IR private", daysAgo: 1, mood: .awful, hidden: true)]
    }

    /// A VM over a throwaway database; entries are assigned in memory.
    private func makeVM(unlocked: Bool = false) -> (JournalViewModel, URL) {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("omega-insights-render-\(UUID().uuidString)", isDirectory: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("a", isDirectory: true).path)
        let vm = JournalViewModel(database: db)
        vm.saveDebounce?.cancel()
        vm.sessionUnlockedOverride = unlocked
        vm.entries = Self.fixture.sorted { $0.createdAt > $1.createdAt }
        return (vm, root)
    }

    // MARK: Memo

    @Test("the snapshot is rebuilt only when period, scope or journal change")
    func snapshotMemo() {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        vm.analyticsPeriod = .thirtyDays
        let first = vm.insightsSnapshot()
        let misses = vm.insightsThemeCache.snapshots.misses
        // Unrelated reads / repeated renders: served from the memo.
        _ = vm.insightsSnapshot()
        #expect(vm.insightsSnapshot().contentFingerprint == first.contentFingerprint)
        #expect(vm.insightsThemeCache.snapshots.misses == misses)
        #expect(vm.latestInsightsSnapshot?.period == .thirtyDays)

        // A period switch builds once; switching back reuses the earlier one.
        vm.analyticsPeriod = .sevenDays
        #expect(vm.insightsSnapshot().period == .sevenDays)
        #expect(vm.insightsThemeCache.snapshots.misses == misses + 1)
        vm.analyticsPeriod = .thirtyDays
        _ = vm.insightsSnapshot()
        #expect(vm.insightsThemeCache.snapshots.misses == misses + 1)
        #expect(vm.latestInsightsSnapshot?.period == .thirtyDays)

        // Editing an entry's title (hover text) invalidates it.
        var edited = vm.entries[0]
        edited.title = "IR renamed"
        vm.entries[0] = edited
        let after = vm.insightsSnapshot()
        #expect(vm.insightsThemeCache.snapshots.misses == misses + 2)
        #expect(after.recent.contains { $0.title == "IR renamed" })
    }

    @Test("a snapshot derived while unlocked never answers the locked scope")
    func lockNeverReusesUnlocked() {
        let (vm, root) = makeVM(unlocked: true)
        defer { try? FileManager.default.removeItem(at: root) }
        vm.analyticsPeriod = .thirtyDays
        vm.analyticsVisibility = .includePrivate
        let unlocked = vm.insightsSnapshot()
        #expect(unlocked.entries.contains { $0.isHidden })
        _ = vm.smartInsightsSnapshot(for: unlocked, store: CheckinStore.shared)
        let smartMisses = vm.insightsThemeCache.smart.misses

        // Lock: the stored preference still says includePrivate.
        vm.sessionUnlockedOverride = false
        let locked = vm.insightsSnapshot()
        #expect(locked.visibility == .visibleOnly)
        #expect(!locked.entries.contains { $0.isHidden })
        #expect(!locked.recent.contains { $0.isHidden })
        #expect(!locked.activity.values.contains { $0.titles.contains("IR private") })
        #expect(locked.contentFingerprint != unlocked.contentFingerprint)
        #expect(vm.latestInsightsSnapshot.map { !$0.entries.contains { $0.isHidden } } == true)
        _ = vm.smartInsightsSnapshot(for: locked, store: CheckinStore.shared)
        #expect(vm.insightsThemeCache.smart.misses == smartMisses + 1)

        // Keys differ on the lock state even for identical content.
        let lockedKey = vm.insightsSnapshotKey()
        vm.sessionUnlockedOverride = true
        let unlockedKey = vm.insightsSnapshotKey()
        #expect(lockedKey != unlockedKey)
        #expect(lockedKey.privateLocked && !unlockedKey.privateLocked)
    }

    @Test("the heatmap habit overlay is memoised on the check-in fingerprint")
    func habitOverlayMemo() {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CheckinStore.shared
        let a = vm.insightsHabitCompletion(store: store)
        let misses = vm.insightsThemeCache.habitCompletion.misses
        #expect(vm.insightsHabitCompletion(store: store) == a)
        #expect(vm.insightsThemeCache.habitCompletion.misses == misses)
    }

    @Test("layout buckets: small resizes keep the bucket, real changes move it")
    func layoutBuckets() {
        let base = InsightsLayout(size: CGSize(width: 1_000, height: 800), scale: { $0 })
        #expect(base == InsightsLayout(size: CGSize(width: 1_015, height: 812), scale: { $0 }))
        #expect(base.moodBesidePatterns)
        let narrow = InsightsLayout(size: CGSize(width: 600, height: 800), scale: { $0 })
        #expect(!narrow.moodBesidePatterns)
        #expect(narrow.heroColumns < base.heroColumns)
        #expect(!InsightsLayout.unmeasured.moodBesidePatterns)
        // Sheet caps keep their floors.
        #expect(InsightsLayout.unmeasured.entrySheetMaxSize == CGSize(width: 760, height: 560))
        #expect(InsightsLayout.unmeasured.daySheetMaxSize == CGSize(width: 420, height: 420))
    }

    // MARK: Rendering

    private static func settle(_ window: NSWindow, rounds: Int = 3) async throws {
        for _ in 0..<rounds {
            try await Task.sleep(nanoseconds: 20_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    private func host(_ vm: JournalViewModel, probe: InsightsRenderProbe, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: InsightsWorkspaceView(vm: vm)
            .environment(\.insightsRenderProbe, probe))
        window.setContentSize(NSSize(width: width, height: 900))
        return window
    }

    /// Waits for the off-main theme pass, so its @State update can't land in
    /// the middle of a measurement.
    private func waitForThemes(_ vm: JournalViewModel, _ window: NSWindow) async throws {
        for _ in 0..<150 {
            if let snap = vm.latestInsightsSnapshot,
               vm.insightsThemeCache.value(for: vm.themeCacheKey(fingerprint: snap.contentFingerprint)) != nil { break }
            try await Self.settle(window, rounds: 1)
        }
        try await Self.settle(window)
    }

    @Test("a period switch re-runs only the sections whose values changed")
    func periodSwitchIsNarrow() async throws {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        vm.analyticsPeriod = .thirtyDays
        let probe = InsightsRenderProbe()
        let window = host(vm, probe: probe, width: 1_100)
        defer { window.close() }
        try await Self.settle(window)
        try await waitForThemes(vm, window)
        for section: InsightsRenderProbe.Section in [.header, .summary, .hero, .distribution, .recent, .smartWeekday] {
            #expect(probe.count(section) >= 1, "\(section) never rendered")
        }

        let before = probe.snapshot()
        vm.analyticsPeriod = .sevenDays
        try await Self.settle(window)
        let changed = probe.changed(since: before)
        // Every entry is inside the last week: the period label, its day count
        // and the per-day series change; the mood mix, patterns, recent rows
        // and every smart card (same entries, same fingerprint) do not.
        #expect(changed.contains(.header))
        #expect(changed.contains(.summary))
        for section: InsightsRenderProbe.Section in [
            .distribution, .patterns, .rhythm, .recent, .smartWeekday, .smartCorrelations,
            .smartTags, .smartThemes, .smartStreaks, .smartYearReview, .empty, .sparse,
        ] {
            #expect(!changed.contains(section), "\(section) re-ran on a period switch")
        }
    }

    @Test("a resize inside a layout bucket re-runs no section; leaving it re-runs the layout ones")
    func resizeWithinBucket() async throws {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        vm.analyticsPeriod = .thirtyDays
        let probe = InsightsRenderProbe()
        let window = host(vm, probe: probe, width: 1_000)
        defer { window.close() }
        try await Self.settle(window)
        try await waitForThemes(vm, window)

        let before = probe.snapshot()
        for width in [1_004, 1_011, 1_017, 1_009] {
            window.setContentSize(NSSize(width: CGFloat(width), height: 900))
            try await Self.settle(window, rounds: 1)
        }
        try await Self.settle(window)
        #expect(probe.changed(since: before).isEmpty, "re-ran: \(probe.changed(since: before))")

        let wide = probe.snapshot()
        window.setContentSize(NSSize(width: 560, height: 900))
        try await Self.settle(window)
        #expect(probe.changed(since: wide).contains(.hero))
    }
}
