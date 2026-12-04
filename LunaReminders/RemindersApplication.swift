import EventKit
import UIKit
import UserNotifications

@main
final class RemindersAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(checkReminderChanges),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkReminderChanges),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        return true
    }

    @objc private func checkReminderChanges() {
        Task {
            ReminderChangeNotifications.checkForExternalChanges()
            ReminderAlarms.cancelInactiveReminders(in: .shared)
            await ReminderCompletionNotifications.shared.refresh()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let title = notification.request.content.title
        return [ReminderCompletionNotifications.title, ReminderChangeNotifications.title].contains(title) ? .list : []
    }
}

final class RemindersSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func remindersHome() -> RemindersHomeViewController? {
        guard let tabs = window?.rootViewController as? UITabBarController,
              let navigation = tabs.viewControllers?.first as? UINavigationController,
              let home = navigation.viewControllers.first as? RemindersHomeViewController else { return nil }
        tabs.selectedViewController = navigation
        navigation.popToRootViewController(animated: false)
        return home
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = RemindersStyle.accent
        let editor = ReminderWallpaperPreview(store: .shared, screen: scene.screen)
        let workspace = UINavigationController(rootViewController: RemindersHomeViewController())
        workspace.tabBarItem = UITabBarItem(title: String(localized: "Reminders"),
                                            image: UIImage(systemName: "checklist"), tag: 0)
        let wallpaper = UINavigationController(rootViewController: editor)
        wallpaper.tabBarItem = UITabBarItem(title: String(localized: "Wallpaper"),
                                            image: UIImage(systemName: "photo"), tag: 1)
        let tabs = UITabBarController()
        tabs.viewControllers = [workspace, wallpaper]
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        self.window = window
    }
}
