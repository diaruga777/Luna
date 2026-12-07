import UIKit
import UserNotifications

final class WallpaperShortcutsViewController: UIViewController {
    private typealias Mode = ReminderWallpaperSettings.ContentMode

    private enum Shortcut: String, CaseIterable {
        // Shortcuts uses the exported filename on import.
        case newReminder = "New Reminder"
        case autoUpdateReminders = "Auto-Update Reminder Wallpaper"
        case newNote = "New Note Wallpaper"
        case newScribble = "New Scribble"
        case autoUpdateCalendar = "Auto-Update Calendar Wallpaper"
        case autoUpdateWordOfDay = "Auto-Update Word of the Day"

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
            case .autoUpdateReminders, .autoUpdateCalendar, .autoUpdateWordOfDay:
                return UIColor(red: 0.02, green: 0.48, blue: 0.25, alpha: 1)
            }
        }
    }

    private let modes = Mode.editorModes
    private let segments = UISegmentedControl(items: Mode.editorModes.map(\.label))
    private let scrollView = UIScrollView()
    private let tiles = UIStackView()
    private let caption = UILabel()
    private let permissionBanner = UIStackView()
    private let allowButton = UIButton(configuration: .filled())
    private var tileWidth: NSLayoutConstraint?
    private lazy var tilesHeight = tiles.heightAnchor.constraint(equalToConstant: WallpaperShortcutTile.minimumHeight)
    private var refreshTask: Task<Void, Never>?
    private var authorization: UNAuthorizationStatus?
    private var isInstalling = false

    private var shortcuts: [Shortcut] {
        switch modes[segments.selectedSegmentIndex] {
        case .reminders: return [.newReminder, .autoUpdateReminders]
        case .note, .scribble: return [.newNote, .newScribble]
        case .calendar: return [.autoUpdateCalendar]
        case .wordOfDay: return [.autoUpdateWordOfDay]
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

        segments.apportionsSegmentWidthsByContent = true
        segments.accessibilityIdentifier = "wallpaper-shortcut-mode"
        segments.addAction(UIAction { [weak self] _ in self?.updateShortcuts() }, for: .valueChanged)

        tiles.distribution = .fillEqually
        tiles.spacing = 10
        let tileContainer = UIView()
        tiles.translatesAutoresizingMaskIntoConstraints = false
        tileContainer.addSubview(tiles)
        NSLayoutConstraint.activate([
            tiles.topAnchor.constraint(equalTo: tileContainer.topAnchor),
            tiles.bottomAnchor.constraint(equalTo: tileContainer.bottomAnchor),
            tiles.centerXAnchor.constraint(equalTo: tileContainer.centerXAnchor),
            tilesHeight
        ])

        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .secondaryLabel
        caption.textAlignment = .center
        caption.numberOfLines = 0
        configurePermissionBanner()
        let content = UIStackView(arrangedSubviews: [segments, tileContainer, caption, permissionBanner])
        content.axis = .vertical
        content.spacing = 16
        content.setCustomSpacing(10, after: tileContainer)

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
            preferredWidth
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (self: WallpaperShortcutsViewController, _) in self.updateTileLayout()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAuthorization),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        updateShortcuts()
        refreshAuthorization()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTileHeight()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        WallpaperShortcutsDiscovery.markSeen()
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    private func messageLabel(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }

    private func configurePermissionBanner() {
        let label = messageLabel(String(localized: "You have to allow notifications to auto-update"),
                                 style: .subheadline, color: .label)
        allowButton.configuration?.title = String(localized: "Allow")
        allowButton.configuration?.baseBackgroundColor = RemindersStyle.accent
        allowButton.configuration?.baseForegroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? RemindersStyle.night : .white
        }
        allowButton.configuration?.cornerStyle = .capsule
        allowButton.configuration?.contentInsets = .init(top: 8, leading: 22, bottom: 8, trailing: 22)
        allowButton.accessibilityIdentifier = "wallpaper-shortcut-allow-notifications"
        allowButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        allowButton.addAction(UIAction { [weak self] _ in self?.allowNotifications() }, for: .primaryActionTriggered)

        permissionBanner.axis = .vertical
        permissionBanner.alignment = .center
        permissionBanner.spacing = 12
        permissionBanner.isLayoutMarginsRelativeArrangement = true
        permissionBanner.directionalLayoutMargins = .init(top: 14, leading: 14, bottom: 14, trailing: 14)
        permissionBanner.backgroundColor = .secondarySystemGroupedBackground
        permissionBanner.layer.cornerCurve = .continuous
        permissionBanner.layer.cornerRadius = 16
        permissionBanner.addArrangedSubview(label)
        permissionBanner.addArrangedSubview(allowButton)
        label.widthAnchor.constraint(equalTo: permissionBanner.layoutMarginsGuide.widthAnchor).isActive = true
    }

    @objc private func refreshAuthorization() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard let self, !Task.isCancelled, authorization != status else { return }
            authorization = status
            updateShortcuts()
        }
    }

    private func allowNotifications() {
        allowButton.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            defer {
                allowButton.isEnabled = true
                refreshAuthorization()
            }
            do {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                guard canPresentInstaller else { return }
                switch status {
                case .notDetermined, .provisional:
                    try await ReminderChangeNotifications.requestNotificationAccess(explicit: true)
                case .authorized:
                    break
                default:
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        await UIApplication.shared.open(url)
                    }
                }
            } catch ReminderProblem.notificationsDenied {
                // The tile stays disabled if the user declines the system prompt.
            } catch {
                if canPresentInstaller { presentReminderError(error) }
            }
        }
    }

    private func updateShortcuts() {
        tiles.arrangedSubviews.forEach { $0.removeFromSuperview() }
        caption.text = shortcuts == [.autoUpdateWordOfDay]
            ? String(localized: "Coming soon")
            : String(localized: "Install shortcuts to set your wallpaper automatically")
        for shortcut in shortcuts {
            let tile = WallpaperShortcutTile(name: shortcut.rawValue, color: shortcut.color,
                                             available: shortcut.resource != nil)
            if shortcut.requiresNotifications && authorization != .authorized {
                tile.isEnabled = false
                tile.accessibilityValue = String(localized: "Notifications Needed")
            }
            tile.addAction(UIAction { [weak self] _ in self?.install(shortcut) }, for: .primaryActionTriggered)
            tiles.addArrangedSubview(tile)
        }
        permissionBanner.isHidden = authorization == nil || authorization == .authorized
            || !shortcuts.contains(where: \.requiresNotifications)
        updateTileLayout()
    }

    private func updateTileLayout() {
        guard let container = tiles.superview else { return }
        let stackVertically = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        tiles.axis = stackVertically ? .vertical : .horizontal
        tileWidth?.isActive = false
        let singleColumnTile = !stackVertically && tiles.arrangedSubviews.count == 1
        let width = tiles.widthAnchor.constraint(equalTo: container.widthAnchor,
                                                 multiplier: singleColumnTile ? 0.5 : 1,
                                                 constant: singleColumnTile ? -tiles.spacing / 2 : 0)
        width.isActive = true
        tileWidth = width
        updateTileHeight()
    }

    private func updateTileHeight() {
        guard let container = tiles.superview else { return }
        let vertical = tiles.axis == .vertical
        let width = vertical ? container.bounds.width : (container.bounds.width - tiles.spacing) / 2
        guard width > 24 else { return }
        let displayedShortcuts = shortcuts == [.autoUpdateWordOfDay]
            ? shortcuts : Shortcut.allCases.filter { $0 != .autoUpdateWordOfDay }
        let height = WallpaperShortcutTile.height(for: displayedShortcuts.map(\.rawValue), width: width,
                                                  traits: traitCollection)
        let count = CGFloat(vertical ? tiles.arrangedSubviews.count : 1)
        let stackHeight = count * height + (count - 1) * tiles.spacing
        if tilesHeight.constant != stackHeight { tilesHeight.constant = stackHeight }
    }

    private func install(_ shortcut: Shortcut) {
        guard !isInstalling, let resource = shortcut.resource else { return }
        isInstalling = true

        Task { [weak self] in
            guard let self else { return }
            defer { isInstalling = false }
            do {
                if shortcut.requiresNotifications {
                    try await ReminderChangeNotifications.setEnabled(true, requireExplicitPermission: true)
                }
                guard canPresentInstaller else { return }

                let files = FileManager.default
                let temporaryCopy = files.temporaryDirectory.appendingPathComponent(resource.lastPathComponent)
                if files.fileExists(atPath: temporaryCopy.path) {
                    try files.removeItem(at: temporaryCopy)
                }
                try files.copyItem(at: resource, to: temporaryCopy)
                // iOS hands the signed file to Shortcuts for import confirmation.
                guard await UIApplication.shared.open(temporaryCopy) else {
                    throw ReminderProblem.shortcutOpenFailed
                }
            } catch ReminderProblem.notificationsDenied {
                refreshAuthorization()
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
}

private final class WallpaperShortcutTile: UIButton {
    static let minimumHeight: CGFloat = 104
    private static let iconSize: CGFloat = 46
    private static let verticalInsets: CGFloat = 10
    private static let horizontalInsets: CGFloat = 12
    private static let titleSpacing: CGFloat = 6

    private static func titleFont(for traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 16, weight: .semibold), compatibleWith: traits)
    }

    static func height(for names: [String], width: CGFloat, traits: UITraitCollection) -> CGFloat {
        let title = UILabel()
        title.font = titleFont(for: traits)
        title.numberOfLines = 0
        title.lineBreakMode = .byWordWrapping
        let titleWidth = width - 2 * horizontalInsets
        let titleHeight = names.map { name in
            title.text = name
            return title.sizeThatFits(CGSize(width: titleWidth, height: .greatestFiniteMagnitude)).height
        }.max() ?? 0
        return max(minimumHeight, ceil(titleHeight) + iconSize + 2 * verticalInsets + titleSpacing)
    }

    private static let appIcon: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let filename = (primary?["CFBundleIconFiles"] as? [String])?.first
        return filename.flatMap { UIImage(named: $0) }
    }()

    override class var layerClass: AnyClass { CAGradientLayer.self }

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
        appIcon.contentMode = .scaleAspectFit
        appIcon.layer.cornerRadius = 11
        appIcon.clipsToBounds = true

        let arrow = UIImageView(image: UIImage(systemName: available ? "arrow.down.to.line" : "exclamationmark",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)))
        arrow.tintColor = .white
        arrow.contentMode = .center
        arrow.backgroundColor = UIColor.white.withAlphaComponent(0.17)
        arrow.layer.cornerRadius = 18

        let title = UILabel()
        title.text = name
        title.font = Self.titleFont(for: traitCollection)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .white
        title.numberOfLines = 0
        title.lineBreakMode = .byWordWrapping

        for view in [appIcon, arrow, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            appIcon.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInsets),
            appIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInsets),
            appIcon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            appIcon.heightAnchor.constraint(equalTo: appIcon.widthAnchor),
            arrow.centerYAnchor.constraint(equalTo: appIcon.centerYAnchor),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInsets),
            arrow.widthAnchor.constraint(equalToConstant: 36),
            arrow.heightAnchor.constraint(equalTo: arrow.widthAnchor),
            title.topAnchor.constraint(greaterThanOrEqualTo: appIcon.bottomAnchor, constant: Self.titleSpacing),
            title.leadingAnchor.constraint(equalTo: appIcon.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: arrow.trailingAnchor),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInsets)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(name:color:available:)") }

    override var isEnabled: Bool {
        didSet { updateOpacity() }
    }

    override var isHighlighted: Bool {
        didSet { updateOpacity() }
    }

    private func updateOpacity() {
        if !isEnabled { alpha = 0.48 }
        else { alpha = isHighlighted ? 0.72 : 1 }
    }
}
