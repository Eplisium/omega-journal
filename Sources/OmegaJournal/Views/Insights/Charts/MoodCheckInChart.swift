import SwiftUI
import Charts
import OmegaJournalCore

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
