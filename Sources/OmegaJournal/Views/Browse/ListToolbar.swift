import SwiftUI

// MARK: - List toolbar controls

/// The label every list-toolbar control uses, so the row reads as one set of
/// equal-weight controls: same font, colour, height and capsule. Accent is
/// reserved for an ACTIVE state (filters on, selecting), never for a resting
/// control. `labeled == false` draws the icon only (narrow columns).
struct ListToolbarLabel: View {
    let icon: String
    let title: CopyText
    var labeled: Bool = true
    var isActive: Bool = false

    @State private var hover = false
    private let theme = ThemeManager.shared

    /// Literal title (localisable).
    init(icon: String, title: CopyText, labeled: Bool = true, isActive: Bool = false) {
        self.icon = icon
        self.title = title
        self.labeled = labeled
        self.isActive = isActive
    }

    /// Runtime title (sort order, density names), rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(icon: String, title: S, labeled: Bool = true, isActive: Bool = false) {
        self.init(icon: icon, title: .verbatim(String(title)), labeled: labeled, isActive: isActive)
    }

    var body: some View {
        HStack(spacing: OmegaTheme.Spacing.xxs) {
            Image(systemName: icon)
                .imageScale(.small)
            if labeled {
                title.text.lineLimit(1)
            }
        }
        .font(OmegaTheme.font(.meta, .medium))
        .foregroundStyle(isActive ? theme.accentColor : theme.secondaryTextColor)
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
    func plainToolbarMenu() -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
