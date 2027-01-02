import SwiftUI
import UserNotifications

/// Reads back `BreakLog`, which is the only way to see what the three extensions
/// did — they run out-of-process, briefly, whenever the system feels like it, and
/// cannot be attached to a debugger.
///
/// Times are `HH:mm:ss` because the question being asked here is always "did this
/// happen when it was supposed to".
struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var entries: [BreakLog.Entry] = []
    @ObservedObject private var plus = PlusStore.shared
    @AppStorage(OnboardingKeys.completed) private var onboarded = true
    @State private var notificationsDenied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("Diagnostics")

                #if DEBUG
                Toggle("Test with ScreenSense Plus", isOn: Binding(
                    get: { plus.isTestPlus },
                    set: { plus.setTestPlus($0) }
                ))
                .toggleStyle(InkToggleStyle())
                .padding(.bottom, 24)
                #endif

                // Clears today's answer and sends the real notification, to test
                // the whole path from the notification.
                TestNotificationButton(title: "Send end-of-day notification", seconds: 10, kind: .primary) {
                    await DailyQuestion.sendTest()
                    notificationsDenied = await DailyQuestion.notificationsDenied()
                    return !notificationsDenied
                }
                .padding(.bottom, 8)

                // Also clears today's count, so the next Close sends one too.
                TestNotificationButton(title: "Send block screen notification", seconds: 5, kind: .secondary) {
                    BreakStore.saveNudges([])
                    try? await UNUserNotificationCenter.current().add(BlockScreenNudge.request(after: 5))
                    notificationsDenied = await DailyQuestion.notificationsDenied()
                    return !notificationsDenied
                }
                .padding(.bottom, notificationsDenied ? 8 : 24)

                if notificationsDenied {
                    Text("Notifications are turned off for ScreenSense in iOS Settings.")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.muted)
                        .padding(.bottom, 24)
                }

                if entries.isEmpty {
                    Text("Nothing logged yet. Start a break and come back.")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.muted)
                } else {
                    // Not a `RuledList`: the rules here go above each group of
                    // entries rather than under every one.
                    VStack(spacing: 0) {
                        let shown = Array(entries.reversed())
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                            row(entry, showsTime: index == 0 || BreakEngine.clock(shown[index - 1].at) != BreakEngine.clock(entry.at))
                        }
                    }
                }

                Button("Clear log") {
                    BreakLog.clear()
                    entries = []
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .padding(.top, 24)

                // Answers are kept, so a replay starts from what was picked.
                Button("Replay onboarding") { onboarded = false }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
        .pushedScreen("Diagnostics")
        .onAppear { entries = BreakLog.load() }
    }

    /// Entries that share a second are grouped under one time, and the rule
    /// between them dropped, so a burst of work the monitor did in one wake-up
    /// reads as one event rather than five.
    private func row(_ entry: BreakLog.Entry, showsTime: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(BreakEngine.clock(entry.at))
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(showsTime ? Theme.foreground : .clear)
                .frame(width: 64, alignment: .leading)
                .accessibilityHidden(!showsTime)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.source)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.faint)
                Text(entry.message)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            if showsTime { Rule() }
        }
    }
}

/// Sends a test notification, counts down to it so it is clear the tap
/// registered, then quits the app, so tapping the notification has to start it.
private struct TestNotificationButton: View {
    let title: String
    let seconds: Int
    let kind: PillButtonStyle.Kind
    /// Schedules the notification. Returns false if it can't be shown, which
    /// stops the countdown.
    let send: () async -> Bool

    @State private var sendsAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let left = sendsAt.map { Int($0.timeIntervalSince(context.date).rounded(.up)) } ?? 0
            Button(left > 0 ? "Sending in \(left) s" : "\(title) in \(seconds) s") {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                sendsAt = .now.addingTimeInterval(TimeInterval(seconds))
                Task {
                    guard await send() else {
                        sendsAt = nil
                        return
                    }
                    // Long enough to see the countdown start.
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    await quit()
                }
            }
            .buttonStyle(PillButtonStyle(kind: kind))
            .disabled(left > 0)
        }
    }

    /// Goes to the Home Screen first, because quitting on its own looks like a
    /// crash. App Review rejects both, so this is only in debug builds, like the
    /// screen itself.
    private func quit() async {
        #if DEBUG
        UIApplication.shared.perform(NSSelectorFromString("suspend"))
        // iOS takes the app switcher's picture of the app just after it leaves
        // the screen. Quitting before that leaves a black card there.
        let task = UIApplication.shared.beginBackgroundTask()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        // Not if it was opened again in the meantime.
        if UIApplication.shared.applicationState == .background { exit(0) }
        UIApplication.shared.endBackgroundTask(task)
        #endif
    }
}
