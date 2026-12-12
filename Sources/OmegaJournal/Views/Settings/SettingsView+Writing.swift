import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Settings: Writing pane

extension SettingsView {
    func goalsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Your progress shows on Today. Click a target to type a new one, then press Return or click away to save."
        ) {
            ForEach(Array(goals.goals.enumerated()), id: \.element.id) { index, goal in
                if index > 0 { SettingsRowDivider() }
                SettingsRow(title: goal.type.rawValue, subtitle: goal.displayProgress, icon: goal.type.icon) {
                    GoalTargetField(
                        target: goal.target,
                        unit: goal.type.unit,
                        label: "\(goal.type.rawValue) target"
                    ) { newValue in
                        goals.updateGoal(type: goal.type, target: newValue)
                    }
                }
            }
        }
    }

    func dailyCheckinCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Check-in values and habits are stored as plain numbers, like moods and dates. Insights uses them to look for patterns with your writing."
        ) {
            SettingsRow(
                title: "Show check-in on Today",
                subtitle: "Sleep, energy, stress, your own metrics and habits, folded into one line under today's writing."
            ) {
                Toggle("Show check-in on Today", isOn: $showCheckinOnToday)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    func quickCaptureCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Quick notes are saved as normal entries tagged #quick."
        ) {
            SettingsRow(
                title: "Menu bar quick capture",
                subtitle: "Jot a thought from the menu bar without opening the journal."
            ) {
                Toggle("Menu bar quick capture", isOn: $menuBarQuickCapture)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRowDivider()
            SettingsRow(
                title: "New-entry shortcut from any app (⌥⌘J)",
                subtitle: "Opens Omega Journal with a fresh entry."
            ) {
                Toggle("New-entry shortcut from any app", isOn: $globalHotkeyEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: globalHotkeyEnabled) { _, _ in GlobalHotkey.shared.syncRegistration() }
            }
        }
    }
}
