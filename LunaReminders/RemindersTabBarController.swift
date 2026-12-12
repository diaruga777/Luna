import UIKit

final class RemindersTabBarController: UITabBarController, UITabBarControllerDelegate {
    private let screen: UIScreen
    private let general = WallpaperSettingsController()
    private lazy var settings = UINavigationController(rootViewController: general)
    private let settingsGlow = WallpaperShortcutsGlow()
    private var settingsTapCount = 0

    init(screen: UIScreen) {
        self.screen = screen
        super.init(nibName: nil, bundle: nil)
        settings.navigationBar.prefersLargeTitles = true
        settings.tabBarItem = UITabBarItem(title: String(localized: "Settings"),
                                           image: UIImage(systemName: "gearshape"), tag: 2)
        settings.tabBarItem.accessibilityIdentifier = "home-settings"
        general.onSelect = { [weak self] mode in
            guard let self else { return }
            do {
                try ReminderWallpaperSettings.select(mode)
                configureTabs(mode)
                selectedViewController = settings
                updateDiscovery()
            } catch { settings.presentReminderError(error) }
        }
        configureTabs(ReminderWallpaperSettings.load()?.mode ?? .reminders)
        tabBarMinimizeBehavior = .never
        delegate = self
    }

    private func configureTabs(_ mode: ReminderWallpaperSettings.ContentMode) {
        general.mode = mode
        let content: UINavigationController
        switch mode {
        case .reminders: content = UINavigationController(rootViewController: RemindersHomeViewController())
        case .calendar: content = CalendarWorkspace()
        case .note, .scribble: content = UINavigationController(rootViewController: WallpaperNoteController())
        case .wordOfDay:
            content = UINavigationController(rootViewController: DailyWallpaperController())
            content.navigationBar.prefersLargeTitles = true
        }
        content.tabBarItem = UITabBarItem(title: mode.displayName, image: UIImage(systemName: mode.symbol),
                                         tag: 10 + (ReminderWallpaperSettings.ContentMode.editorModes.firstIndex(of: mode) ?? 0))
        content.tabBarItem.accessibilityIdentifier = "home-\(mode.rawValue)"
        let wallpaper = UINavigationController(rootViewController: ReminderWallpaperPreview(store: .shared, screen: screen))
        wallpaper.tabBarItem = UITabBarItem(title: String(localized: "Wallpaper"),
                                            image: UIImage(systemName: "photo"), tag: 1)
        wallpaper.tabBarItem.accessibilityIdentifier = "home-wallpaper"
        viewControllers = [content, wallpaper, settings]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(screen:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(settingsGlow)
        NotificationCenter.default.addObserver(self, selector: #selector(updateDiscovery),
                                               name: WallpaperShortcutsDiscovery.didUpdate, object: nil)
        updateDiscovery()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !WallpaperShortcutsDiscovery.hasSeen(general.mode), !isTabBarHidden,
              (selectedViewController as? UINavigationController)?.topViewController?.hidesBottomBarWhenPushed != true,
              let itemFrame = settings.tabBarItem.frame(in: view), !itemFrame.isEmpty,
              view.bounds.intersects(itemFrame) else {
            settingsGlow.isHighlighted = false
            return
        }
        settingsGlow.frame = itemFrame.insetBy(dx: 6, dy: 4)
        view.bringSubviewToFront(settingsGlow)
        settingsGlow.isHighlighted = true
    }

    func remindersHome(resetNavigation: Bool) -> RemindersHomeViewController? {
        guard let reminders = viewControllers?.first as? UINavigationController,
              let home = reminders.viewControllers.first as? RemindersHomeViewController else { return nil }
        if resetNavigation {
            settingsTapCount = 0
            selectedViewController = reminders
            reminders.popToRootViewController(animated: false)
        }
        return home
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        guard viewController === settings, WallpaperShortcutsDiscovery.hasSeen(general.mode) else {
            settingsTapCount = 0
            return
        }
        settingsTapCount += 1
        if settingsTapCount == 5 {
            settingsTapCount = 0
            WallpaperShortcutsDiscovery.reset(for: general.mode)
        }
    }

    @objc private func updateDiscovery() {
        settingsTapCount = 0
        let hasNewShortcuts = !WallpaperShortcutsDiscovery.hasSeen(general.mode)
        settings.tabBarItem.badgeValue = hasNewShortcuts ? "" : nil
        settings.tabBarItem.accessibilityValue = hasNewShortcuts ? String(localized: "New Wallpaper Shortcuts") : nil
        view.setNeedsLayout()
    }
}
