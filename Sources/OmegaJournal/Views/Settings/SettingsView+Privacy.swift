import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Settings: Privacy pane

extension SettingsView {
    func protectionCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            SettingsRow(
                title: "Encrypted on disk",
                subtitle: "Entry text, attachments, and automatic backups (AES-256-GCM; the key lives in your Keychain)."
            ) { Image(systemName: "checkmark.shield.fill").foregroundStyle(theme.successColor).accessibilityHidden(true) }
            SettingsRowDivider()
            SettingsRow(
                title: "Stored as plain metadata",
                subtitle: "Titles, tags, moods, dates, word counts, check-ins and habits — so search and filters stay fast. Anyone signed in to your Mac account could read these."
            ) { Image(systemName: "info.circle").foregroundStyle(theme.secondaryTextColor).accessibilityHidden(true) }
        }
    }

    func hiddenEntriesCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Hidden entries are masked everywhere in the app and need Touch ID or your password to reveal."
        ) {
            SettingsRow(
                title: "Lock hidden entries when I switch apps",
                subtitle: "Re-masks hidden entries whenever Omega Journal loses focus."
            ) {
                Toggle("Lock hidden entries when I switch apps", isOn: $lockOnResign)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(title: "Show tips", subtitle: "Short hints about ⌘K, hidden entries and Ask. Each shows once.") {
                ShowTipsToggle().labelsHidden().toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(
                title: "Show entry titles in Spotlight",
                subtitle: "Off by default. Only titles of non-hidden entries are indexed — never bodies or tags."
            ) {
                Toggle("Show entry titles in Spotlight", isOn: $spotlightTitles)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: spotlightTitles) { _, on in
                        vm.setSpotlightTitlesIndexed(on)
                    }
            }
        }
    }
}
