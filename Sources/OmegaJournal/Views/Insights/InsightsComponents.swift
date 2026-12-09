import SwiftUI
import Charts
import OmegaJournalCore

// MARK: - Private supporting views

struct InsightSection<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content
    private let theme = ThemeManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(OmegaTheme.font(.heading, .semibold, design: .serif))
                    .foregroundColor(theme.titleTextColor)
                Text(subtitle)
                    .font(OmegaTheme.font(.caption))
                    .foregroundColor(theme.secondaryTextColor)
            }
            content
        }
        .padding(OmegaTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous).fill(theme.cardColor.opacity(0.44)))
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
                .strokeBorder(theme.colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }
}

struct ReflectionMetric: View {
    /// Shared tile height (base points): value + label + one detail line.
    static let minHeight: CGFloat = 78

    let value: String
    let label: String
    let detail: String
    let icon: String
    let tint: Color
    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.heading, .medium))
                .foregroundColor(tint)
                .frame(width: OmegaTheme.scaled(33), height: OmegaTheme.scaled(33))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous).fill(tint.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(OmegaTheme.font(.heading, .bold, design: .rounded))
                    .foregroundColor(theme.titleTextColor)
                    .lineLimit(1)
                Text(label)
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundColor(theme.bodyTextColor)
                    .lineLimit(1)
                // One line on every tile, so the row of four keeps one height
                // (a 2-line detail made "Words written" taller than its peers).
                Text(detail)
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .omegaTooltip(detail)
            }
            Spacer(minLength: 0)
        }
        .padding(OmegaTheme.Spacing.ml)
        .frame(maxWidth: .infinity, minHeight: OmegaTheme.scaled(Self.minHeight), alignment: .leading)
        .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous).fill(theme.cardColor.opacity(0.48)))
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
                .strokeBorder(theme.colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.08), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

struct PatternRow: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundColor(tint)
                .frame(width: OmegaTheme.scaled(27), height: OmegaTheme.scaled(27))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).fill(tint.opacity(0.13)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
                Text(value)
                    .font(OmegaTheme.font(.caption, .semibold))
                    .foregroundColor(theme.bodyTextColor)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, OmegaTheme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

/// Mood trend with hover resolution: the nearest point highlights, and the
/// strip below names the entries behind it. A click drills into that day.
struct MoodCheckInChart: View {
    let points: [MoodPoint]
    var hoverTitleProvider: (MoodPoint) -> String
    var onOpenDay: ((MoodPoint) -> Void)? = nil

    private let theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: HoveredMoodPoint?

    private struct HoveredMoodPoint {
        let point: MoodPoint
        let location: CGPoint
    }

    var body: some View {
        if points.isEmpty {
            chartEmptyState("No mood check-ins in this period.", icon: "face.smiling")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                chart
                legend
                hoverStrip
            }
        }
    }

    /// Area (pt²) of the weekly-average dot: a 6 pt circle.
    static let weeklySymbolArea: CGFloat = 36

    private var weeks: [W2BrowseMoodSeries.Week] {
        W2BrowseMoodSeries.weekly(points.map { (date: $0.date, average: $0.avg) })
    }

    /// Weekly average as a line over a soft area (the trend), daily check-ins
    /// as small faint dots underneath (the evidence), neutral as a dashed
    /// rule. Axis labels are words — a column of emoji read as decoration.
    private var chart: some View {
        let weekly = weeks
        return Chart {
            ForEach(weekly, id: \.start) { week in
                AreaMark(
                    x: .value("Week", week.start, unit: .weekOfYear),
                    yStart: .value("Floor", 1.0),
                    yEnd: .value("Weekly average", week.average)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(colors: [theme.accentColor.opacity(0.28), theme.accentColor.opacity(0.02)],
                                   startPoint: .top, endPoint: .bottom)
                )
                LineMark(
                    x: .value("Week", week.start, unit: .weekOfYear),
                    y: .value("Weekly average", week.average)
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .foregroundStyle(theme.accentColor)
                // A shape symbol, never a view-builder symbol: built against the
                // current SDK, Charts draws view symbols through a Canvas that
                // traps ("child view IDs must be unique") as soon as the weekly
                // points change, i.e. on a period switch.
                .symbol(Circle())
                .symbolSize(Self.weeklySymbolArea)
            }
            ForEach(points) { point in
                PointMark(
                    x: .value("Date", point.date, unit: .day),
                    y: .value("Daily", point.avg)
                )
                .symbolSize(18)
                .foregroundStyle(theme.secondaryTextColor.opacity(0.55))
            }
            RuleMark(y: .value("Neutral", 3.0))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(theme.secondaryTextColor.opacity(0.38))
        }
        .chartYScale(domain: 1...5)
        .chartYAxis {
            AxisMarks(position: .leading, values: [1, 3, 5]) { value in
                AxisGridLine().foregroundStyle(theme.secondaryTextColor.opacity(0.10))
                AxisValueLabel {
                    Text((Mood(rawValue: value.as(Int.self) ?? 3) ?? .neutral).label)
                        .font(OmegaTheme.font(.meta))
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisGridLine().foregroundStyle(.clear)
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .font(OmegaTheme.font(.meta))
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            hovered = resolve(location: location, proxy: proxy, geometry: geometry)
                        case .ended:
                            hovered = nil
                        }
                    }
                    .gesture(SpatialTapGesture().onEnded { value in
                        guard let resolved = resolve(location: value.location, proxy: proxy, geometry: geometry) else { return }
                        onOpenDay?(resolved.point)
                    })

                if let hovered {
                    Circle()
                        .stroke(theme.accentColor.opacity(0.9), lineWidth: 2)
                        .background(Circle().fill(theme.accentColor.opacity(0.18)))
                        .frame(width: OmegaTheme.scaled(16), height: OmegaTheme.scaled(16))
                        .position(hovered.location)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: OmegaTheme.scaled(190))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: hovered?.point.date)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(W2BrowseMoodSeries.summary(weekly) { (Mood(rawValue: $0) ?? .neutral).label })
    }

    private var legend: some View {
        HStack(spacing: OmegaTheme.Spacing.l) {
            legendItem("Weekly average") {
                Capsule().fill(theme.accentColor).frame(width: OmegaTheme.scaled(16), height: 3)
            }
            legendItem("Daily check-in") {
                Circle().fill(theme.secondaryTextColor.opacity(0.55)).frame(width: 6, height: 6)
            }
            legendItem("Neutral") {
                Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 16, y: 0)) }
                    .stroke(theme.secondaryTextColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: OmegaTheme.scaled(16), height: 1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
    }

    private func legendItem<Swatch: View>(_ title: String, @ViewBuilder swatch: () -> Swatch) -> some View {
        HStack(spacing: OmegaTheme.Spacing.sm) {
            swatch()
            Text(title)
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.secondaryTextColor)
        }
    }

    @ViewBuilder
    private var hoverStrip: some View {
        if let hovered {
            let point = hovered.point
            let mood = Mood(rawValue: Int(point.avg.rounded())) ?? .neutral
            OmegaHoverCard(accent: mood.color) {
                HStack(alignment: .top, spacing: 10) {
                    Text(mood.face)
                        .font(OmegaTheme.font(.bodyLarge))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(point.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(OmegaTheme.font(.caption, .semibold, design: .rounded))
                            .foregroundColor(.white)
                        Text(hoverTitleProvider(point))
                            .font(OmegaTheme.font(.meta))
                            .foregroundColor(.white.opacity(0.78))
                            .lineLimit(2)
                        if onOpenDay != nil {
                            Text("Click to open this day")
                                .font(OmegaTheme.font(.meta, .medium))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: OmegaTheme.scaled(40), alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "hand.point.up.left.fill")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor.opacity(0.6))
                Text("Hover a point to see that day's entries")
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundColor(theme.secondaryTextColor.opacity(0.75))
                Spacer(minLength: 0)
            }
            .frame(minHeight: OmegaTheme.scaled(40))
        }
    }

    /// Nearest mood point within a forgiving horizontal band. `plotFrame` is
    /// an Anchor — resolve it through the overlay's geometry before hit-testing.
    private func resolve(location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> HoveredMoodPoint? {
        guard let plotFrame = proxy.plotFrame else { return nil }
        let plotRect = geometry[plotFrame]
        guard plotRect.insetBy(dx: -6, dy: -10).contains(location) else { return nil }

        var best: (point: MoodPoint, distance: CGFloat)?
        for point in points {
            guard let position = proxy.position(for: (x: point.date, y: point.avg)) else { continue }
            let dx = abs(position.x - location.x)
            guard dx < 24, dx < (best?.distance ?? .greatestFiniteMagnitude) else { continue }
            best = (point, dx)
        }
        guard let best else { return nil }
        let position = proxy.position(for: (x: best.point.date, y: best.point.avg)) ?? location
        return HoveredMoodPoint(point: best.point, location: position)
    }
}

/// Horizontal mood-scale distribution with counts and a soft average chip.
struct MoodDistributionRow: View {
    let data: [MoodCount]
    let averageMood: Mood?
    private let theme = ThemeManager.shared

    private var maxCount: Int { data.map(\.count).max() ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(data) { item in
                HStack(spacing: 10) {
                    Text(item.mood.face)
                        .font(OmegaTheme.font(.bodyLarge))
                        .frame(width: OmegaTheme.scaled(22))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.mood.label)
                                .font(OmegaTheme.font(.meta, .medium))
                                .foregroundColor(theme.secondaryTextColor)
                            Spacer()
                            Text("\(item.count)")
                                .font(OmegaTheme.font(.meta, .bold, design: .rounded))
                                .foregroundColor(theme.titleTextColor)
                                .monospacedDigit()
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(theme.cardColor.opacity(0.5))
                                Capsule()
                                    .fill(item.mood.color.opacity(item.count == 0 ? 0.12 : 0.75))
                                    .frame(width: barWidth(in: geo.size.width, count: item.count))
                            }
                        }
                        .frame(height: 6)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.mood.label): \(item.count) check-ins")
            }

            if let average = averageMood {
                HStack(spacing: 6) {
                    Spacer()
                    Label("Average \(average.face) \(average.label)",
                          systemImage: "line.diagonal")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(theme.accentColor)
                        .padding(.horizontal, OmegaTheme.Spacing.ms)
                        .padding(.vertical, OmegaTheme.Spacing.xs)
                        .background(Capsule().fill(theme.accentColor.opacity(0.13)))
                }
            }
        }
    }

    private func barWidth(in available: CGFloat, count: Int) -> CGFloat {
        guard maxCount > 0 else { return 0 }
        return available * (CGFloat(count) / CGFloat(maxCount))
    }
}

/// Entries per weekday over the scoped period — order stays Sun…Sat via a
/// numeric axis with custom labels (categorical axes sort alphabetically).
struct WeekdayRhythmChart: View {
    let data: [WeekdayCount]
    private let theme = ThemeManager.shared

    var body: some View {
        Chart(data) { item in
            BarMark(
                x: .value("Weekday", item.weekday),
                y: .value("Entries", item.count),
                width: .fixed(22)
            )
            .cornerRadius(3)
            .foregroundStyle(theme.accentColor.gradient.opacity(0.85))
        }
        .chartXScale(domain: 0.4...7.6)
        .chartXAxis {
            AxisMarks(values: Array(1...7)) { value in
                AxisGridLine().foregroundStyle(.clear)
                AxisValueLabel {
                    let weekday = value.as(Int.self) ?? 1
                    Text(Calendar.current.veryShortWeekdaySymbols[weekday - 1])
                        .font(OmegaTheme.font(.meta))
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(theme.secondaryTextColor.opacity(0.08))
                AxisValueLabel()
                    .font(OmegaTheme.font(.meta))
            }
        }
        .chartYAxisLabel("entries", position: .leading)
        .frame(height: OmegaTheme.scaled(150))
        .accessibilityLabel("Entries per weekday chart")
    }
}

/// A compact, clickable row for the recent-writing section.
struct InsightsEntryRow: View {
    let entry: JournalEntry
    let onOpen: () -> Void
    private let theme = ThemeManager.shared
    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Text(entry.mood.face)
                    .font(OmegaTheme.font(.bodyLarge))
                    .frame(width: OmegaTheme.scaled(22))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if entry.isHidden {
                            Image(systemName: "lock.open")
                                .font(OmegaTheme.font(.meta, .semibold))
                                .foregroundColor(theme.accentColor)
                                .accessibilityHidden(true)
                        }
                        Text(entry.displayTitle)
                            .font(OmegaTheme.font(.caption, .semibold))
                            .foregroundColor(theme.titleTextColor)
                            .lineLimit(1)
                    }
                    Text("\(entry.createdAt.formatted(.dateTime.month(.abbreviated).day())) · \(entry.wordCount) words")
                        .font(OmegaTheme.font(.meta))
                        .foregroundColor(theme.secondaryTextColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundColor(theme.secondaryTextColor.opacity(isHovered ? 0.9 : 0.45))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, OmegaTheme.Spacing.m)
            .padding(.vertical, OmegaTheme.Spacing.s)
            .background(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous)
                    .fill(theme.cardColor.opacity(isHovered ? 0.62 : 0.4))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous)
                    .strokeBorder(theme.accentColor.opacity(isHovered ? 0.35 : 0), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open this entry in Insights")
    }
}

/// Lists every entry behind a multi-entry day; each row opens the full sheet.
struct DayEntriesSheet: View {
    let day: Date
    let entries: [JournalEntry]
    let onOpen: (JournalEntry) -> Void

    private let theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    private static let dayFormatter = DateFormatters.fullDate

    private var sortedEntries: [JournalEntry] {
        entries.sorted { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.dayFormatter.string(from: day))
                        .font(OmegaTheme.font(.bodyLarge, .semibold, design: .serif))
                        .foregroundColor(theme.titleTextColor)
                    Text("\(entries.count) \(entries.count == 1 ? "entry" : "entries") written this day")
                        .font(OmegaTheme.font(.meta))
                        .foregroundColor(theme.secondaryTextColor)
                }
                Spacer()
                Button(action: { dismiss() }) {
                    Label("Close", systemImage: "xmark")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(theme.accentColor)
                        .padding(.horizontal, OmegaTheme.Spacing.ms)
                        .padding(.vertical, OmegaTheme.Spacing.sm)
                        .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close day entries")
            }
            .padding(.horizontal, OmegaTheme.Spacing.l)
            .padding(.vertical, OmegaTheme.Spacing.m)
            .background(theme.cardColor.opacity(0.22))

            Divider().opacity(0.25)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(sortedEntries, id: \.id) { entry in
                        CalendarEntryRow(entry: entry, onOpen: { onOpen(entry) })
                    }
                }
                .padding(OmegaTheme.Spacing.l)
            }
        }
        .background(theme.backgroundColor)
    }
}

/// Daily word volume for the scoped period.
struct WritingVolumeChart: View {
    let points: [WordPoint]
    private let theme = ThemeManager.shared

    var body: some View {
        if points.allSatisfy({ $0.words == 0 }) {
            chartEmptyState("No words recorded in this period yet.", icon: "text.word.spacing")
        } else {
            Chart(points) { point in
                BarMark(
                    x: .value("Date", point.date, unit: .day),
                    y: .value("Words", point.words)
                )
                .foregroundStyle(theme.accentColor.gradient)
                .cornerRadius(4)
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(theme.secondaryTextColor.opacity(0.08))
                    AxisValueLabel().font(OmegaTheme.font(.meta))
                }
            }
            .chartYAxisLabel("words", position: .leading)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine().foregroundStyle(.clear)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .font(OmegaTheme.font(.meta))
                }
            }
            .frame(height: OmegaTheme.scaled(190))
            .accessibilityLabel("Words per day chart")
        }
    }
}

func chartEmptyState(_ message: String, icon: String) -> some View {
    HStack {
        Spacer()
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.title, .light))
                .foregroundColor(.secondary.opacity(0.55))
            Text(message)
                .font(OmegaTheme.font(.caption))
                .foregroundColor(.secondary)
        }
        .padding(.vertical, OmegaTheme.Spacing.xxl)
        Spacer()
    }
}

// MARK: - Compact privacy scope bar (Calendar + Insights)

/// One quiet line that says which privacy scope a reflective surface uses and
/// how many private entries it leaves out — replacing the old two-line
/// "Reflective scope" card. It only renders the existing inclusion rule:
/// including private entries still needs an authenticated session.
struct ReflectionScopeBar: View {
    let visibility: AnalyticsVisibility
    let excludedCount: Int
    /// e.g. "this period", "September 2026".
    let scopeNoun: String
    let isAuthenticated: Bool
    @Binding var includePrivate: Bool
    let onUnlock: () -> Void
    var surfaceName: String = "Insights"

    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: visibility == .includePrivate ? "eye" : "lock.fill")
                .font(OmegaTheme.font(.meta, .semibold))
                .foregroundColor(theme.accentColor)
                .accessibilityHidden(true)
            Text(ReflectionScopeCopy.line(visibility: visibility, excludedCount: excludedCount, scopeNoun: scopeNoun))
                .font(OmegaTheme.font(.meta, .medium))
                .foregroundColor(theme.secondaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if isAuthenticated {
                Toggle("Include private", isOn: $includePrivate)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundColor(theme.bodyTextColor)
                    .accessibilityLabel("Include private entries in \(surfaceName)")
            } else {
                Button(action: onUnlock) {
                    Label("Unlock to include", systemImage: "lock.open")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(theme.accentColor)
                }
                .buttonStyle(.plain)
                .omegaTooltip("Authenticate before including private entries")
                .accessibilityHint("Authenticates before private entries can be included")
            }
        }
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.vertical, OmegaTheme.Spacing.s)
        .background(Capsule().fill(theme.accentColor.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Privacy scope")
    }
}
