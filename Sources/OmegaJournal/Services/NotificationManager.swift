import Foundation
import AppKit
import UserNotifications
import OmegaJournalCore

// MARK: - Foreground presentation

/// Without a delegate macOS suppresses notifications while the app is frontmost.
/// Nonisolated: the system may call these delegate methods off the main thread.
nonisolated final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// Tapping a review reminder asks the UI to open the review (see `.reviewRequested`).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        if id.hasPrefix(NotificationManager.reviewWeeklyPrefix) || id.hasPrefix(NotificationManager.reviewMonthlyPrefix) {
            let period: ReviewPeriod = id.hasPrefix(NotificationManager.reviewWeeklyPrefix) ? .week : .month
            Task { @MainActor in ReviewRequestInbox.submit(period) }
        }
        completionHandler()
    }
}

/// Installs the notification delegate as early as possible, without touching the DB.
///
/// macOS only hands a notification click that LAUNCHED the app to a delegate that is set
/// before `applicationDidFinishLaunching` returns. `NotificationManager.shared` is created
/// lazily (it reads settings from the DB, which the launch gate forbids), so the delegate
/// can't wait for it: `AppDelegate.applicationWillFinishLaunching` calls `install()`.
enum NotificationDelegateInstaller {
    static let presenter = NotificationPresenter()

    static func install() {
        // UNUserNotificationCenter traps outside a real app bundle (e.g. `swift test`).
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        UNUserNotificationCenter.current().delegate = presenter
    }
}

/// Holds a review-reminder click until a journal window can act on it.
///
/// A click that launches the app arrives before `ContentView` exists (the launch gate is
/// still fetching the key), so a bare notification post would be lost. `submit` keeps the
/// request and pings live windows; the shell takes it on `.reviewRequested` or when it
/// first appears. `take()` hands it out once, so a second window can't save it twice.
enum ReviewRequestInbox {
    private static var pending: ReviewPeriod?

    static var hasPending: Bool { pending != nil }

    static func submit(_ period: ReviewPeriod) {
        pending = period
        NotificationCenter.default.post(name: .reviewRequested, object: nil, userInfo: ["period": period.rawValue])
    }

    /// The pending request as a `.reviewRequested` payload, at most once.
    static func take() -> [AnyHashable: Any]? {
        defer { pending = nil }
        return pending.map { ["period": $0.rawValue] }
    }

    static func removeAll() { pending = nil }
}

extension Notification.Name {
    /// Posted when a weekly/monthly review reminder is tapped. `userInfo["period"]` is a `ReviewPeriod.rawValue`.
    static let reviewRequested = Notification.Name("OmegaJournal.reviewRequested")
}

// MARK: - Notification Manager

@MainActor
@Observable
final class NotificationManager {
    static let shared = NotificationManager(db: .shared)

    var isAuthorized = false
    var reminderEnabled = false
    var reminderHour = 20
    var reminderMinute = 0

    private let db: DatabaseManager
    /// Re-checks the schedule on activation; held for the manager's lifetime.
    @ObservationIgnored private var becameActiveObserver: NSObjectProtocol?

    /// How many upcoming one-shot reminders are kept scheduled. Each carries a
    /// different prompt; the set is topped up every launch/activation.
    nonisolated static let upcomingReminderCount = 14
    nonisolated static let requestIdentifierPrefix = "dailyJournalReminder-"
    private static let legacyIdentifier = "dailyJournalReminder"

    /// UNUserNotificationCenter traps outside a real app bundle (e.g. `swift test`).
    private static var centerAvailable: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    init(db: DatabaseManager) {
        self.db = db
        reminderEnabled = db.bool(SettingKey.reminderEnabled)
        reminderHour = db.int(SettingKey.reminderHour, default: 20)
        reminderMinute = db.int(SettingKey.reminderMinute, default: 0)
        // The daily reminder has had no switch since 1.0; retire it (idempotent).
        if Self.migrateLegacyReminder(db: db, scheduleReviews: false) != .nothing {
            reminderEnabled = false
        }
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
            if granted && reminderEnabled {
                scheduleReminder()
            }
        }
    }

    func setReminder(enabled: Bool, hour: Int? = nil, minute: Int? = nil) {
        reminderEnabled = enabled
        if let h = hour { reminderHour = h }
        if let m = minute { reminderMinute = m }

        db.setSetting("reminderEnabled", value: enabled ? "true" : "false")
        db.setSetting("reminderHour", value: "\(reminderHour)")
        db.setSetting("reminderMinute", value: "\(reminderMinute)")

        if enabled && isAuthorized {
            scheduleReminder()
        } else {
            cancelReminder()
        }
    }

    /// Re-tops-up the rolling window (the one-shot requests expire day by day).
    func refreshScheduleIfNeeded() {
        if reminderEnabled && isAuthorized { scheduleReminder() }
        if isAuthorized && (reviewSchedule.weeklyEnabled || reviewSchedule.monthlyEnabled) { scheduleReviews() }
    }

    /// Pure: the next `count` occurrences of hour:minute strictly after `now`,
    /// as year/month/day/hour/minute components for one-shot triggers.
    nonisolated static func upcomingReminderComponents(
        after now: Date, hour: Int, minute: Int,
        count: Int = NotificationManager.upcomingReminderCount,
        calendar: Calendar = .current
    ) -> [DateComponents] {
        var result: [DateComponents] = []
        var day = calendar.startOfDay(for: now)
        while result.count < count {
            if let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), fire > now {
                result.append(calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// Pure: builds the request set with a distinct prompt per request.
    nonisolated static func buildReminderRequests(
        after now: Date, hour: Int, minute: Int,
        prompt: () -> String = { PromptGenerator.random() },
        calendar: Calendar = .current
    ) -> [UNNotificationRequest] {
        var used = Set<String>()
        return upcomingReminderComponents(after: now, hour: hour, minute: minute, calendar: calendar)
            .enumerated().map { index, components in
                var body = prompt()
                var attempts = 0
                while used.contains(body) && attempts < 10 { body = prompt(); attempts += 1 }
                used.insert(body)
                let content = UNMutableNotificationContent()
                content.title = "Time to journal ✍️"
                content.body = body
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                return UNNotificationRequest(
                    identifier: "\(requestIdentifierPrefix)\(index)", content: content, trigger: trigger)
            }
    }

    func scheduleReminder() {
        guard Self.centerAvailable else { return }
        let center = UNUserNotificationCenter.current()
        cancelReminder()
        for request in Self.buildReminderRequests(after: Date(), hour: reminderHour, minute: reminderMinute) {
            Task {
                do { try await center.add(request) } catch { print("Failed to schedule reminder: \(error)") }
            }
        }
    }

    func cancelReminder() {
        guard Self.centerAvailable else { return }
        let ids = [Self.legacyIdentifier]
            + (0..<Self.upcomingReminderCount).map { "\(Self.requestIdentifierPrefix)\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    // MARK: - Legacy daily reminder migration

    /// One-time note for the window after `migrateLegacyReminder` changed
    /// something; the first journal window shows it as a toast and clears it.
    static var pendingMigrationNotice: String?

    /// Retires the pre-1.0 daily reminder (see `W2ShellLegacyReminderPlan`):
    /// cancels its pending requests, turns it off, and — when no review
    /// reminder is on — switches the weekly review reminder on at its time.
    /// Touches only the `settings` table of `db`; safe to call every launch.
    @discardableResult
    static func migrateLegacyReminder(db: DatabaseManager, scheduleReviews: Bool = true) -> W2ShellLegacyReminderPlan {
        let plan = W2ShellLegacyReminderPlan.plan(
            legacyEnabled: db.bool(SettingKey.reminderEnabled),
            legacyHour: db.int(SettingKey.reminderHour, default: 20),
            legacyMinute: db.int(SettingKey.reminderMinute, default: 0),
            weeklyReviewEnabled: db.getSetting("reviewWeeklyEnabled", defaultValue: "false") == "true",
            monthlyReviewEnabled: db.getSetting("reviewMonthlyEnabled", defaultValue: "false") == "true")
        switch plan {
        case .nothing:
            return plan
        case .disable:
            break
        case .foldIntoWeeklyReview(let hour, let minute):
            db.setSetting("reviewWeeklyEnabled", value: "true")
            db.setSetting("reviewHour", value: "\(hour)")
            db.setSetting("reviewMinute", value: "\(minute)")
        }
        db.setSetting("reminderEnabled", value: "false")
        cancelLegacyReminderRequests()
        pendingMigrationNotice = plan.userMessage
        if scheduleReviews, centerAvailable, db === DatabaseManager.shared {
            shared.loadReviewSchedule()
            shared.scheduleReviews()
        }
        return plan
    }

    private static func cancelLegacyReminderRequests() {
        guard centerAvailable else { return }
        let ids = [legacyIdentifier] + (0..<upcomingReminderCount).map { "\(requestIdentifierPrefix)\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    // MARK: - Weekly / monthly review reminders

    nonisolated static let reviewWeeklyPrefix = "reviewWeekly-"
    nonisolated static let reviewMonthlyPrefix = "reviewMonthly-"
    nonisolated static let upcomingReviewCount = 6

    var reviewSchedule = ReviewSchedule()

    func loadReviewSchedule() {
        reviewSchedule = ReviewSchedule(
            weeklyEnabled: db.getSetting("reviewWeeklyEnabled", defaultValue: "false") == "true",
            weeklyWeekday: Int(db.getSetting("reviewWeeklyWeekday", defaultValue: "1")) ?? 1,
            monthlyEnabled: db.getSetting("reviewMonthlyEnabled", defaultValue: "false") == "true",
            monthlyDay: Int(db.getSetting("reviewMonthlyDay", defaultValue: "1")) ?? 1,
            hour: Int(db.getSetting("reviewHour", defaultValue: "18")) ?? 18,
            minute: Int(db.getSetting("reviewMinute", defaultValue: "0")) ?? 0)
    }

    func setReviewSchedule(_ schedule: ReviewSchedule) {
        reviewSchedule = schedule
        db.setSetting("reviewWeeklyEnabled", value: schedule.weeklyEnabled ? "true" : "false")
        db.setSetting("reviewWeeklyWeekday", value: "\(schedule.weeklyWeekday)")
        db.setSetting("reviewMonthlyEnabled", value: schedule.monthlyEnabled ? "true" : "false")
        db.setSetting("reviewMonthlyDay", value: "\(schedule.monthlyDay)")
        db.setSetting("reviewHour", value: "\(schedule.hour)")
        db.setSetting("reviewMinute", value: "\(schedule.minute)")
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

    func testNotification() {
        guard Self.centerAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = "Omega Journal"
        content.body = "Your daily writing reminder is set! ✍️"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
        let request = UNNotificationRequest(identifier: "testReminder", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }
}
