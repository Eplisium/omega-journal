import Foundation

// MARK: - Prominent button contrast (pure)

/// Colours for the app's prominent (accent) button in each window state.
///
/// macOS 26 desaturates tinted Liquid Glass when its window is inactive, so
/// the accent capsule turned light grey while the label stayed the on-accent
/// colour — white on light grey (≈1.6:1) on the Paper theme. The prominent
/// style now draws an opaque accent capsule while the window is inactive, and
/// the label colour is chosen against that fill, so the pair stays ≥ 4.5:1.
public enum W2BrowseProminentContrast {
    /// Black or white, whichever contrasts more with `fill` (same rule as
    /// `ThemeManager.onAccent`).
    public static func label(on fill: ThemeRGB) -> ThemeRGB {
        let l = fill.relativeLuminance
        return (l + 0.05) / 0.05 > 1.05 / (l + 0.05) ? .black : .white
    }

    /// Whether the style should replace the glass with an opaque accent fill.
    public static func usesSolidFill(windowIsActive: Bool, isProminent: Bool) -> Bool {
        isProminent && !windowIsActive
    }

    /// Label-on-fill contrast for an accent drawn opaque.
    public static func ratio(accent: ThemeRGB) -> Double {
        ContrastChecker.ratio(label(on: accent), accent)
    }
}
