import SwiftUI

// MARK: - Segmented control

/// One capsule track with a sliding selected thumb — no separators between
/// unselected segments (the native control drew "3 months | Year | All time"
/// rules that read as stray dividers on the dark themes), equal height to the
/// other header controls, labels that never truncate.
///
/// Accessibility: a labelled group of buttons; the selected one carries
/// `.isSelected`, so VoiceOver reads "30 days, selected, button".
struct W2BrowseSegmentedControl<Value: Hashable>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb
    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: OmegaTheme.Spacing.xxs) {
            ForEach(options, id: \.self) { option in
                let isOn = option == selection
                Button {
                    withAnimation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(OmegaTheme.font(.caption, isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? theme.titleTextColor : theme.secondaryTextColor)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, OmegaTheme.Spacing.m)
                        .frame(height: OmegaTheme.scaled(W2BrowseCalendarHeader.controlHeight) - 4)
                        .background {
                            if isOn {
                                Capsule()
                                    .fill(theme.cardColor)
                                    .overlay(Capsule().strokeBorder(theme.borderColor, lineWidth: 1))
                                    .shadow(color: .black.opacity(theme.colorScheme == .dark ? 0.25 : 0.08), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
            }
        }
        .padding(OmegaTheme.Spacing.xxs)
        .background(Capsule().fill(theme.secondaryTextColor.opacity(theme.colorScheme == .dark ? 0.12 : 0.10)))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
