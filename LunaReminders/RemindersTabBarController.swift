import UIKit

final class RemindersTabBarController: UITabBarController, UITabBarControllerDelegate {
    let home = RemindersHomeViewController()
    private let reminders: UINavigationController
    private let calendar = UIViewController()
    private let wallpaper: UINavigationController
    private let wallpaperGlow = WallpaperShortcutsGlow()
    private var wallpaperTapCount = 0

    init(screen: UIScreen) {
        reminders = UINavigationController(rootViewController: home)
        wallpaper = UINavigationController(rootViewController: ReminderWallpaperPreview(store: .shared, screen: screen))
        super.init(nibName: nil, bundle: nil)

        reminders.tabBarItem = UITabBarItem(title: String(localized: "Reminders"),
                                            image: UIImage(systemName: "checklist"), tag: 0)
        reminders.tabBarItem.accessibilityIdentifier = "home-reminders"
        wallpaper.tabBarItem = UITabBarItem(title: String(localized: "Wallpaper"),
                                            image: UIImage(systemName: "photo"), tag: 1)
        wallpaper.tabBarItem.accessibilityIdentifier = "home-wallpaper"
        wallpaper.tabBarItem.badgeColor = .systemRed
        calendar.tabBarItem = UITabBarItem(title: String(localized: "Calendar"),
                                          image: UIImage(systemName: "calendar"), tag: 2)
        calendar.tabBarItem.accessibilityIdentifier = "home-calendar"
        viewControllers = [reminders, calendar, wallpaper]
        tabBarMinimizeBehavior = .never
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(screen:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(wallpaperGlow)
        NotificationCenter.default.addObserver(self, selector: #selector(updateDiscovery),
                                               name: WallpaperShortcutsDiscovery.didUpdate, object: nil)
        updateDiscovery()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !WallpaperShortcutsDiscovery.hasSeen, !isTabBarHidden,
              (selectedViewController as? UINavigationController)?.topViewController?.hidesBottomBarWhenPushed != true,
              let itemFrame = wallpaper.tabBarItem.frame(in: view), !itemFrame.isEmpty,
              view.bounds.intersects(itemFrame) else {
            wallpaperGlow.isHighlighted = false
            return
        }
        wallpaperGlow.frame = itemFrame.insetBy(dx: 6, dy: 4)
        view.bringSubviewToFront(wallpaperGlow)
        wallpaperGlow.isHighlighted = true
    }

    func showReminders() {
        wallpaperTapCount = 0
        if presentedViewController is CalendarWorkspace { dismiss(animated: false) }
        selectedViewController = reminders
        reminders.popToRootViewController(animated: false)
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        guard viewController === calendar else { return true }
        wallpaperTapCount = 0
        let workspace = CalendarWorkspace()
        workspace.modalPresentationStyle = .fullScreen
        present(workspace, animated: true)
        return false
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        guard viewController === wallpaper, WallpaperShortcutsDiscovery.hasSeen else {
            wallpaperTapCount = 0
            return
        }
        wallpaperTapCount += 1
        if wallpaperTapCount == 5 {
            wallpaperTapCount = 0
            WallpaperShortcutsDiscovery.reset()
        }
    }

    @objc private func updateDiscovery() {
        wallpaperTapCount = 0
        let hasNewShortcuts = !WallpaperShortcutsDiscovery.hasSeen
        wallpaper.tabBarItem.badgeValue = hasNewShortcuts ? "" : nil
        wallpaper.tabBarItem.accessibilityValue = hasNewShortcuts ? String(localized: "New Wallpaper Shortcuts") : nil
        view.setNeedsLayout()
    }
}
