import SwiftUI

/// Section title with optional icon, subtitle and trailing accessory.
///
/// `.standard` is the card header (semibold heading + meta subtitle);
/// `.serif` is the reflection-page header used by Insights sections (serif
/// heading + caption subtitle).
struct OmegaSectionHeader<Trailing: View>: View {
    enum Style: Sendable {
        case standard, serif
    }

    let title: CopyText
    var subtitle: CopyText?
    var systemImage: String?
    var style: Style = .standard
    @ViewBuilder var trailing: () -> Trailing

    /// Literal copy (localisable); pass `.verbatim(x)` for user data.
    init(title: CopyText, subtitle: CopyText? = nil, systemImage: String? = nil, style: Style = .standard,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.style = style
        self.trailing = trailing
    }

    /// Runtime strings (user data, computed copy), rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, subtitle: String? = nil, systemImage: String? = nil, style: Style = .standard,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(title: .verbatim(String(title)), subtitle: subtitle.verbatimCopy, systemImage: systemImage, style: style,
                  trailing: trailing)
    }

    private let theme = ThemeManager.shared

    var body: some View {
        if style == .serif, systemImage == nil, Trailing.self == EmptyView.self {
            // A bare page-section header: just the titles, full width.
            titles
        } else {
            HStack(alignment: .firstTextBaseline, spacing: OmegaTheme.Spacing.s) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(OmegaTheme.font(.caption, .semibold))
                        .foregroundStyle(theme.accentColor)
                        .accessibilityHidden(true)
                }
                titles
                Spacer(minLength: OmegaTheme.Spacing.s)
                trailing()
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: style == .serif ? 3 : 2) {
            title.text
                .font(style == .serif ? OmegaTheme.font(.heading, .semibold, design: .serif) : OmegaTheme.headingFont)
                .foregroundStyle(theme.titleTextColor)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                subtitle.text
                    .font(style == .serif ? OmegaTheme.font(.caption) : OmegaTheme.metaFont)
                    .foregroundStyle(theme.secondaryTextColor)
            }
        }
    }
}

extension OmegaSectionHeader where Trailing == EmptyView {
    init(title: CopyText, subtitle: CopyText? = nil, systemImage: String? = nil, style: Style = .standard) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, style: style) { EmptyView() }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(title: S, subtitle: String? = nil, systemImage: String? = nil, style: Style = .standard) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, style: style) { EmptyView() }
    }
}
