import SwiftUI

/// Icon tile + value + label (+ detail): the metric used by Insights' hero
/// row (`.hero`) and Calendar's month summary (`.compact`). Each size
/// reproduces the look its page had before the two were merged.
struct OmegaMetricTile: View {
    enum Size: Sendable {
        /// Insights hero: a 33 pt tinted icon tile, a heading-size value, a
        /// semibold label and one detail line, on its own panel.
        case hero
        /// Calendar summary: a 24 pt accent icon tile, a body-size value and
        /// a meta label, no panel of its own.
        case compact
    }

    /// Hero tile height (base points): value + label + one detail line.
    static let heroMinHeight: CGFloat = 78

    /// Data (a count, a mood, a word total): always verbatim.
    let value: String
    let label: CopyText
    /// Computed detail line (also the tooltip): verbatim.
    var detail: String?
    let icon: String
    let tint: Color
    var size: Size = .hero

    /// Literal label (localisable).
    init(value: String, label: CopyText, detail: String? = nil, icon: String, tint: Color, size: Size = .hero) {
        self.value = value
        self.label = label
        self.detail = detail
        self.icon = icon
        self.tint = tint
        self.size = size
    }

    /// Runtime label, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(value: String, label: S, detail: String? = nil, icon: String, tint: Color, size: Size = .hero) {
        self.init(value: value, label: .verbatim(String(label)), detail: detail, icon: icon, tint: tint, size: size)
    }

    private let theme = ThemeManager.shared

    var body: some View {
        switch size {
        case .hero: hero
        case .compact: compact
        }
    }

    private var hero: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.heading, .medium))
                .foregroundStyle(tint)
                .frame(width: OmegaTheme.scaled(33), height: OmegaTheme.scaled(33))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous).fill(tint.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(OmegaTheme.font(.heading, .bold, design: .rounded))
                    .foregroundStyle(theme.titleTextColor)
                    .lineLimit(1)
                label.text
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundStyle(theme.bodyTextColor)
                    .lineLimit(1)
                if let detail {
                    // One line on every tile, so a row of tiles keeps one
                    // height (a 2-line detail made one tile taller than its peers).
                    Text(detail)
                        .font(OmegaTheme.font(.meta))
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .omegaTooltip(detail)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(OmegaTheme.Spacing.ml)
        .frame(maxWidth: .infinity, minHeight: OmegaTheme.scaled(Self.heroMinHeight), alignment: .leading)
        .ojPanel(fill: 0.48)
        .accessibilityElement(children: .combine)
    }

    private var compact: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.bodyLarge, .medium))
                .foregroundStyle(tint)
                .frame(width: OmegaTheme.scaled(24), height: OmegaTheme.scaled(24))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).fill(tint.opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(OmegaTheme.font(.bodyLarge, .bold, design: .rounded))
                    .foregroundStyle(theme.titleTextColor)
                    .lineLimit(1)
                label.text
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
