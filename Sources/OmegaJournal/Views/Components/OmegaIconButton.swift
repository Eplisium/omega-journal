import SwiftUI

/// THE icon-only button. Every icon button in the app draws through this one
/// component (`ActionButton` is a thin source-compatible wrapper), so size,
/// hover wash, active tint, destructive state, Liquid Glass cluster look and
/// the tooltip behave the same everywhere.
///
/// `accessibilityLabel` is required so VoiceOver never hears "button"; it is
/// also the themed tooltip (`omegaTooltip`, the one tooltip system).
struct OmegaIconButton: View {
    enum Size {
        /// 28 pt square — section headers, cards, sheets.
        case regular
        /// 36 pt square — reader / editor toolbars (`ActionButton`).
        case large

        var side: CGFloat {
            switch self {
            case .regular: OmegaTheme.Control.iconButton
            case .large: OmegaTheme.Control.largeIconButton
            }
        }
    }

    let systemImage: String
    let accessibilityLabel: String
    var size: OmegaTheme.TypeSize = .bodyLarge
    var isActive: Bool = false
    var control: Size = .regular
    /// Active colour (default: theme accent).
    var tint: Color? = nil
    var isDestructive: Bool = false
    var action: () -> Void

    private let theme = ThemeManager.shared
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(systemImage: String, accessibilityLabel: String, size: OmegaTheme.TypeSize = .bodyLarge,
         isActive: Bool = false, control: Size = .regular, tint: Color? = nil,
         isDestructive: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.size = size
        self.isActive = isActive
        self.control = control
        self.tint = tint
        self.isDestructive = isDestructive
        self.action = action
    }

    private var activeColor: Color { tint ?? theme.accentColor }

    private var iconColor: Color {
        if isDestructive && hovering { return theme.dangerColor }
        return isActive ? activeColor : theme.secondaryTextColor
    }

    private var wash: Color {
        guard hovering else { return isActive && control == .regular ? activeColor.opacity(0.08) : .clear }
        if isDestructive { return theme.dangerColor.opacity(0.18) }
        return isActive ? activeColor.opacity(0.18) : theme.titleTextColor.opacity(0.10)
    }

    var body: some View {
        Button(action: action) {
            if control == .large && GlassSupport.usesGlass(.toolbarControl) {
                // Inside a glass capsule (`ojGlassCluster`): a soft circular
                // hover highlight instead of a bordered tile.
                Image(systemName: systemImage)
                    .font(OmegaTheme.font(size, .medium))
                    .foregroundColor(iconColor)
                    .frame(width: OmegaTheme.scaled(OJGlassMetrics.clusterIcon),
                           height: OmegaTheme.scaled(OJGlassMetrics.clusterIcon))
                    .background(Circle().fill(wash))
                    .contentShape(Circle())
            } else {
                Image(systemName: systemImage)
                    .font(OmegaTheme.font(size, .medium))
                    .foregroundColor(iconColor)
                    .frame(width: OmegaTheme.scaled(control.side), height: OmegaTheme.scaled(control.side))
                    .background(
                        RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                            .fill(wash)
                    )
                    .overlay {
                        if control == .large {
                            RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                                .strokeBorder(hovering
                                              ? (isDestructive ? theme.dangerColor.opacity(0.35)
                                                               : activeColor.opacity(isActive ? 0.45 : 0.25))
                                              : .clear, lineWidth: 1)
                        }
                    }
                    .scaleEffect(control == .large && hovering && !reduceMotion ? 1.08 : 1.0)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: hovering)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .omegaTooltip(accessibilityLabel, accent: isDestructive ? theme.dangerColor : tint)
    }
}
