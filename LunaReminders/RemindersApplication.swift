import EventKit
import UIKit
import UserNotifications
import WidgetKit

@main
final class RemindersAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var widgetRefresh: Task<Void, Never>?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        CalendarWallpaperRefresh.register()
        NotificationCenter.default.addObserver(self, selector: #selector(checkReminderChanges),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkReminderChanges),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkCalendarChanges),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkCalendarChanges),
                                               name: .NSCalendarDayChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleCalendarBackgroundRefresh),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshWidgets),
                                               name: ReminderChangeNotifications.didCommit, object: nil)
        return true
    }

    @objc private nonisolated func checkReminderChanges() {
        Task { @MainActor in
            refreshWidgets()
            ReminderChangeNotifications.checkForExternalChanges()
            ReminderAlarms.cancelInactiveReminders(in: .shared)
            await ReminderCompletionNotifications.shared.refresh()
        }
    }

    @objc private nonisolated func checkCalendarChanges() {
        Task { @MainActor in ReminderChangeNotifications.checkForCalendarChanges() }
    }

    @objc private func scheduleCalendarBackgroundRefresh() {
        ReminderChangeNotifications.checkForCalendarChanges(immediately: true)
    }

    @objc private func refreshWidgets() {
        widgetRefresh?.cancel()
        widgetRefresh = Task {
            // Coalesce EventKit and local commit notifications before asking for a new timeline.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            ReminderStore.shared.publishWidgetPreferences()
            WidgetCenter.shared.reloadTimelines(ofKind: ReminderWidgetInfo.kind)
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

    func remindersHome(resetNavigation: Bool = true) -> RemindersHomeViewController? {
        guard let navigation = window?.rootViewController as? UINavigationController,
              let home = navigation.viewControllers.first as? RemindersHomeViewController else { return nil }
        if resetNavigation { navigation.popToRootViewController(animated: false) }
        return home
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = RemindersStyle.accent
        window.rootViewController = UINavigationController(rootViewController: RemindersHomeViewController())
        window.makeKeyAndVisible()
        self.window = window
        if let url = connectionOptions.urlContexts.first?.url { openWidgetURL(url) }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url { openWidgetURL(url) }
    }

    private func openWidgetURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == ReminderWidgetInfo.url()?.scheme, components.host == "list",
              let home = remindersHome(), ReminderStore.authorization == .fullAccess,
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
              (try? ReminderStore.shared.list(id: id)) != nil else { return }
        home.open(.list(id))
    }
}
