import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Settings: About pane

extension SettingsView {
    var aboutHeader: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.appIcon(side: 72), style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accentColor, theme.accentColor.opacity(0.5)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 72, height: 72)
                Text("Ω")
                    .font(OmegaTheme.font(.heading, .bold, design: .serif))
                    .foregroundStyle(theme.onAccentColor)
            }
            Text("Omega Journal")
                .font(OmegaTheme.font(.heading, .semibold))
                .foregroundStyle(theme.titleTextColor)
            Text("A fast, private, local-first journal for macOS.")
                .font(OmegaTheme.font(.meta))
                .foregroundStyle(theme.secondaryTextColor)
            Text("Version \(appVersion)")
                .font(OmegaTheme.font(.meta, design: .rounded))
                .foregroundStyle(theme.secondaryTextColor.opacity(0.8))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    func shortcutsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 6
            ) {
                // Built from the shell's shortcut map, so the list can't drift from the menus.
                ForEach(Array(ShortcutHelp.rows.enumerated()), id: \.offset) { shortcut($0.element.keys, $0.element.label) }
            }
            .padding(.vertical, 3)
        }
    }

    func updatesCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            UpdateSettingsRow()
        }
    }

    private func shortcut(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 8) {
            Text(keys)
                .font(OmegaTheme.font(.meta, design: .rounded))
                .foregroundStyle(theme.bodyTextColor)
                .fixedSize()
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.xs).fill(theme.secondaryTextColor.opacity(0.13)))
            Text(label)
                .font(OmegaTheme.font(.meta))
                .foregroundStyle(theme.secondaryTextColor)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }
}
