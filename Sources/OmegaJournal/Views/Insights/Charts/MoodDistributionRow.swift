import SwiftUI
import Charts
import OmegaJournalCore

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
                                .foregroundStyle(theme.secondaryTextColor)
                            Spacer()
                            Text("\(item.count)")
                                .font(OmegaTheme.font(.meta, .bold, design: .rounded))
                                .foregroundStyle(theme.titleTextColor)
                                .monospacedDigit()
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(theme.cardColor.opacity(0.5))
                                Capsule()
                                    .fill(item.mood.color.opacity(item.count >= 1 ? 0.75 : 0.12))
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
                        .foregroundStyle(theme.accentColor)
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
