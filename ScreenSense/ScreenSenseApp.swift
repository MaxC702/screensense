import SwiftUI
import UIKit
import UserNotifications

@main
struct ScreenSenseApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .task { model.refresh() }
                .onChange(of: scenePhase) { phase in
                    // Extensions may have ended a break, and the day may have
                    // rolled over, while this process was suspended.
                    if phase == .active { model.refresh() }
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
        return true
    }
}
