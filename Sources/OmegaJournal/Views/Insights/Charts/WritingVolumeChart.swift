import SwiftUI
import Charts
import OmegaJournalCore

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
