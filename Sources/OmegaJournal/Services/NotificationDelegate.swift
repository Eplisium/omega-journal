import Foundation
import UserNotifications
import OmegaJournalCore

// MARK: - Notification delegate (DB-free)
//
// Everything in this file runs before the launch gate has the key, so none of
// it may touch `DatabaseManager`, `ThemeManager` or `NotificationManager.shared`
// (which reads settings from the DB). The review scheduler lives in
// `ReviewReminderScheduler.swift`.

/// Identifiers of the weekly/monthly review reminder requests. Pure constants,
/// shared by the delegate (click routing) and the scheduler.
nonisolated enum ReviewReminderIdentifiers {
    static let weeklyPrefix = "reviewWeekly-"
    static let monthlyPrefix = "reviewMonthly-"

    /// The review a tapped request belongs to, or nil for any other request.
    static func period(forRequestIdentifier id: String) -> ReviewPeriod? {
        if id.hasPrefix(weeklyPrefix) { return .week }
        if id.hasPrefix(monthlyPrefix) { return .month }
        return nil
    }
}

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
        if let period = ReviewReminderIdentifiers.period(forRequestIdentifier: response.notification.request.identifier) {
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

    /// UNUserNotificationCenter traps outside a real app bundle (e.g. `swift test`).
    nonisolated static var centerAvailable: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    static func install() {
        guard centerAvailable else { return }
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
