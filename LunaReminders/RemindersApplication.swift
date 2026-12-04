import EventKit
import UIKit
import UserNotifications

@main
final class RemindersAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(checkCompletions),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkCompletions),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        return true
    }

    @objc private func checkCompletions() {
        Task { await ReminderCompletionNotifications.shared.refresh() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.title == ReminderCompletionNotifications.title ? .list : []
    }
}

final class RemindersSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = RemindersStyle.accent
        let editor = ReminderWallpaperPreview(store: .shared, screen: scene.screen)
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        self.window = window
    }
}
