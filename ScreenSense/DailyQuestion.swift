import Foundation
import UserNotifications

/// The end-of-day question: "What did you do today instead of your blocked
/// apps?"
///
/// The journal used to be reached only through a session, and a session is
/// something you have to remember to start, so most days the journal was never
/// seen. This asks once a day, at a time you pick, whether or not you used a
/// session.
///
/// Asked two ways: a notification at the time, and the question itself the
/// next time the app is opened after that time, until it is answered or
/// skipped. The notification alone is easy to swipe away.
///
/// Its settings live in the app's own defaults. No extension needs them.
enum DailyQuestion {
    static let question = "What did you do today instead of your blocked apps?"
    static let placeholder = "Went for a run, read for an hour…"

    private static let enabledKey = "dailyQuestion.enabled"
    private static let minuteKey = "dailyQuestion.minuteOfDay"
    private static let doneKey = "dailyQuestion.doneOn"
    private static let askedPermissionKey = "dailyQuestion.askedPermission"

    /// Notifications are booked one by one for the next two weeks rather than
    /// as one repeating notification, so the one for today can be taken back
    /// once today is answered.
    private static let daysAhead = 14
    private static let idPrefix = "daily-question-"
    static let notificationCategory = "daily-question"

    static let defaultMinuteOfDay = 21 * 60

    private static var defaults: UserDefaults { .standard }

    /// On unless turned off in Settings.
    static var isEnabled: Bool {
        get { defaults.object(forKey: enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    /// The journal is part of Plus, so without it nothing is asked. The switch
    /// keeps its own setting for when it comes back.
    private static var isOn: Bool { isEnabled && PlusAccess.isActive() }

    /// Minutes after midnight.
    static var minuteOfDay: Int {
        get { defaults.object(forKey: minuteKey) as? Int ?? defaultMinuteOfDay }
        set { defaults.set(min(max(newValue, 0), 24 * 60 - 1), forKey: minuteKey) }
    }

    /// The day the question was last answered or skipped.
    static var doneOn: Date? {
        get { defaults.object(forKey: doneKey) as? Date }
        set { defaults.set(newValue, forKey: doneKey) }
    }

    static func isDone(on day: Date, calendar: Calendar = .current) -> Bool {
        guard let doneOn else { return false }
        return calendar.isDate(doneOn, inSameDayAs: day)
    }

    /// Today's time for the question.
    static func time(on day: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: day)
        return calendar.date(byAdding: .minute, value: minuteOfDay, to: start) ?? start
    }

    /// Whether the app should ask right now.
    static func isDue(now: Date = .now, calendar: Calendar = .current) -> Bool {
        isOn && now >= time(on: now, calendar: calendar) && !isDone(on: now, calendar: calendar)
    }

    // MARK: - Notifications

    /// Asks for permission once. Later calls do nothing, so turning the
    /// question off and on again does not ask again; Settings is the way back
    /// in after a no.
    ///
    /// `wanted` is for the notification sent after the block screen, which can
    /// be on while this question is off.
    static func requestPermissionIfNeeded(wanted: Bool = false) async {
        guard isOn || wanted, !defaults.bool(forKey: askedPermissionKey) else { return }
        defaults.set(true, forKey: askedPermissionKey)
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// Whether notifications are turned off for the app in iOS Settings.
    static func notificationsDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// For Diagnostics: forgets today's answer and sends the notification
    /// in 10 seconds.
    static func sendTest() async {
        doneOn = nil
        await requestPermissionIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = question
        content.body = "Write it in ScreenSense."
        content.sound = .default
        content.categoryIdentifier = notificationCategory
        let request = UNNotificationRequest(
            // Without `idPrefix`, so `reschedule`, which runs every time the app
            // becomes active, does not cancel it before it is sent.
            identifier: "test-daily-question",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 10, repeats: false)
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Replaces every booked notification with the next two weeks', leaving out
    /// today if it is already answered or its time has gone.
    static func reschedule(now: Date = .now, calendar: Calendar = .current) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(idPrefix) }
        )
        guard isOn else { return }

        let content = UNMutableNotificationContent()
        content.title = question
        content.body = "Write it in ScreenSense."
        content.sound = .default
        content.categoryIdentifier = notificationCategory

        for offset in 0..<daysAhead {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let fire = time(on: day, calendar: calendar)
            if fire <= now { continue }
            if offset == 0, isDone(on: now, calendar: calendar) { continue }

            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let request = UNNotificationRequest(
                identifier: idPrefix + fire.formatted(.iso8601.year().month().day()),
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            )
            try? await center.add(request)
        }
    }
}

/// Opens the right question when a notification is tapped, and shows the
/// notification as a banner if the app is already open.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    /// Set by the app model. A tap that arrives before it is set, which is
    /// what happens when the tap is what launched the app, is held until then.
    /// Gets the notification's category.
    var onTap: (@MainActor (String) -> Void)? {
        didSet {
            guard let category = tappedBeforeReady, let onTap else { return }
            tappedBeforeReady = nil
            Task { @MainActor in onTap(category) }
        }
    }
    private var tappedBeforeReady: String?

    /// Written with completion handlers, not `async`. iOS requires the tap's
    /// completion handler to be called on the main thread, and the `async`
    /// version calls it from a background one, which crashed the app as the tap
    /// was opening it.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let category = response.notification.request.content.categoryIdentifier
        DispatchQueue.main.async {
            if let onTap = self.onTap {
                onTap(category)
            } else {
                self.tappedBeforeReady = category
            }
            completionHandler()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
