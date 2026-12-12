import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// The daily reminder engine is gone, but an upgrade must still clear the
/// requests old builds left pending in Notification Center.
@Suite("Review reminders and the retired daily reminder")
struct ReviewReminderSchedulerTests {
    private final class FakeCenter: PendingNotificationRemoving {
        var removed: [[String]] = []
        func removePendingNotificationRequests(withIdentifiers identifiers: [String]) { removed.append(identifiers) }
    }

    private func tempDB() -> (DatabaseManager, URL) {
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oj-review-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("att").path)
        return (db, root)
    }

    @Test("an upgrade cancels every pending dailyJournalReminder request")
    func upgradeCancelsLegacyRequests() throws {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        db.setBool(SettingKey.reminderEnabled, true)
        let center = FakeCenter()
        let plan = NotificationManager.migrateLegacyReminder(db: db, scheduleReviews: false, center: center)
        NotificationManager.pendingMigrationNotice = nil
        #expect(plan == .foldIntoWeeklyReview(hour: 20, minute: 0))
        let ids = try #require(center.removed.first)
        #expect(center.removed.count == 1)
        #expect(ids.contains("dailyJournalReminder"))
        for index in 0..<14 { #expect(ids.contains("dailyJournalReminder-\(index)")) }
        #expect(ids.allSatisfy { $0.hasPrefix("dailyJournalReminder") })
        #expect(!db.bool(SettingKey.reminderEnabled))

        // Second launch: nothing left to retire, nothing cancelled again.
        #expect(NotificationManager.migrateLegacyReminder(db: db, scheduleReviews: false, center: center) == .nothing)
        #expect(center.removed.count == 1)
    }

    @Test("review settings keep their stored key strings")
    func reviewKeysUnchanged() {
        #expect(SettingKey.reviewWeeklyEnabled == "reviewWeeklyEnabled")
        #expect(SettingKey.reviewWeeklyWeekday == "reviewWeeklyWeekday")
        #expect(SettingKey.reviewMonthlyEnabled == "reviewMonthlyEnabled")
        #expect(SettingKey.reviewMonthlyDay == "reviewMonthlyDay")
        #expect(SettingKey.reviewHour == "reviewHour")
        #expect(SettingKey.reviewMinute == "reviewMinute")
    }

    @Test("a review schedule round-trips through the settings table")
    func scheduleRoundTrip() {
        let (db, root) = tempDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = NotificationManager(db: db)
        let schedule = ReviewSchedule(weeklyEnabled: true, weeklyWeekday: 3, monthlyEnabled: true,
                                      monthlyDay: 15, hour: 9, minute: 45)
        manager.setReviewSchedule(schedule)
        #expect(db.getSetting("reviewWeeklyEnabled", defaultValue: "") == "true")
        #expect(db.getSetting("reviewMonthlyDay", defaultValue: "") == "15")
        #expect(NotificationManager(db: db).reviewSchedule == schedule)
    }

    @Test("tapped requests route to the right review; other requests are ignored")
    func clickRouting() {
        #expect(ReviewReminderIdentifiers.period(forRequestIdentifier: "reviewWeekly-0") == .week)
        #expect(ReviewReminderIdentifiers.period(forRequestIdentifier: "reviewMonthly-5") == .month)
        #expect(ReviewReminderIdentifiers.period(forRequestIdentifier: "dailyJournalReminder-1") == nil)
        #expect(NotificationManager.reviewWeeklyPrefix == "reviewWeekly-")
        #expect(NotificationManager.reviewMonthlyPrefix == "reviewMonthly-")
    }
}
