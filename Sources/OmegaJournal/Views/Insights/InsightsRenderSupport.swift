import SwiftUI
import OmegaJournalCore

// MARK: - Insights render measurement seam
//
// Step 0 of narrowing what an Insights period switch invalidates: every
// section struct reports each `body` evaluation to an optional probe from the
// environment. Production never installs one (the default is nil, so a hit
// costs one optional check). Tests host the workspace with a probe and assert
// which sections re-ran after a period switch or a resize.

/// Counts `body` evaluations per Insights section. Thread-safe and NOT
/// observed, so counting from `body` never schedules another render.
nonisolated final class InsightsRenderProbe: @unchecked Sendable {
    enum Section: String, CaseIterable, Sendable {
        case header, scope, summary, sparse, hero, writing, mood, patterns, activity, distribution, rhythm
        case recent, empty
        case smartWeekday, smartCorrelations, smartTags, smartThemes, smartHabits, smartStreaks, smartYearReview
    }

    private let lock = NSLock()
    private var counts: [Section: Int] = [:]

    init() {}

    func hit(_ section: Section) {
        lock.lock(); defer { lock.unlock() }
        counts[section, default: 0] += 1
    }

    func count(_ section: Section) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[section] ?? 0
    }

    /// Current counts, for diffing before/after an action.
    func snapshot() -> [Section: Int] {
        lock.lock(); defer { lock.unlock() }
        return counts
    }

    /// Sections whose count changed since `before`.
    func changed(since before: [Section: Int]) -> Set<Section> {
        let now = snapshot()
        return Set(Section.allCases.filter { (now[$0] ?? 0) != (before[$0] ?? 0) })
    }
}

private nonisolated struct InsightsRenderProbeKey: EnvironmentKey {
    static let defaultValue: InsightsRenderProbe? = nil
}

extension EnvironmentValues {
    /// Test seam: when set, Insights sections count their `body` evaluations.
    nonisolated var insightsRenderProbe: InsightsRenderProbe? {
        get { self[InsightsRenderProbeKey.self] }
        set { self[InsightsRenderProbeKey.self] = newValue }
    }
}

// MARK: - Layout buckets

/// The few layout decisions Insights makes from its width, quantised so a
/// resize only invalidates the page when one of them actually changes
/// (replaces a root GeometryReader that rewrote `@State` on every pixel and
/// a ViewThatFits that laid the mood chart out twice).
struct InsightsLayout: Equatable {
    /// Hero metric columns (see `UIInsightsHeroLayout`).
    let heroColumns: Int
    /// Mood chart and Patterns side by side (true) or stacked.
    let moodBesidePatterns: Bool
    /// Window size rounded down to `sheetStep`, for the drill-through sheets'
    /// caps (zero until measured).
    let sheetBasis: CGSize

    /// Rounding step for `sheetBasis`, in points.
    static let sheetStep: CGFloat = 40
    /// Content column cap (matches the workspace's `maxWidth`).
    static let contentMaxWidth: CGFloat = 1_200
    /// Patterns column width at the default text size.
    static let patternsWidth: CGFloat = 300
    /// Narrowest mood chart worth showing beside Patterns.
    static let minimumMoodWidth: CGFloat = 380
    /// Gap between the mood chart and Patterns.
    static let moodSpacing: CGFloat = 18

    static let unmeasured = InsightsLayout(size: .zero, scale: { $0 })

    init(size: CGSize, scale: (CGFloat) -> CGFloat) {
        let measured = size.width > 0
            ? min(size.width, Self.contentMaxWidth) - 2 * OmegaTheme.Spacing.xxl : 0
        heroColumns = UIInsightsHeroLayout.columns(forWidth: Double(measured), minimumTileWidth: Double(scale(180)))
        // Before the first measurement keep the stacked layout (the old
        // ViewThatFits fell back to it too when nothing fit).
        moodBesidePatterns = measured >= scale(Self.patternsWidth) + Self.moodSpacing + scale(Self.minimumMoodWidth)
        sheetBasis = CGSize(width: (size.width / Self.sheetStep).rounded(.down) * Self.sheetStep,
                            height: (size.height / Self.sheetStep).rounded(.down) * Self.sheetStep)
    }

    /// Reader/editor sheet caps: always fits the workspace; floors match the
    /// sheet's own minimum size.
    var entrySheetMaxSize: CGSize {
        CGSize(width: max(760, sheetBasis.width * 0.94), height: max(560, sheetBasis.height * 0.92))
    }

    var daySheetMaxSize: CGSize {
        CGSize(width: min(520, max(420, sheetBasis.width * 0.5)), height: max(420, sheetBasis.height * 0.72))
    }
}

// MARK: - Equatable chart inputs

// The chart point types live in Data/Mood.swift (data track). Equality is
// spelled out here (a synthesized conformance can't be declared from another
// file) so the section structs can compare their inputs and skip redraws.
// They are already implicitly Sendable (internal structs of Sendable fields).

extension MoodPoint: Equatable {
    static func == (lhs: MoodPoint, rhs: MoodPoint) -> Bool { lhs.date == rhs.date && lhs.avg == rhs.avg }
}

extension MoodCount: Equatable {
    static func == (lhs: MoodCount, rhs: MoodCount) -> Bool { lhs.mood == rhs.mood && lhs.count == rhs.count }
}

extension WordPoint: Equatable {
    static func == (lhs: WordPoint, rhs: WordPoint) -> Bool { lhs.date == rhs.date && lhs.words == rhs.words }
}

extension WeekdayCount: Equatable {
    static func == (lhs: WeekdayCount, rhs: WeekdayCount) -> Bool {
        lhs.weekday == rhs.weekday && lhs.symbol == rhs.symbol && lhs.count == rhs.count
    }
}
