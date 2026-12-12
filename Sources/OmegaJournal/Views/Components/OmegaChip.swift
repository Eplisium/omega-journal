import SwiftUI

/// Small pill for tags, filters and status. Pass `action` to make it tappable.
struct OmegaChip: View {
    enum Tone { case neutral, accent, success, warning, danger }

    let title: CopyText
    var systemImage: String?
    var tone: Tone = .neutral
    var isSelected: Bool = false
    var action: (() -> Void)?

    /// Literal copy (localisable). Interpolated user data (`"#\(tag)"`) is drawn as typed.
    init(title: CopyText, systemImage: String? = nil, tone: Tone = .neutral, isSelected: Bool = false,
         action: (() -> Void)? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
        self.isSelected = isSelected
        self.action = action
    }

    /// A runtime string (tag, search, notebook name), rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, systemImage: String? = nil, tone: Tone = .neutral, isSelected: Bool = false,
         action: (() -> Void)? = nil) {
        self.init(title: .verbatim(String(title)), systemImage: systemImage, tone: tone, isSelected: isSelected, action: action)
    }

    private let theme = ThemeManager.shared

    private var color: Color {
        switch tone {
        case .neutral: theme.secondaryTextColor
        case .accent: theme.accentColor
        case .success: theme.successColor
        case .warning: theme.warningColor
        case .danger: theme.dangerColor
        }
    }

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: OmegaTheme.Spacing.xs) {
            if let systemImage { Image(systemName: systemImage).font(OmegaTheme.font(.meta, .semibold)) }
            title.text.font(OmegaTheme.font(.meta, .medium)).lineLimit(1)
        }
        .foregroundStyle(isSelected ? theme.onAccentColor : color)
        .padding(.horizontal, OmegaTheme.Spacing.s)
        .padding(.vertical, OmegaTheme.Spacing.xs)
        .background(
            Capsule().fill(isSelected ? theme.accentColor : color.opacity(0.14))
        )
        .accessibilityElement(children: .combine)
    }
}
