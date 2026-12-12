import SwiftUI
import Charts
import OmegaJournalCore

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
