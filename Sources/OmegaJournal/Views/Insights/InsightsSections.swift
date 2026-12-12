import SwiftUI
import OmegaJournalCore

// MARK: - Insights page sections
//
// One struct per section, each taking only the slice of the snapshot it
// shows and compared with `.equatable()`, so a period switch re-runs just the
// sections whose values changed. Equality must cover every value a section
// displays; callbacks are left out of `==` and only ever act through the
// ViewModel / drill state, never on values captured when the section was
// last drawn (see `InsightsWorkspaceContent`).

/// Page title, subtitle and the period picker.
struct InsightsHeaderSection: View, Equatable {
    let period: AnalyticsPeriod
    let onSelect: (AnalyticsPeriod) -> Void

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.period == rhs.period }

    var body: some View {
        let _ = probe?.hit(.header)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 24) {
                headerCopy
                Spacer(minLength: 20)
                periodSelector
            }
            VStack(alignment: .leading, spacing: 14) {
                headerCopy
                periodSelector
            }
        }
    }

    private var headerCopy: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Insights")
                .font(OmegaTheme.font(.heading, .bold, design: .serif))
                .foregroundStyle(theme.titleTextColor)
            Text("A quieter way to notice your writing rhythm.")
                .font(OmegaTheme.font(.body))
                .foregroundStyle(theme.secondaryTextColor)
        }
    }

    private var periodSelector: some View {
        W2BrowseSegmentedControl(label: "Insight period", options: AnalyticsPeriod.allCases,
                                 selection: Binding(get: { period }, set: { onSelect($0) }), title: \.label)
    }
}

/// "Your 30 days in writing" sentence card.
struct InsightsSummarySection: View, Equatable {
    let periodLabel: String
    let entryCount: Int
    let writingDays: Int
    let wordCount: Int
    let averageMood: Mood?

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.periodLabel == rhs.periodLabel && lhs.entryCount == rhs.entryCount && lhs.writingDays == rhs.writingDays
            && lhs.wordCount == rhs.wordCount && lhs.averageMood == rhs.averageMood
    }

    var body: some View {
        let _ = probe?.hit(.summary)
        VStack(alignment: .leading, spacing: 8) {
            Text("Your \(periodLabel.lowercased()) in writing")
                .font(OmegaTheme.font(.meta, .medium, design: .serif))
                .foregroundStyle(theme.titleTextColor)
            Text(summaryBody)
                .font(OmegaTheme.font(.body))
                .foregroundStyle(theme.bodyTextColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(OmegaTheme.Spacing.lg)
        // Full width, so its edges line up with the metric grid below
        // (it used to hug its sentence and stop short of the grid's edge).
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
                .fill(theme.accentColor.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
                .strokeBorder(theme.accentColor.opacity(0.22), lineWidth: 1)
        )
    }

    var summaryBody: String {
        let entryWord = entryCount == 1 ? "entry" : "entries"
        let dayWord = writingDays == 1 ? "day" : "days"
        var sentence = "You wrote \(entryCount) \(entryWord) on \(writingDays) \(dayWord), adding \(wordCount.formatted()) words."
        if let mood = averageMood {
            sentence += " Your recorded check-ins centered around \(mood.face) \(mood.label.lowercased())."
        }
        return sentence
    }
}

/// Quiet note shown while a period has only a few writing days.
struct InsightsSparseNote: View, Equatable {
    let writingDays: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.writingDays == rhs.writingDays
    }

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        let _ = probe?.hit(.sparse)
        HStack(spacing: 10) {
            Image(systemName: "leaf")
                .foregroundStyle(theme.accentColor)
                .accessibilityHidden(true)
            Text(ReflectionEmptyCopy.sparseMessage(writingDays: writingDays))
                .font(OmegaTheme.font(.caption))
                .foregroundStyle(theme.secondaryTextColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OmegaTheme.Spacing.ml)
        .padding(.vertical, OmegaTheme.Spacing.ms)
        .ojPanel(fill: 0.32)
    }
}

/// Four tiles, one row on a normal window: how often, how much, how it
/// felt, and the standout day. (Entries-per-day and average length were
/// folded into details — they repeated the same numbers.)
struct InsightsHeroSection: View, Equatable {
    let writingDays: Int
    /// Calendar days the period spans up to today; nil for All time.
    let periodDayCount: Int?
    let wordCount: Int
    let entryCount: Int
    let averageWordsPerEntry: Int?
    let averageMood: Mood?
    let checkInCount: Int
    let bestDay: WordPoint?
    let columns: Int

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.writingDays == rhs.writingDays && lhs.periodDayCount == rhs.periodDayCount
            && lhs.wordCount == rhs.wordCount && lhs.entryCount == rhs.entryCount
            && lhs.averageWordsPerEntry == rhs.averageWordsPerEntry && lhs.averageMood == rhs.averageMood
            && lhs.checkInCount == rhs.checkInCount && lhs.bestDay == rhs.bestDay && lhs.columns == rhs.columns
    }

    var body: some View {
        let _ = probe?.hit(.hero)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12) {
            OmegaMetricTile(
                value: "\(writingDays)",
                label: writingDays == 1 ? "Writing day" : "Writing days",
                detail: UIInsightsCopy.writingDaysDetail(writingDays: writingDays, periodDays: periodDayCount),
                icon: "calendar.badge.checkmark",
                tint: theme.accentColor
            )
            OmegaMetricTile(
                value: wordCount.formatted(),
                label: "Words written",
                detail: UIInsightsCopy.wordsDetail(entryCount: entryCount, averagePerEntry: averageWordsPerEntry),
                icon: "text.word.spacing",
                tint: theme.insightsTints.volume
            )
            OmegaMetricTile(
                value: averageMood.map { "\($0.face) \($0.label)" } ?? "—",
                label: "Average mood",
                detail: UIInsightsCopy.moodDetail(checkIns: checkInCount),
                icon: "face.smiling",
                tint: theme.warningColor
            )
            OmegaMetricTile(
                value: bestDay.map { UIInsightsCopy.words($0.words) } ?? "—",
                label: "Best day",
                detail: bestDay.map { $0.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
                    ?? "Not yet in this period",
                icon: "star",
                tint: theme.insightsTints.highlight
            )
        }
    }

    /// Calendar days from `start` through `today`, at least 1; nil for All time.
    static func periodDayCount(start: Date?, today: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let start else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start),
                                           to: calendar.startOfDay(for: today)).day ?? 0
        return max(1, days + 1)
    }
}

struct InsightsWritingSection: View, Equatable {
    let points: [WordPoint]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points
    }
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        let _ = probe?.hit(.writing)
        InsightSection(title: "Words per day", subtitle: "How much you wrote each day in this period") {
            WritingVolumeChart(points: points)
        }
    }
}

struct InsightsMoodSection: View, Equatable {
    let points: [MoodPoint]
    /// Reads the CURRENT snapshot (entry titles can change without the points).
    let hoverTitle: (MoodPoint) -> String
    let onOpenDay: (MoodPoint) -> Void
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.points == rhs.points }

    var body: some View {
        let _ = probe?.hit(.mood)
        InsightSection(title: "Mood over time", subtitle: "Weekly average with each day's check-ins · hover for the entries, click to open the day") {
            MoodCheckInChart(points: points, hoverTitleProvider: hoverTitle, onOpenDay: onOpenDay)
        }
    }
}

struct InsightsPatternsSection: View, Equatable {
    let mostProductiveDay: String
    let mostProductiveHour: String
    let streak: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mostProductiveDay == rhs.mostProductiveDay && lhs.mostProductiveHour == rhs.mostProductiveHour
            && lhs.streak == rhs.streak
    }

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        let _ = probe?.hit(.patterns)
        InsightSection(title: "Patterns", subtitle: "Small observations, not a score") {
            VStack(alignment: .leading, spacing: 10) {
                PatternRow(icon: "calendar", title: "Most active day", value: mostProductiveDay, tint: theme.accentColor)
                PatternRow(icon: "clock", title: "Usual writing time", value: mostProductiveHour, tint: theme.insightsTints.volume)
                PatternRow(icon: "flame", title: "Current streak", value: UIInsightsCopy.streak(streak), tint: theme.warningColor)
            }
        }
    }
}

struct InsightsActivitySection: View, Equatable {
    let info: [Date: JournalViewModel.DayInfo]
    let habitCompletion: [Date: Double]
    let periodStart: Date?
    /// A stable action: it resolves the day through the current snapshot.
    let onOpenDate: (Date) -> Void
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.info == rhs.info && lhs.habitCompletion == rhs.habitCompletion && lhs.periodStart == rhs.periodStart
    }

    var body: some View {
        let _ = probe?.hit(.activity)
        InsightSection(title: "Writing activity", subtitle: "Hover for a day's story · click to open its entries") {
            HeatmapView(info: info, habitCompletion: habitCompletion, periodStart: periodStart, onOpenDate: onOpenDate)
        }
    }
}

struct InsightsDistributionSection: View, Equatable {
    let distribution: [MoodCount]
    let averageMood: Mood?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.distribution == rhs.distribution && lhs.averageMood == rhs.averageMood
    }
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        let _ = probe?.hit(.distribution)
        InsightSection(title: "Mood mix", subtitle: "How often each mood appears") {
            MoodDistributionRow(data: distribution, averageMood: averageMood)
        }
    }
}

struct InsightsRhythmSection: View, Equatable {
    let counts: [WeekdayCount]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.counts == rhs.counts
    }
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        let _ = probe?.hit(.rhythm)
        InsightSection(title: "Entries by weekday", subtitle: "Which days you write most") {
            WeekdayRhythmChart(data: counts)
        }
    }
}

struct InsightsRecentSection: View, Equatable {
    let recent: [JournalEntry]
    let onOpen: (JournalEntry) -> Void
    @Environment(\.insightsRenderProbe) private var probe

    /// Compares what the rows show (title, mood, date, privacy, and the edit
    /// time that tracks the word count), not whole entry bodies.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.recent.count == rhs.recent.count && zip(lhs.recent, rhs.recent).allSatisfy { a, b in
            a.id == b.id && a.updatedAt == b.updatedAt && a.title == b.title && a.mood == b.mood
                && a.createdAt == b.createdAt && a.isHidden == b.isHidden
        }
    }

    var body: some View {
        let _ = probe?.hit(.recent)
        InsightSection(title: "Recent writing", subtitle: "Click a row to open the entry right here") {
            if recent.isEmpty {
                chartEmptyState("Nothing written in this period yet.", icon: "book.closed")
            } else {
                VStack(spacing: 8) {
                    ForEach(recent, id: \.id) { entry in
                        InsightsEntryRow(entry: entry, onOpen: { onOpen(entry) })
                    }
                }
            }
        }
    }
}

/// One state per reason — empty journal, quiet period, or only private
/// entries — each with the action that actually changes it.
struct InsightsEmptySection: View, Equatable {
    let copy: ReflectionEmptyCopy
    let isAuthenticated: Bool
    let onAction: (ReflectionEmptyCopy.Action) -> Void

    private let theme = ThemeManager.shared
    @Environment(\.insightsRenderProbe) private var probe

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.copy == rhs.copy && lhs.isAuthenticated == rhs.isAuthenticated
    }

    var body: some View {
        let _ = probe?.hit(.empty)
        VStack(spacing: 12) {
            Image(systemName: copy.icon)
                .font(OmegaTheme.font(.display, .light))
                .foregroundStyle(theme.accentColor.opacity(0.7))
                .accessibilityHidden(true)
            Text(copy.title)
                .font(OmegaTheme.font(.heading, .semibold, design: .serif))
                .foregroundStyle(theme.titleTextColor)
            Text(copy.message)
                .font(OmegaTheme.font(.caption))
                .foregroundStyle(theme.secondaryTextColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: OmegaTheme.scaled(420))
            HStack(spacing: 10) {
                ForEach(copy.actions, id: \.self) { action in
                    actionButton(action, primary: action == copy.actions.first)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, OmegaTheme.Spacing.xxxl)
        .ojPanel(fill: 0.42)
        .accessibilityElement(children: .contain)
    }

    private func actionButton(_ action: ReflectionEmptyCopy.Action, primary: Bool) -> some View {
        Button { onAction(action) } label: {
            Label(action.title(isAuthenticated: isAuthenticated), systemImage: action.icon)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundStyle(primary ? theme.onAccentColor : theme.accentColor)
                .padding(.horizontal, OmegaTheme.Spacing.ml)
                .padding(.vertical, OmegaTheme.Spacing.s)
                .background(Capsule().fill(primary ? theme.accentColor : theme.accentColor.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}
