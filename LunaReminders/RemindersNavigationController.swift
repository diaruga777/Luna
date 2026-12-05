import UIKit

final class RemindersNavigationController: UINavigationController, UINavigationControllerDelegate {
    let home = RemindersHomeViewController()
    private let screen: UIScreen
    private lazy var remindersTab = RemindersTabButton(title: String(localized: "Reminders"), symbol: "checklist",
                                                       id: "home-reminders")
    private lazy var wallpaperTab = RemindersTabButton(title: String(localized: "Wallpaper"), symbol: "photo",
                                                       id: "home-wallpaper")
    private lazy var tabs: [UIBarButtonItem] = {
        remindersTab.addAction(UIAction { [weak self] _ in self?.showReminders() }, for: .primaryActionTriggered)
        wallpaperTab.addAction(UIAction { [weak self] _ in self?.showWallpaper() }, for: .primaryActionTriggered)
        let bar = UIStackView(arrangedSubviews: [remindersTab, wallpaperTab])
        bar.distribution = .fillEqually
        bar.spacing = 4
        bar.accessibilityTraits = .tabBar
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 224),
            bar.heightAnchor.constraint(equalToConstant: 48)
        ])
        return [.flexibleSpace(), UIBarButtonItem(customView: bar), .flexibleSpace()]
    }()

    init(screen: UIScreen) {
        self.screen = screen
        super.init(nibName: nil, bundle: nil)
        delegate = self
        setViewControllers([home], animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(screen:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let topViewController { updateTabs(for: topViewController, animated: false) }
        NotificationCenter.default.addObserver(self, selector: #selector(updateDiscovery),
                                               name: WallpaperShortcutsDiscovery.didSee, object: nil)
    }

    func showReminders() {
        if viewControllers.first === home {
            popToRootViewController(animated: false)
        } else {
            setViewControllers([home], animated: false)
        }
    }

    private func showWallpaper() {
        guard !(topViewController is ReminderWallpaperPreview) else { return }
        setViewControllers([ReminderWallpaperPreview(store: .shared, screen: screen)], animated: false)
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController, animated: Bool) {
        updateTabs(for: viewController, animated: animated)
    }

    private func updateTabs(for viewController: UIViewController, animated: Bool) {
        let onHome = viewController === home
        let onWallpaper = viewController is ReminderWallpaperPreview
        if onHome || onWallpaper {
            remindersTab.isSelected = onHome
            wallpaperTab.isSelected = onWallpaper
            viewController.toolbarItems = tabs
            updateDiscovery()
        }
        setToolbarHidden(!(onHome || onWallpaper), animated: animated)
    }

    @objc private func updateDiscovery() {
        let hasNewShortcuts = !WallpaperShortcutsDiscovery.hasSeen
        wallpaperTab.icon.showsBadge = hasNewShortcuts
        wallpaperTab.accessibilityValue = hasNewShortcuts ? String(localized: "New Wallpaper Shortcuts") : nil
    }
}

private final class RemindersTabButton: UIButton {
    let icon: WallpaperShortcutsIndicator
    private let caption = UILabel()

    init(title: String, symbol: String, id: String) {
        icon = WallpaperShortcutsIndicator(image: UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)))
        super.init(frame: .zero)
        accessibilityIdentifier = id
        accessibilityLabel = title
        caption.text = title
        caption.font = .preferredFont(forTextStyle: .caption2)
        caption.adjustsFontForContentSizeCategory = true
        caption.maximumContentSizeCategory = .extraExtraExtraLarge
        caption.textAlignment = .center
        caption.adjustsFontSizeToFitWidth = true
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous

        let content = UIStackView(arrangedSubviews: [icon, caption])
        content.isUserInteractionEnabled = false
        content.accessibilityElementsHidden = true
        content.axis = .vertical
        content.alignment = .center
        content.spacing = 2
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 22),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -8)
        ])
        updateSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(title:symbol:id:)") }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    private func updateSelection() {
        backgroundColor = isSelected ? RemindersStyle.accent.withAlphaComponent(0.13) : .clear
        let ink: UIColor = isSelected ? RemindersStyle.accent : .secondaryLabel
        icon.tintColor = ink
        caption.textColor = ink
        if isSelected { accessibilityTraits.insert(.selected) }
        else { accessibilityTraits.remove(.selected) }
    }
}
