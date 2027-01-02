import SwiftUI
import UIKit
import UserNotifications

@main
struct ScreenSenseApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() { PlusStore.shared.start() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .task {
                    model.refresh()
                    await PlusStore.shared.refresh()
                }
                .onChange(of: scenePhase) { phase in
                    // Extensions may have ended a break, and the day may have
                    // rolled over, while this process was suspended.
                    if phase == .active {
                        model.refresh()
                        Task { await PlusStore.shared.refresh() }
                    }
                }
        }
    }
}

/// Only here to set the notification delegate before launch finishes. iOS
/// hands over the tap that launched the app at that point, and a delegate set
/// later, from the SwiftUI side, misses it.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--give-break") { giveBreak() }
        #endif
        return true
    }

    #if DEBUG
    /// For testing on a phone, started from the Mac: gives one used break back
    /// and ends the wait between breaks. The saved files cannot be reached from
    /// outside the app. Does nothing during a break or a study session.
    private func giveBreak() {
        let now = Date.now
        let before = BreakStore.loadState(now: now)
        let allowed = !before.isOnBreak(now: now) && !before.isStudying(now: now)
        if allowed {
            BreakStore.mutate(now: now) { state in
                state.breaksUsed = max(0, state.breaksUsed - 1)
                state.cooldownUntil = nil
            }
            // Redraws the block screen, which iOS keeps a copy of.
            if before.blockingEnabled { ShieldController.applyShield(source: "app/give-break") }
        }
        // The one folder of the App Group the Mac can read, to check the result.
        let after = BreakStore.loadState(now: now)
        let left = after.breaksRemaining(limit: BreakStore.loadSettings().breaksPerDay)
        let period = BlockCalendar.load().period(at: now)
        let result = "changed=\(allowed) used=\(before.breaksUsed)->\(after.breaksUsed) left=\(left) "
            + "waiting=\(after.isCoolingDown(now: now)) blockUntil=\(period.map { "\($0.end)" } ?? "none") at=\(now)"
        if let folder = BreakStore.containerURL?.appendingPathComponent("Library/Caches") {
            try? result.write(to: folder.appendingPathComponent("give-break.txt"), atomically: true, encoding: .utf8)
        }
    }
    #endif
}
