import SwiftUI

// MARK: - Design Tokens
//
// Single source of truth for typography, spacing, radii, elevation and motion.
// Colors come from `ThemeManager` (live, theme-aware); everything else is static.
// Views should use these tokens instead of literal sizes so later phases stay consistent.

enum OmegaTheme {
    // MARK: Type scale
    //
    // Minimum size for any text is `TypeSize.meta` (11 pt). Use `OmegaTheme.font(_:)`
    // for weight/design variants and the named presets below for the common cases.

    enum TypeSize: CGFloat, CaseIterable {
        case meta = 11
        case caption = 12
        case body = 13
        case bodyLarge = 15
        case heading = 17
        case title = 22
        case display = 32

        /// Nearest token for an arbitrary legacy point size (never below `.meta`).
        static func nearest(to size: CGFloat) -> TypeSize {
            allCases.min { abs($0.rawValue - size) < abs($1.rawValue - size) } ?? .body
        }

        /// Point size at the app-wide text size (Settings › Appearance › Text size).
        /// Reading it inside a view body makes that view follow size changes.
        var points: CGFloat { TextSizeSettings.shared.points(rawValue) }
    }

    /// The app's font for a type token, scaled by the app-wide text size.
    static func font(_ size: TypeSize, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        Font.system(size: size.points, weight: weight, design: design)
    }

    /// Any point size (e.g. a hero numeral) scaled by the app-wide text size.
    static func scaled(_ points: CGFloat) -> CGFloat { TextSizeSettings.shared.points(points) }

    // Computed (not stored) so they follow the text size setting.
    static var metaFont: Font { font(.meta) }
    static var captionFont: Font { font(.caption, .semibold) }
    static var bodyFont: Font { font(.body) }
    static var bodyLargeFont: Font { font(.bodyLarge) }
    static var headingFont: Font { font(.heading, .semibold) }
    static var titleFont: Font { font(.title, .bold, design: .serif) }
    static var displayFont: Font { font(.display, .light) }
    static var serifTitleFont: Font { font(.heading, .semibold, design: .serif) }

    // MARK: Spacing

    /// The ONLY spacing values views should use (padding, stack spacing).
    /// A 4-pt grid with 2-pt half steps for dense chrome. Pick the nearest
    /// step instead of inventing a value; `all` lists them for tests/audits.
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let s: CGFloat = 8
        static let ms: CGFloat = 10
        static let m: CGFloat = 12
        static let ml: CGFloat = 14
        static let l: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 40
        static let all: [CGFloat] = [xxs, xs, sm, s, ms, m, ml, l, lg, xl, xxl, xxxl]
    }

    // MARK: Radii

    /// Corner radii, smallest to largest. Pills use `Capsule()` instead.
    enum Radius {
        /// Thin bars and indicator rails.
        static let hairline: CGFloat = 2
        static let xs: CGFloat = 4
        static let chip: CGFloat = 6
        static let control: CGFloat = 8
        /// List rows and inline panels.
        static let row: CGFloat = 10
        static let card: CGFloat = 12
        /// Large cards, popovers, hero surfaces.
        static let panel: CGFloat = 14
        static let sheet: CGFloat = 16
        static let all: [CGFloat] = [hairline, xs, chip, control, row, card, panel, sheet]

        /// App-icon tiles scale their corner with their side (a quarter of
        /// it, 18 pt on the 72 pt About icon) instead of using the scale.
        static func appIcon(side: CGFloat) -> CGFloat { side / 4 }
    }

    // MARK: Control sizes

    /// Fixed control frames (base points at Default text size). Wrap in
    /// `OmegaTheme.scaled(_:)` so they grow with Settings › Text size.
    enum Control {
        /// Toolbar chips, row quick actions.
        static let compactHeight: CGFloat = 22
        /// Standard icon buttons (`OmegaIconButton`).
        static let iconButton: CGFloat = 28
        /// Large round action buttons (`ActionButton`).
        static let largeIconButton: CGFloat = 36
    }

    // Legacy geometry aliases (kept so existing call sites compile unchanged).
    static let cardRadius: CGFloat = Radius.card
    static let controlRadius: CGFloat = Radius.control
    static let cardPadding: CGFloat = 14
    static let sectionSpacing: CGFloat = Spacing.l

    // MARK: Elevation

    enum Elevation: Int, CaseIterable {
        case flat, raised, floating, modal

        var radius: CGFloat {
            switch self { case .flat: 0; case .raised: 6; case .floating: 14; case .modal: 28 }
        }
        var y: CGFloat {
            switch self { case .flat: 0; case .raised: 2; case .floating: 6; case .modal: 12 }
        }
        /// Shadow opacity; light themes use softer shadows.
        func opacity(isDark: Bool) -> Double {
            let base: Double
            switch self { case .flat: base = 0; case .raised: base = 0.22; case .floating: base = 0.32; case .modal: base = 0.45 }
            return isDark ? base : base * 0.45
        }
    }

    // MARK: Motion
    //
    // Presets return `nil` when Reduce Motion is on so `withAnimation`/`.animation` become no-ops.

    enum Motion {
        case quick, standard, spring, gentle

        func animation(reduceMotion: Bool) -> Animation? {
            if reduceMotion { return nil }
            switch self {
            case .quick: return .easeOut(duration: 0.12)
            case .standard: return .easeInOut(duration: 0.2)
            case .spring: return .spring(response: 0.35, dampingFraction: 0.78)
            case .gentle: return .easeOut(duration: 0.35)
            }
        }
    }

    /// Reads the system Reduce Motion preference outside a View (e.g. in action closures).
    static var reduceMotionEnabled: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

// MARK: - View helpers

extension View {
    /// Applies an elevation preset using the live theme.
    func omegaElevation(_ level: OmegaTheme.Elevation) -> some View {
        modifier(OmegaElevationModifier(level: level))
    }

    /// Animates `value` with a motion preset that honors Reduce Motion.
    func omegaAnimation<V: Equatable>(_ motion: OmegaTheme.Motion, value: V) -> some View {
        modifier(OmegaAnimationModifier(motion: motion, value: value))
    }

    /// The solid panel surface used by Insights, Calendar and Settings cards:
    /// a continuous rounded rectangle of `cardColor` at `fill` opacity with a
    /// 1 pt `hairlineColor` edge.
    func ojPanel(fill: Double, radius: CGFloat = OmegaTheme.Radius.panel) -> some View {
        modifier(OmegaPanelModifier(fill: fill, radius: radius))
    }
}

private struct OmegaPanelModifier: ViewModifier {
    let fill: Double
    let radius: CGFloat
    private let theme = ThemeManager.shared

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.cardColor.opacity(fill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(theme.hairlineColor, lineWidth: 1)
            )
    }
}

private struct OmegaElevationModifier: ViewModifier {
    let level: OmegaTheme.Elevation
    private let theme = ThemeManager.shared

    func body(content: Content) -> some View {
        content.shadow(
            color: Color.black.opacity(level.opacity(isDark: theme.isDark)),
            radius: level.radius, x: 0, y: level.y
        )
    }
}

private struct OmegaAnimationModifier<V: Equatable>: ViewModifier {
    let motion: OmegaTheme.Motion
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(motion.animation(reduceMotion: reduceMotion), value: value)
    }
}

// MARK: - Mouse-reactive glow
//
// A card-level hover effect: a soft accent glow under the cursor and a brightened
// border while the pointer is over the card. Intentionally subtle; no scale change
// when Reduce Motion is on.

struct HoverGlowModifier: ViewModifier {
    var radius: CGFloat = OmegaTheme.Radius.card
    var glowStrength: Double = 0.14
    var borderStrength: Double = 0.35
    var lift: Bool = true

    private let theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
                    .fill(theme.accentColor.opacity(hovering && !reduceTransparency ? glowStrength * 0.6 : 0))
                    .blur(radius: 12)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        hovering ? theme.accentColor.opacity(borderStrength) : theme.borderColor,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )
            .scaleEffect(hovering && lift && !reduceMotion ? 1.003 : 1)
            .shadow(color: theme.accentColor.opacity(hovering ? glowStrength * 0.5 : 0), radius: hovering ? 10 : 0, x: 0, y: 3)
            .onHover { hovering = $0 }
            .animation(OmegaTheme.Motion.quick.animation(reduceMotion: reduceMotion), value: hovering)
    }
}

extension View {
    /// Adds a subtle mouse-reactive accent glow + border bloom to a card.
    func hoverGlow(radius: CGFloat = OmegaTheme.Radius.card, glow: Double = 0.30, border: Double = 0.45, lift: Bool = true) -> some View {
        modifier(HoverGlowModifier(radius: radius, glowStrength: glow, borderStrength: border, lift: lift))
    }
}
