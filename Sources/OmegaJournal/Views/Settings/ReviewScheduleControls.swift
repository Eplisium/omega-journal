import SwiftUI
import OmegaJournalCore

// MARK: - Review reminder schedule

/// Settings controls for scheduled review reminders.
struct ReviewScheduleControls: View {
    private let notifications = NotificationManager.shared
    private let theme = ThemeManager.shared

    var body: some View {
        let s = notifications.reviewSchedule
        VStack(alignment: .leading, spacing: OmegaTheme.Spacing.m) {
            Toggle("Weekly review reminder", isOn: bind(\.weeklyEnabled))
            if s.weeklyEnabled {
                Picker("Day", selection: bind(\.weeklyWeekday)) {
                    ForEach(1...7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0 - 1]).tag($0) }
                }
            }
            Toggle("Monthly review reminder", isOn: bind(\.monthlyEnabled))
            if s.monthlyEnabled {
                Picker("Day of month", selection: bind(\.monthlyDay)) {
                    ForEach(1...28, id: \.self) { Text("\($0)").tag($0) }
                }
            }
            if s.weeklyEnabled || s.monthlyEnabled {
                Picker("Hour", selection: bind(\.hour)) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                }
                if !notifications.isAuthorized {
                    Button("Allow notifications") { notifications.requestPermission() }
                }
            }
        }
        .font(OmegaTheme.bodyFont)
    }

    private func bind<V>(_ key: WritableKeyPath<ReviewSchedule, V>) -> Binding<V> {
        Binding(get: { notifications.reviewSchedule[keyPath: key] },
                set: { v in var s = notifications.reviewSchedule; s[keyPath: key] = v; notifications.setReviewSchedule(s) })
    }
}
