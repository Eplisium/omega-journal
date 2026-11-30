import SwiftUI

// MARK: - List toolbar controls

/// The label every list-toolbar control uses, so the row reads as one set of
/// equal-weight controls: same font, colour, height and capsule. Accent is
/// reserved for an ACTIVE state (filters on, selecting), never for a resting
/// control. `labeled == false` draws the icon only (narrow columns).
struct W2BrowseToolbarLabel: View {
    let icon: String
    let title: String
    var labeled: Bool = true
    var isActive: Bool = false

    @State private var hover = false
    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: OmegaTheme.Spacing.xxs) {
            Image(systemName: icon)
                .imageScale(.small)
            if labeled {
                Text(title).lineLimit(1)
            }
        }
        .font(OmegaTheme.font(.meta, .medium))
        .foregroundColor(isActive ? theme.accentColor : theme.secondaryTextColor)
        .padding(.horizontal, labeled ? OmegaTheme.Spacing.s : OmegaTheme.Spacing.xs + 2)
        .frame(minWidth: OmegaTheme.scaled(OmegaTheme.Control.compactHeight),
               minHeight: OmegaTheme.scaled(OmegaTheme.Control.compactHeight))
        .background(
            Capsule().fill(isActive ? theme.accentColor.opacity(0.14)
                                    : theme.secondaryTextColor.opacity(hover ? 0.12 : 0))
        )
        .contentShape(Capsule())
        .fixedSize()
        .onHover { hover = $0 }
    }
}

extension View {
    /// A `Menu` drawn with its own label (no bezel, no indicator, no accent
    /// tint) so it matches the plain buttons beside it.
    func w2BrowsePlainMenu() -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
