import SwiftUI
import UIKit
import UserNotifications

class WallpaperShortcutsViewController: UIViewController {
    private typealias Mode = ReminderWallpaperSettings.ContentMode

    static let icon: UIImage? = {
        guard let source = UIImage(named: "ShortcutsAppIcon.png") else { return UIImage(systemName: "square.stack.fill") }
        let bounds = CGRect(x: 0, y: 0, width: 68, height: 68)
        return UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIBezierPath(roundedRect: bounds, cornerRadius: 15).addClip()
            source.draw(in: bounds)
        }
    }()

    private enum Shortcut: String {
        case newReminder = "New Reminder"
        case autoUpdateReminders = "Auto-Update Reminder Wallpaper"
        case newNote = "New Note Wallpaper"
        case newScribble = "New Scribble"
        case autoUpdateCalendar = "Auto-Update Calendar Wallpaper"
        case closeCalendar = "Refresh Calendar Wallpaper"
        case autoUpdateWordOfDay = "Auto-Update Word of the Day"

        var resource: URL? { Bundle.main.url(forResource: rawValue, withExtension: "shortcut") }

        // Only these signed files contain a WFNotificationTrigger.
        var hasBundledAutomation: Bool {
            self == .autoUpdateReminders || self == .autoUpdateCalendar
        }

        var requiresNotifications: Bool {
            if #available(iOS 27, *), self == .autoUpdateWordOfDay { return true }
            return hasBundledAutomation
        }

        var title: String {
            switch self {
            case .closeCalendar: String(localized: "When Calendar Closes")
            case .autoUpdateCalendar, .autoUpdateReminders: String(localized: "Auto-Update")
            case .autoUpdateWordOfDay: String(localized: "Midnight Update")
            default: rawValue
            }
        }

        var purpose: String {
            switch self {
            case .newReminder: String(localized: "Add a reminder and refresh your Lock Screen.")
            case .newNote: String(localized: "Type a Lock Screen note.")
            case .newScribble: String(localized: "Draw a Lock Screen note.")
            case .autoUpdateCalendar: String(localized: "Refresh when events change or end.")
            case .autoUpdateReminders: String(localized: "Refresh when your list changes.")
            case .autoUpdateWordOfDay: String(localized: "Show a new entry each day.")
            case .closeCalendar: String(localized: "Optional · Refresh on exit.")
            }
        }

        var color: UIColor {
            switch self {
            case .closeCalendar: return .systemIndigo
            case .newReminder: return UIColor(red: 0.05, green: 0.39, blue: 0.81, alpha: 1)
            case .newNote: return UIColor(red: 0.65, green: 0.21, blue: 0.55, alpha: 1)
            case .newScribble: return UIColor(red: 0.78, green: 0.21, blue: 0.28, alpha: 1)
            case .autoUpdateReminders, .autoUpdateCalendar, .autoUpdateWordOfDay:
                return UIColor(red: 0.02, green: 0.48, blue: 0.25, alpha: 1)
            }
        }

        var instructions: String? {
            switch self {
            case .closeCalendar:
                let app = String(localized: "Calendar")
                return String(localized: "After adding the shortcut, go to Automation in Shortcuts. Tap +, choose App, then select \(app). Choose Is Closed only and Run Immediately. Tap Next and pick \(rawValue).")
            case .autoUpdateCalendar, .autoUpdateReminders, .autoUpdateWordOfDay:
                if #available(iOS 27, *) {
                    let title = self == .autoUpdateWordOfDay ? ReminderChangeNotifications.wordOfDayTitle : ReminderChangeNotifications.title
                    return String(localized: "In Shortcuts, use the Notification trigger for Luna Wallpaper. Filter by title “\(title)” and run \(rawValue).")
                }
                if self == .autoUpdateWordOfDay {
                    return String(localized: "After adding the shortcut, create a Time of Day automation in Shortcuts. Choose midnight, Daily and Run Immediately, then pick \(rawValue).")
                }
                return String(localized: "Tap a Luna update notification, then run \(rawValue) in Shortcuts. Automatic notification triggers require iOS 27.")
            default: return nil
            }
        }
    }

    private let tiles = UIStackView()
    var mode: ReminderWallpaperSettings.ContentMode {
        didSet {
            guard mode != oldValue, isViewLoaded else { return }
            reloadShortcuts()
            if view.window != nil { WallpaperShortcutsDiscovery.markSeen(for: mode) }
        }
    }
    private let finish: (() -> Void)?
    private let permission = UIButton()
    private var refreshTask: Task<Void, Never>?
    private var authorization: UNAuthorizationStatus?
    private var isInstalling = false

    private var shortcuts: [Shortcut] {
        switch mode {
        case .reminders: [.autoUpdateReminders, .newReminder]
        case .note, .scribble: [.newNote, .newScribble]
        case .calendar: [.autoUpdateCalendar, .closeCalendar]
        case .wordOfDay: [.autoUpdateWordOfDay]
        }
    }

    init(mode: ReminderWallpaperSettings.ContentMode, finish: (() -> Void)? = nil) {
        self.mode = mode
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        scroll.addSubview(stack)
        addHeader(to: stack)
        tiles.spacing = 10
        tiles.distribution = .fillEqually
        tiles.adaptToTextSize()
        stack.addArrangedSubview(tiles)
        permission.contentHorizontalAlignment = .leading
        permission.isHidden = true
        permission.accessibilityIdentifier = "wallpaper-shortcut-allow-notifications"
        permission.addAction(UIAction { [weak self] _ in self?.requestAccess() }, for: .primaryActionTriggered)
        stack.addArrangedSubview(permission)
        addFooter(to: stack)
        reloadShortcuts()

        let guide = view.safeAreaLayoutGuide
        var bottom = guide.bottomAnchor
        if let finish {
            var config = UIButton.Configuration.filled()
            config.title = String(localized: "Continue")
            config.buttonSize = .large
            config.cornerStyle = .capsule
            config.baseBackgroundColor = RemindersStyle.accent
            config.baseForegroundColor = UIColor { $0.userInterfaceStyle == .dark ? RemindersStyle.night : .white }
            let button = UIButton(configuration: config, primaryAction: UIAction { _ in finish() })
            button.translatesAutoresizingMaskIntoConstraints = false
            button.accessibilityIdentifier = "wallpaper-continue"
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
                button.widthAnchor.constraint(equalTo: stack.widthAnchor),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
                button.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16)
            ])
            bottom = button.topAnchor
        }
        let width = stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: guide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom, constant: -8),
            scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460), width
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAuthorization),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func addHeader(to stack: UIStackView) {
        let icon = UIImageView(image: Self.icon)
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 68).isActive = true
        stack.addArrangedSubview(icon)
        let heading = UILabel()
        heading.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .bold))
        heading.text = String(localized: "\(mode.displayName) Shortcuts")
        heading.numberOfLines = 0
        heading.adjustsFontForContentSizeCategory = true
        heading.textAlignment = .center
        heading.accessibilityTraits.insert(.header)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(26, after: heading)
    }

    func addFooter(to stack: UIStackView) {}

    private func reloadShortcuts() {
        tiles.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for shortcut in shortcuts {
            let button = WallpaperShortcutTile(name: shortcut.rawValue, color: shortcut.color,
                                               available: shortcut.resource != nil)
            button.accessibilityHint = shortcut.purpose
            button.addAction(UIAction { [weak self] _ in self?.choose(shortcut) }, for: .primaryActionTriggered)
            tiles.addArrangedSubview(button)
        }
        refreshAuthorization()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        WallpaperShortcutsDiscovery.markSeen(for: mode)
    }

    private func card(_ title: String, _ detail: String, _ symbol: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemGroupedBackground
        config.baseForegroundColor = .label
        config.background.cornerRadius = 20
        config.cornerStyle = .fixed
        config.title = title
        config.titleAlignment = .leading
        config.titleLineBreakMode = .byWordWrapping
        config.subtitle = detail
        config.subtitleLineBreakMode = .byWordWrapping
        config.titlePadding = 4
        config.titleTextAttributesTransformer = .init { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .headline)
            return attributes
        }
        config.subtitleTextAttributesTransformer = .init { attributes in
            var attributes = attributes
            attributes.foregroundColor = .secondaryLabel
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 23))
        config.imageColorTransformer = .init { _ in RemindersStyle.accent }
        config.imagePadding = 16
        config.imageReservation = 30
        config.contentInsets = .init(top: 17, leading: 18, bottom: 17, trailing: 48)
        return config
    }

    @objc private func refreshAuthorization() {
        refreshTask?.cancel()
        guard shortcuts.contains(where: \.requiresNotifications) else {
            permission.isHidden = true
            return
        }
        refreshTask = Task { [weak self] in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard let self, !Task.isCancelled else { return }
            authorization = status
            permission.isHidden = status == .authorized
            let title = status == .denied ? String(localized: "Open Notification Settings") : String(localized: "Allow Notifications")
            var config = card(title, String(localized: "Luna uses quiet notifications to trigger updates."), "bell.badge")
            config.contentInsets.trailing = 16
            config.baseBackgroundColor = RemindersStyle.accent.withAlphaComponent(0.09)
            permission.configuration = config
        }
    }

    private func requestAccess() {
        Task { [weak self] in
            guard let self else { return }
            defer { refreshAuthorization() }
            do {
                if authorization == .denied, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    await UIApplication.shared.open(url)
                } else {
                    try await ReminderChangeNotifications.requestNotificationAccess(explicit: true)
                }
            } catch ReminderProblem.notificationsDenied {
                // Setup stays optional.
            } catch { presentReminderError(error) }
        }
    }

    private func choose(_ shortcut: Shortcut) {
        if shortcut.requiresNotifications && authorization == .denied {
            requestAccess()
            return
        }
        if #available(iOS 27, *), shortcut.hasBundledAutomation {
            let guide = WallpaperAutomationGuide { [weak self] in
                self?.dismiss(animated: true) { self?.install(shortcut) }
            }
            let controller = UIHostingController(rootView: guide)
            if let sheet = controller.sheetPresentationController {
                sheet.detents = [.custom { context in
                    context.containerTraitCollection.preferredContentSizeCategory.isAccessibilityCategory
                        ? nil : min(536, context.maximumDetentValue)
                }, .large()]
                sheet.prefersGrabberVisible = true
            }
            present(controller, animated: true)
            return
        }
        guard let message = shortcut.instructions else { install(shortcut); return }
        let alert = UIAlertController(title: shortcut.title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Add Shortcut"), style: .default) { [weak self] _ in
            self?.install(shortcut)
        })
        present(alert, animated: true)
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
                guard view.window != nil, navigationController?.topViewController === self else { return }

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
                guard view.window != nil, navigationController?.topViewController === self else { return }
                presentReminderError(error)
            }
        }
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
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight),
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
