import Foundation
import UserNotifications

/// "What are you doing instead?", sent when Close is tapped on the block
/// screen. Tapping it opens a journal entry.
///
/// Sent by the shield-action extension, because that is the only process that
/// hears about the tap; it uses the app's own notification permission. Also
/// compiled into the app, which opens the entry and has the switch.
enum BlockScreenNudge {
    static let question = "What are you doing instead?"
    static let placeholder = "Reading, a walk…"
    static let category = "block-screen-nudge"

    // MARK: - When

    // Someone can meet the block screen twenty times a day. Asking every time
    // would get the notifications turned off, the end-of-day one with them.
    static let maxPerDay = 3
    static let minimumGap: TimeInterval = 2 * 60 * 60
    /// Hours of the day it may be sent in: 7 AM up to 10 PM.
    static let hours = 7..<22

    /// Why not to send one now, for the log; `nil` if it should be sent.
    static func reasonToSkip(
        isOn: Bool,
        state: BreakState,
        sent: [Date],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> String? {
        if !isOn { return "turned off" }
        if state.isOnBreak(now: now) { return "on a break" }
        if state.isStudying(now: now) { return "in a session" }
        if !hours.contains(calendar.component(.hour, from: now)) { return "too late or too early" }
        if sent.filter({ calendar.isDate($0, inSameDayAs: now) }).count >= maxPerDay { return "\(maxPerDay) sent today" }
        if let last = sent.max(), now.timeIntervalSince(last) < minimumGap { return "one sent recently" }
        return nil
    }

    // MARK: - Sending

    /// Sends one if it is time to, then calls `done` on the main queue.
    ///
    /// `done` waits for iOS to take the notification, because this process can
    /// be killed as soon as it has answered the tap. Never longer than half a
    /// second, though: Close has to close.
    static func sendIfDue(then done: @escaping () -> Void) {
        let sent = BreakStore.loadNudges()
        if let reason = reasonToSkip(
            isOn: BreakStore.loadSettings().asksAfterBlockScreen && PlusAccess.isActive(),
            state: BreakStore.loadState(),
            sent: sent
        ) {
            BreakLog.record("nudge skipped: \(reason)", source: "shieldaction")
            return done()
        }

        var finished = false
        let finish = {
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                done()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: finish)

        UNUserNotificationCenter.current().add(request(after: 1)) { error in
            if let error {
                BreakLog.record("nudge FAILED: \(error.localizedDescription)", source: "shieldaction")
            } else {
                BreakStore.saveNudges(sent.filter { Calendar.current.isDateInToday($0) } + [.now])
                BreakLog.record("nudge sent", source: "shieldaction")
            }
            finish()
        }
    }

    static func request(after seconds: TimeInterval) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = question
        content.body = "Write it in ScreenSense."
        content.sound = .default
        content.categoryIdentifier = category
        // One identifier, so a new one replaces one that was never tapped.
        return UNNotificationRequest(
            identifier: category,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        )
    }
}
