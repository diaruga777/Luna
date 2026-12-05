import UIKit

final class WallpaperShortcutsViewController: UIViewController {
    private typealias Mode = ReminderWallpaperSettings.ContentMode

    private enum Shortcut: String {
        // Shortcuts uses the exported filename on import.
        case newReminder = "New Reminder"
        case autoUpdateReminders = "Auto-Update Reminder Wallpaper"
        case newNote = "New Note Wallpaper"
        case newScribble = "New Scribble"
        case autoUpdateCalendar = "Auto-Update Calendar Wallpaper"

        var resource: URL? {
            Bundle.main.url(forResource: rawValue, withExtension: "shortcut")
        }

        var requiresNotifications: Bool {
            self == .autoUpdateReminders || self == .autoUpdateCalendar
        }

        var color: UIColor {
            switch self {
            case .newReminder: return UIColor(red: 0.05, green: 0.39, blue: 0.81, alpha: 1)
            case .newNote: return UIColor(red: 0.65, green: 0.21, blue: 0.55, alpha: 1)
            case .newScribble: return UIColor(red: 0.78, green: 0.21, blue: 0.28, alpha: 1)
            case .autoUpdateReminders, .autoUpdateCalendar:
                return UIColor(red: 0.02, green: 0.48, blue: 0.25, alpha: 1)
            }
        }
    }

    private let modes = Mode.allCases
    private let segments = UISegmentedControl(items: Mode.allCases.map(\.label))
    private let scrollView = UIScrollView()
    private let tiles = UIStackView()
    private let demo = WallpaperShortcutInstallDemo()
    private var tileHeightConstraints: [NSLayoutConstraint] = []
    private var isInstalling = false

    private var shortcuts: [Shortcut] {
        switch modes[segments.selectedSegmentIndex] {
        case .reminders: return [.newReminder, .autoUpdateReminders]
        case .note: return [.newNote]
        case .scribble: return [.newScribble]
        case .calendar: return [.autoUpdateCalendar]
        }
    }

    init(mode: ReminderWallpaperSettings.ContentMode) {
        super.init(nibName: nil, bundle: nil)
        segments.selectedSegmentIndex = modes.firstIndex(of: mode) ?? 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(mode:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Wallpaper Shortcuts")
        view.backgroundColor = .systemGroupedBackground

        segments.accessibilityIdentifier = "wallpaper-shortcut-mode"
        segments.addAction(UIAction { [weak self] _ in self?.updateShortcuts() }, for: .valueChanged)

        tiles.distribution = .fillEqually
        tiles.spacing = 10
        let content = UIStackView(arrangedSubviews: [segments, tiles, demo])
        content.axis = .vertical
        content.spacing = 16
        content.setCustomSpacing(20, after: tiles)

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(content)

        let preferredWidth = content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor,
                                                             constant: -32)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
            content.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            content.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 430),
            preferredWidth,
            demo.heightAnchor.constraint(equalToConstant: 300)
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (self: WallpaperShortcutsViewController, _) in self.updateTileLayout()
        }
        updateShortcuts()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        demo.isPlaying = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        demo.isPlaying = false
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    private func updateShortcuts() {
        tiles.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let shortcuts = shortcuts
        for shortcut in shortcuts {
            let tile = WallpaperShortcutTile(name: shortcut.rawValue, color: shortcut.color,
                                             available: shortcut.resource != nil)
            tile.addAction(UIAction { [weak self, weak tile] _ in
                guard let tile else { return }
                self?.install(shortcut, from: tile)
            }, for: .primaryActionTriggered)
            tiles.addArrangedSubview(tile)
        }
        // Keep both slots so switching modes never shifts the walkthrough.
        if shortcuts.count == 1 { tiles.addArrangedSubview(UIView()) }
        tileHeightConstraints = tiles.arrangedSubviews.map { $0.heightAnchor.constraint(equalToConstant: 0) }
        updateTileLayout()
        NSLayoutConstraint.activate(tileHeightConstraints)

        let example = shortcuts[0]
        demo.configure(shortcutName: example.rawValue, color: example.color)
        scrollView.setContentOffset(.zero, animated: false)
    }

    private func updateTileLayout() {
        let category = traitCollection.preferredContentSizeCategory
        tiles.axis = category.isAccessibilityCategory ? .vertical : .horizontal
        let font = WallpaperShortcutTile.titleFont(compatibleWith: traitCollection)
        let height = 58 + ceil(font.lineHeight * 4)
        tileHeightConstraints.forEach { $0.constant = height }
    }

    private func install(_ shortcut: Shortcut, from tile: UIView) {
        guard !isInstalling, let resource = shortcut.resource else { return }
        isInstalling = true

        Task { [weak self, weak tile] in
            guard let self else { return }
            defer { isInstalling = false }
            do {
                if shortcut.requiresNotifications {
                    try await ReminderChangeNotifications.setEnabled(true, requireExplicitPermission: true)
                }
                guard canPresentInstaller else { return }

                let temporaryCopy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(resource.lastPathComponent)
                try Data(contentsOf: resource).write(to: temporaryCopy, options: .atomic)
                let share = UIActivityViewController(activityItems: [temporaryCopy], applicationActivities: nil)
                let source: UIView = (tile?.window != nil ? tile : nil) ?? tiles
                share.popoverPresentationController?.sourceView = source
                share.popoverPresentationController?.sourceRect = source.bounds
                present(share, animated: true)
            } catch ReminderProblem.notificationsDenied {
                guard canPresentInstaller else { return }
                presentNotificationPermissionError()
            } catch {
                guard canPresentInstaller else { return }
                presentReminderError(error)
            }
        }
    }

    private var canPresentInstaller: Bool {
        view.window != nil && !isBeingDismissed && navigationController?.isBeingDismissed != true
            && presentedViewController == nil
    }

    private func presentNotificationPermissionError() {
        let alert = UIAlertController(title: String(localized: "Notifications Needed"),
                                      message: ReminderProblem.notificationsDenied.localizedDescription,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Open Settings"), style: .default) { _ in
            guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
            UIApplication.shared.open(url)
        })
        present(alert, animated: true)
    }
}

private final class WallpaperShortcutTile: UIButton {
    private static let appIcon: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let filename = (primary?["CFBundleIconFiles"] as? [String])?.first
        return filename.flatMap { UIImage(named: $0) }
    }()

    override class var layerClass: AnyClass { CAGradientLayer.self }

    static func titleFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        UIFontMetrics(forTextStyle: .headline).scaledFont(
            for: .systemFont(ofSize: 18, weight: .semibold), compatibleWith: traits)
    }

    init(name: String, color: UIColor, available: Bool) {
        super.init(frame: .zero)
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        clipsToBounds = true
        if let gradient = layer as? CAGradientLayer {
            gradient.colors = [color.cgColor, color.withAlphaComponent(0.86).cgColor]
            gradient.startPoint = CGPoint(x: 0.75, y: 1)
            gradient.endPoint = .zero
        }
        isEnabled = available
        accessibilityIdentifier = "wallpaper-shortcut-install"
        accessibilityLabel = available ? String(localized: "Install \(name)") : name
        accessibilityValue = available ? nil : String(localized: "Unavailable")

        let appIcon = UIImageView(image: Self.appIcon ?? UIImage(systemName: "checklist"))
        appIcon.tintColor = .white
        appIcon.layer.cornerRadius = 8
        appIcon.clipsToBounds = true

        let install = UILabel()
        install.font = .systemFont(ofSize: 13, weight: .semibold)
        install.text = String(localized: "Install")
        install.textColor = .white
        let arrow = UIImageView(image: UIImage(systemName: available ? "arrow.down.to.line" : "exclamationmark",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .white
        let badge = UIStackView(arrangedSubviews: available ? [arrow, install] : [arrow])
        badge.alignment = .center
        badge.spacing = 4
        badge.isLayoutMarginsRelativeArrangement = true
        badge.directionalLayoutMargins = .init(top: 0, leading: 9, bottom: 0, trailing: 9)
        badge.backgroundColor = UIColor.white.withAlphaComponent(0.17)
        badge.layer.cornerRadius = 16

        let title = UILabel()
        title.text = name
        title.font = Self.titleFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .white
        title.numberOfLines = 0
        title.lineBreakMode = .byWordWrapping

        for view in [appIcon, badge, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            appIcon.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            appIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            appIcon.widthAnchor.constraint(equalToConstant: 32),
            appIcon.heightAnchor.constraint(equalTo: appIcon.widthAnchor),
            badge.centerYAnchor.constraint(equalTo: appIcon.centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: appIcon.trailingAnchor, constant: 4),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            badge.heightAnchor.constraint(equalToConstant: 32),
            title.topAnchor.constraint(greaterThanOrEqualTo: appIcon.bottomAnchor, constant: 4),
            title.leadingAnchor.constraint(equalTo: appIcon.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: badge.trailingAnchor),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
        if !available { alpha = 0.55 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(name:color:available:)") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.72 : 1 }
    }
}
