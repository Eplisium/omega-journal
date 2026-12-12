import SwiftUI
import Charts
import OmegaJournalCore

// MARK: - Phase 3 Insights sections (embedded by InsightsWorkspaceView)

/// Correlations, weekday mood, themes, habits and streak history for the
/// scoped entries. Every value comes from a cached `SmartInsightsSnapshot`
/// (see `JournalViewModel.smartInsightsSnapshot(for:store:)`); each card is
/// its own Equatable struct, so only cards whose values changed re-run.
struct SmartInsightsSections: View {
    var vm: JournalViewModel
    let entries: [JournalEntry]
    let smart: SmartInsightsSnapshot
    /// Identity of the included entries' content (ids + edit times). Themes
    /// are re-derived whenever it changes — keying on the entry COUNT kept
    /// stale keywords/tone after edits or same-size scope changes.
    let contentFingerprint: Int
    /// Whether the all-time scope has entries to review.
    let hasYearReview: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SmartWeekdayMoodCard(rows: smart.weekdayMood, symbols: smart.weekdaySymbols).equatable()
            SmartCorrelationCard(rows: smart.correlations, sleepSplit: smart.sleepSplit).equatable()
            SmartTagMoodCard(tags: smart.tagMood).equatable()
            SmartThemesCard(vm: vm, entries: entries, contentFingerprint: contentFingerprint).equatable()
            if !smart.habits.isEmpty { SmartHabitsCard(rows: smart.habits).equatable() }
            SmartStreakHistoryCard(runs: smart.streakRuns).equatable()
            SmartYearReviewCard(vm: vm, enabled: hasYearReview).equatable()
        }
    }
}

/// Shared card chrome for the smart sections.
private func smartSection<C: View>(_ title: String, _ subtitle: String, @ViewBuilder _ content: () -> C) -> some View {
    let body = content()
    return OmegaCard(padding: 20) {
        VStack(alignment: .leading, spacing: 14) {
            OmegaSectionHeader(title: title, subtitle: subtitle)
            body
        }
    }
}

// MARK: Weekday

struct SmartWeekdayMoodCard: View, Equatable {
    let rows: [WeekdayMood]
    let symbols: [String]
    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rows == rhs.rows && lhs.symbols == rhs.symbols }

    var body: some View {
        let _ = probe?.hit(.smartWeekday)
        smartSection("Mood by weekday", "Average mood for each day of the week") {
            if rows.allSatisfy({ $0.averageMood == nil }) {
                chartEmptyState("Not enough entries yet.", icon: "calendar")
            } else {
                Chart(rows, id: \.weekday) { d in
                    if let avg = d.averageMood {
                        BarMark(x: .value("Day", symbols[d.weekday - 1]), y: .value("Mood", avg))
                            .foregroundStyle(theme.accentColor.gradient)
                            .cornerRadius(4)
                            .annotation(position: .top) {
                                Text(String(format: "%.1f", avg)).font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                            }
                    }
                }
                .chartYScale(domain: 1...5)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [1, 3, 5]) { value in
                        AxisGridLine().foregroundStyle(theme.secondaryTextColor.opacity(0.08))
                        AxisValueLabel {
                            Text(UIMoodGlyph.face(forLevel: value.as(Int.self) ?? 3)).font(OmegaTheme.font(.meta))
                        }
                    }
                }
                .frame(height: OmegaTheme.scaled(150))
                .accessibilityLabel("Average mood for each weekday")
            }
        }
    }
}

// MARK: Correlations

struct SmartCorrelationCard: View, Equatable {
    let rows: [CheckinCorrelationRow]
    let sleepSplit: MoodSplit?
    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rows == rhs.rows && lhs.sleepSplit == rhs.sleepSplit }

    var body: some View {
        let _ = probe?.hit(.smartCorrelations)
        smartSection("Mood and your check-ins", "How sleep, energy, stress and your own metrics line up with mood") {
            if rows.isEmpty {
                Text("Log a few daily check-ins alongside your entries and patterns will appear here (at least \(CheckinStats.minimumPairs) days).")
                    .font(OmegaTheme.captionFont).foregroundStyle(theme.secondaryTextColor)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            OmegaChip(title: UIInsightsCopy.correlationChip(strength: row.result.strength.rawValue),
                                      tone: row.result.strength == .none ? .neutral : (row.result.r >= 0 ? .success : .warning))
                            Text(row.result.sentence(metric: row.name))
                                .font(OmegaTheme.captionFont).foregroundStyle(theme.titleTextColor)
                                .omegaTooltip(String(format: "Correlation r = %+.2f over %d days", row.result.r, row.result.n))
                        }
                    }
                    if let sleep = sleepSentence {
                        Text(sleep).font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                    }
                }
            }
        }
    }

    private var sleepSentence: String? {
        guard let split = sleepSplit, let hi = split.highAverage, let lo = split.lowAverage else { return nil }
        return String(format: "With 7+ hours of sleep your mood averages %.1f (%d days) vs %.1f otherwise (%d days).", hi, split.highDays, lo, split.lowDays)
    }
}

// MARK: Tags

struct SmartTagMoodCard: View, Equatable {
    let tags: [TagMood]
    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.tags == rhs.tags }

    var body: some View {
        let _ = probe?.hit(.smartTags)
        smartSection("Tags and mood", "Topics that tend to lift or weigh on your mood") {
            if tags.isEmpty {
                Text("Tags used on at least 3 entries show up here.").font(OmegaTheme.captionFont).foregroundStyle(theme.secondaryTextColor)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(tags, id: \.tag) { t in
                        OmegaChip(title: "#\(t.tag)  \(t.delta >= 0 ? "+" : "")\(String(format: "%.1f", t.delta))",
                                  tone: t.delta >= 0 ? .success : .warning)
                            .accessibilityLabel("Tag \(t.tag): mood \(t.delta >= 0 ? "above" : "below") average by \(String(format: "%.1f", abs(t.delta)))")
                    }
                }
            }
        }
    }
}

// MARK: Themes

/// Keywords + tone, computed off the main actor and cached per content
/// fingerprint and lock state (`InsightsThemeCache`).
struct SmartThemesCard: View, Equatable {
    var vm: JournalViewModel
    let entries: [JournalEntry]
    let contentFingerprint: Int
    private let theme = ThemeManager.shared
    @State private var themes = ThemeSnapshot()
    /// False until the first theme pass for this view has answered.
    @State private var themesReady = false
    @Environment(\.insightsRenderProbe) private var probe

    /// The fingerprint identifies the entries (ids + edit times).
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.contentFingerprint == rhs.contentFingerprint }

    var body: some View {
        let _ = probe?.hit(.smartThemes)
        smartSection("Themes & tone", "Found on this Mac with Apple's NaturalLanguage — nothing leaves your device") {
            if themes.keywords.isEmpty {
                // Not "write more" while the first pass is still reading.
                Text(themesReady ? "Write a little more and recurring themes will appear." : "Reading your entries for themes…")
                    .font(OmegaTheme.captionFont).foregroundStyle(theme.secondaryTextColor)
            } else {
                let maxCount = Double(themes.keywords.first?.count ?? 1)
                FlowLayout(spacing: 8) {
                    ForEach(themes.keywords, id: \.word) { k in
                        let weight = Double(k.count) / maxCount
                        Text(k.word)
                            .font(OmegaTheme.font(weight > 0.66 ? .heading : (weight > 0.33 ? .bodyLarge : .body), weight > 0.5 ? .semibold : .regular, design: .serif))
                            .foregroundStyle(theme.accentColor.opacity(0.55 + 0.45 * weight))
                            .padding(.horizontal, OmegaTheme.Spacing.xs)
                            .accessibilityLabel("\(k.word), \(k.count) mentions")
                    }
                }
                if let s = themes.averageSentiment {
                    Text("Overall tone of your writing: \(toneWord(s)) · \(themes.positiveDays) upbeat and \(themes.negativeDays) heavier entries out of \(themes.analyzedEntries).")
                        .font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                }
            }
        }
        .task(id: contentFingerprint) { await loadThemes() }
    }

    /// Themes for the current entries: from the cache when this exact set was
    /// read before, otherwise computed off the main actor. While that runs the
    /// previous themes stay on screen; a cancelled run (the entries changed
    /// again) leaves them for the newer run to replace.
    private func loadThemes() async {
        let key = vm.themeCacheKey(fingerprint: contentFingerprint)
        if let cached = vm.insightsThemeCache.value(for: key) {
            themes = cached
            themesReady = true
            return
        }
        guard let fresh = await ThemeSnapshot.compute(texts: vm.themeTexts(for: entries)) else { return }
        vm.insightsThemeCache.store(fresh, for: key)
        themes = fresh
        themesReady = true
    }

    private func toneWord(_ s: Double) -> String {
        switch TextInsights.band(s) { case .positive: "mostly positive"; case .negative: "mostly heavy"; case .neutral: "balanced" }
    }
}

// MARK: Habits

struct SmartHabitsCard: View, Equatable {
    let rows: [HabitInsightRow]
    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rows == rhs.rows }

    var body: some View {
        let _ = probe?.hit(.smartHabits)
        smartSection("Habits", "Streaks, 30-day consistency and mood on the days you do them") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows) { r in
                    HStack(spacing: 12) {
                        Text(r.name).font(OmegaTheme.bodyFont).foregroundStyle(theme.titleTextColor).frame(width: OmegaTheme.scaled(120), alignment: .leading)
                        ProgressView(value: r.rate30).tint(theme.accentColor).frame(width: OmegaTheme.scaled(120))
                        Text("\(Int((r.rate30 * 100).rounded()))%").font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                        Text(r.streak > 0 ? "🔥 \(r.streak)" : "—").font(OmegaTheme.metaFont)
                        if let d = r.moodDone, let n = r.moodNotDone {
                            Text(String(format: "mood %.1f vs %.1f", d, n)).font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Streak history

struct SmartStreakHistoryCard: View, Equatable {
    let runs: [StreakRun]
    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.runs == rhs.runs }

    var body: some View {
        let _ = probe?.hit(.smartStreaks)
        smartSection("Streak history", "Your longest runs of consecutive writing days") {
            if runs.isEmpty {
                Text("Write on two days in a row to start your first streak.").font(OmegaTheme.captionFont).foregroundStyle(theme.secondaryTextColor)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                        HStack {
                            Image(systemName: "flame.fill").foregroundStyle(theme.warningColor).accessibilityHidden(true)
                            Text("\(run.length) \(run.length == 1 ? "day" : "days")")
                                .font(OmegaTheme.font(.body, .semibold)).foregroundStyle(theme.titleTextColor)
                            Text("\(run.start.formatted(.dateTime.month(.abbreviated).day().year())) – \(run.end.formatted(.dateTime.month(.abbreviated).day().year()))")
                                .font(OmegaTheme.metaFont).foregroundStyle(theme.secondaryTextColor)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Year in review

struct SmartYearReviewCard: View, Equatable {
    var vm: JournalViewModel
    let enabled: Bool
    @State private var showYearReview = false
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.enabled == rhs.enabled }

    var body: some View {
        let _ = probe?.hit(.smartYearReview)
        OmegaCard {
            OmegaSectionHeader(title: "Year in review", subtitle: "A one-page look back you can export as PDF", systemImage: "sparkles.rectangle.stack") {
                Button("Open") { showYearReview = true }.disabled(!enabled)
            }
        }
        .sheet(isPresented: $showYearReview) { YearReviewView(vm: vm) }
    }
}
