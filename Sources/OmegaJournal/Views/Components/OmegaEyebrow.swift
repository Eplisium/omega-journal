import SwiftUI

/// The small all-caps label above a group ("Today's goals", "Filters",
/// "Sources", sidebar sections). The source string stays sentence case and
/// is upper-cased for display, so it can be localised.
struct OmegaEyebrow: View {
    /// Letter spacing of eyebrow labels.
    static let tracking: CGFloat = 0.7

    private let text: Text
    private let tracking: CGFloat
    private let theme = ThemeManager.shared

    /// A localisable literal, e.g. `OmegaEyebrow("Today's goals")`.
    init(_ key: LocalizedStringKey, tracking: CGFloat = OmegaEyebrow.tracking) {
        self.text = Text(key)
        self.tracking = tracking
    }

    /// A runtime string (section names, dates), shown as is apart from case.
    init(verbatim string: String, tracking: CGFloat = OmegaEyebrow.tracking) {
        self.text = Text(verbatim: string)
        self.tracking = tracking
    }

    var body: some View {
        text
            .textCase(.uppercase)
            .font(OmegaTheme.font(.meta, .semibold))
            .tracking(tracking)
            .foregroundColor(theme.secondaryTextColor)
    }
}
