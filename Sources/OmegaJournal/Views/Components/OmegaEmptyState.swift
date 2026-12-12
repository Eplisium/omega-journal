import SwiftUI

/// Centered empty/zero state with optional call to action.
struct OmegaEmptyState: View {
    let systemImage: String
    let title: CopyText
    var message: CopyText?
    var actionTitle: CopyText?
    var action: (() -> Void)?

    /// Literal copy (localisable); pass `.verbatim(x)` for user data.
    init(systemImage: String, title: CopyText, message: CopyText? = nil, actionTitle: CopyText? = nil,
         action: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    /// Runtime strings (user data, computed copy), rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(systemImage: String, title: S, message: String? = nil, actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.init(systemImage: systemImage, title: .verbatim(String(title)), message: message.verbatimCopy,
                  actionTitle: actionTitle.verbatimCopy, action: action)
    }

    private let theme = ThemeManager.shared

    var body: some View {
        VStack(spacing: OmegaTheme.Spacing.m) {
            ZStack {
                Circle().fill(theme.accentColor.opacity(0.12)).frame(width: OmegaTheme.scaled(64), height: OmegaTheme.scaled(64))
                Image(systemName: systemImage)
                    .font(OmegaTheme.font(.title, .light))
                    .foregroundStyle(theme.accentColor)
            }
            .accessibilityHidden(true)
            title.text
                .font(OmegaTheme.headingFont)
                .foregroundStyle(theme.titleTextColor)
                .multilineTextAlignment(.center)
            if let message {
                message.text
                    .font(OmegaTheme.bodyFont)
                    .foregroundStyle(theme.secondaryTextColor)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: OmegaTheme.scaled(320))
            }
            if let actionTitle, let action {
                Button(action: action) { actionTitle.text }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accentColor)
            }
        }
        .padding(OmegaTheme.Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}
