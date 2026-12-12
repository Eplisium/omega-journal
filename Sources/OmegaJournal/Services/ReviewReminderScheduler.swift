import Foundation
import AppKit
import UserNotifications
import OmegaJournalCore

// MARK: - Settings keys of the review reminders

extension SettingKey {
    static let reviewWeeklyEnabled = "reviewWeeklyEnabled"
    static let reviewWeeklyWeekday = "reviewWeeklyWeekday"
    static let reviewMonthlyEnabled = "reviewMonthlyEnabled"
    static let reviewMonthlyDay = "reviewMonthlyDay"
    static let reviewHour = "reviewHour"
    static let reviewMinute = "reviewMinute"
}

// MARK: - Pending-request removal seam

/// The one `UNUserNotificationCenter` call the legacy clean-up needs, so a
/// test can hand in a fake and check what an upgrade cancels.
protocol PendingNotificationRemoving: AnyObject {
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: PendingNotificationRemoving {}

// MARK: - Review reminder scheduler

/// Weekly / monthly review reminders, plus the one-time retirement of the
/// pre-1.0 daily reminder. Reads settings from the DB, so it is created
/// lazily — never from the launch gate (the delegate lives in
/// `NotificationDelegate.swift` and is DB-free).
@MainActor
@Observable
final class NotificationManager {
    static let shared = NotificationManager(db: .shared)

    var isAuthorized = false

    private let db: DatabaseManager
    /// Re-checks the schedule on activation; held for the manager's lifetime.
    @ObservationIgnored private var becameActiveObserver: NSObjectProtocol?

    private static var centerAvailable: Bool { NotificationDelegateInstaller.centerAvailable }

    init(db: DatabaseManager) {
        self.db = db
        // The daily reminder has had no switch since 1.0; retire it (idempotent).
        Self.migrateLegacyReminder(db: db, scheduleReviews: false)
        loadReviewSchedule()
        guard Self.centerAvailable else { return }
        NotificationDelegateInstaller.install()   // normally already done at launch; idempotent
        checkAuthorization()
        becameActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScheduleIfNeeded() }
        }
    }

    func checkAuthorization() {
        guard Self.centerAvailable else { return }
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            isAuthorized = status == .authorized
            refreshScheduleIfNeeded()
        }
    }

    func requestPermission() {
        guard Self.centerAvailable else { return }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            isAuthorized = granted
        }
    }

    /// Re-tops-up the rolling window (the one-shot requests expire day by day).
    func refreshScheduleIfNeeded() {
        if isAuthorized && (reviewSchedule.weeklyEnabled || reviewSchedule.monthlyEnabled) { scheduleReviews() }
    }

    // MARK: - Legacy daily reminder migration

    /// Identifiers the retired daily reminder used: the original repeating
    /// request plus its rolling set of 14 one-shot requests.
    nonisolated static let legacyRequestIdentifiers: [String] =
        ["dailyJournalReminder"] + (0..<14).map { "dailyJournalReminder-\($0)" }

    /// One-time note for the window after `migrateLegacyReminder` changed
    /// something; the first journal window shows it as a toast and clears it.
    static var pendingMigrationNotice: String?

    /// Retires the pre-1.0 daily reminder (see `W2ShellLegacyReminderPlan`):
    /// cancels its pending requests, turns it off, and — when no review
    /// reminder is on — switches the weekly review reminder on at its time.
    /// Touches only the `settings` table of `db`; safe to call every launch.
    /// `center` is a test seam; nil means the real notification center (when
    /// this is a real app bundle).
    @discardableResult
    static func migrateLegacyReminder(db: DatabaseManager, scheduleReviews: Bool = true,
                                      center: PendingNotificationRemoving? = nil) -> W2ShellLegacyReminderPlan {
        let plan = W2ShellLegacyReminderPlan.plan(
            legacyEnabled: db.bool(SettingKey.reminderEnabled),
            legacyHour: db.int(SettingKey.reminderHour, default: 20),
            legacyMinute: db.int(SettingKey.reminderMinute, default: 0),
            weeklyReviewEnabled: db.getSetting(SettingKey.reviewWeeklyEnabled, defaultValue: "false") == "true",
            monthlyReviewEnabled: db.getSetting(SettingKey.reviewMonthlyEnabled, defaultValue: "false") == "true")
        switch plan {
        case .nothing:
            return plan
        case .disable:
            break
        case .foldIntoWeeklyReview(let hour, let minute):
            db.setBool(SettingKey.reviewWeeklyEnabled, true)
            db.setInt(SettingKey.reviewHour, hour)
            db.setInt(SettingKey.reviewMinute, minute)
        }
        db.setBool(SettingKey.reminderEnabled, false)
        cancelLegacyReminderRequests(center: center)
        pendingMigrationNotice = plan.userMessage
        if scheduleReviews, centerAvailable, db === DatabaseManager.shared {
            shared.loadReviewSchedule()
            shared.scheduleReviews()
        }
        return plan
    }

    /// Removes every pending request the daily reminder ever scheduled.
    static func cancelLegacyReminderRequests(center: PendingNotificationRemoving? = nil) {
        let target: PendingNotificationRemoving
        if let center {
            target = center
        } else if centerAvailable {
            target = UNUserNotificationCenter.current()
        } else {
            return
        }
        target.removePendingNotificationRequests(withIdentifiers: legacyRequestIdentifiers)
    }

    // MARK: - Weekly / monthly review reminders

    nonisolated static let reviewWeeklyPrefix = ReviewReminderIdentifiers.weeklyPrefix
    nonisolated static let reviewMonthlyPrefix = ReviewReminderIdentifiers.monthlyPrefix
    nonisolated static let upcomingReviewCount = 6

    var reviewSchedule = ReviewSchedule()

    func loadReviewSchedule() {
        reviewSchedule = ReviewSchedule(
            weeklyEnabled: db.getSetting(SettingKey.reviewWeeklyEnabled, defaultValue: "false") == "true",
            weeklyWeekday: db.int(SettingKey.reviewWeeklyWeekday, default: 1),
            monthlyEnabled: db.getSetting(SettingKey.reviewMonthlyEnabled, defaultValue: "false") == "true",
            monthlyDay: db.int(SettingKey.reviewMonthlyDay, default: 1),
            hour: db.int(SettingKey.reviewHour, default: 18),
            minute: db.int(SettingKey.reviewMinute, default: 0))
    }

    func setReviewSchedule(_ schedule: ReviewSchedule) {
        reviewSchedule = schedule
        db.setBool(SettingKey.reviewWeeklyEnabled, schedule.weeklyEnabled)
        db.setInt(SettingKey.reviewWeeklyWeekday, schedule.weeklyWeekday)
        db.setBool(SettingKey.reviewMonthlyEnabled, schedule.monthlyEnabled)
        db.setInt(SettingKey.reviewMonthlyDay, schedule.monthlyDay)
        db.setInt(SettingKey.reviewHour, schedule.hour)
        db.setInt(SettingKey.reviewMinute, schedule.minute)
        scheduleReviews()
    }

    /// Pure: one-shot requests for the upcoming reviews. Content is generic — never entry text.
    nonisolated static func buildReviewRequests(schedule: ReviewSchedule, after now: Date,
                                                calendar: Calendar = .current) -> [UNNotificationRequest] {
        var out: [UNNotificationRequest] = []
        for period in ReviewPeriod.allCases {
            let prefix = period == .week ? reviewWeeklyPrefix : reviewMonthlyPrefix
            let dates = schedule.upcoming(period, after: now, count: upcomingReviewCount, calendar: calendar)
            for (i, date) in dates.enumerated() {
                let content = UNMutableNotificationContent()
                content.title = period == .week ? "Your weekly review is ready" : "Your monthly review is ready"
                content.body = "Take a few minutes to look back. One click saves it as an entry."
                content.sound = .default
                let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                out.append(UNNotificationRequest(identifier: "\(prefix)\(i)", content: content,
                                                 trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
            }
        }
        return out
    }

    func scheduleReviews() {
        guard Self.centerAvailable else { return }
        cancelReviews()
        guard isAuthorized else { return }
        let center = UNUserNotificationCenter.current()
        for request in Self.buildReviewRequests(schedule: reviewSchedule, after: Date()) {
            Task {
                do { try await center.add(request) } catch { print("Failed to schedule review: \(error)") }
            }
        }
    }

    func cancelReviews() {
        guard Self.centerAvailable else { return }
        let ids = (0..<Self.upcomingReviewCount).flatMap { ["\(Self.reviewWeeklyPrefix)\($0)", "\(Self.reviewMonthlyPrefix)\($0)"] }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}
