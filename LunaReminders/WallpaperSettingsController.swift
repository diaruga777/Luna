import UIKit

final class WallpaperSettingsController: WallpaperShortcutsViewController {
    var onSelect: ((ReminderWallpaperSettings.ContentMode) -> Void)?
    private let grid = UIStackView()
    private let automations = UIStackView()
    private let instructions = UILabel()
    private lazy var toggle = makeChangeNotificationsSwitch()

    override var mode: ReminderWallpaperSettings.ContentMode {
        didSet {
            if isViewLoaded, mode != oldValue { updateSelection() }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Settings")
        navigationItem.backButtonDisplayMode = .minimal
        let about = UIBarButtonItem(image: UIImage(systemName: "info.circle"), primaryAction: UIAction { [weak self] _ in
            let detail = WallpaperAboutViewController()
            detail.hidesBottomBarWhenPushed = true
            self?.navigationController?.pushViewController(detail, animated: true)
        })
        about.accessibilityLabel = String(localized: "About")
        navigationItem.rightBarButtonItem = about
        NotificationCenter.default.addObserver(self, selector: #selector(refreshToggle),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshToggle()
    }

    @objc private func refreshToggle() {
        toggle.isOn = ReminderChangeNotifications.isEnabled
    }

    override func didEnableNotifications() {
        refreshToggle()
    }

    private func updateSelection() {
        WallpaperTypePicker.populate(grid, selected: mode) { [weak self] selection in
            guard let self, selection != self.mode else { return }
            self.onSelect?(selection)
        }
        automations.isHidden = !usesNotificationTrigger
        instructions.text = ReminderAutomationSettings.instructions(for: mode)
    }

    override func addHeader(to stack: UIStackView) {
        stack.addArrangedSubview(heading(String(localized: "Wallpaper Type")))
        grid.axis = .vertical
        grid.spacing = 10
        stack.addArrangedSubview(grid)
        stack.setCustomSpacing(24, after: grid)
        stack.addArrangedSubview(heading(String(localized: "Set up Shortcuts")))
        updateSelection()
    }

    override func addFooter(to stack: UIStackView) {
        automations.axis = .vertical
        automations.spacing = stack.spacing
        stack.addArrangedSubview(automations)
        automations.addArrangedSubview(heading(String(localized: "Automations")))
        let label = UILabel()
        label.text = toggle.accessibilityLabel
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        let row = UIStackView(arrangedSubviews: [label, toggle])
        row.spacing = 12
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
        row.backgroundColor = .secondarySystemGroupedBackground
        row.layer.cornerRadius = 18
        row.layer.cornerCurve = .continuous
        automations.addArrangedSubview(row)
        instructions.font = .preferredFont(forTextStyle: .footnote)
        instructions.adjustsFontForContentSizeCategory = true
        instructions.numberOfLines = 0
        instructions.textColor = .secondaryLabel
        automations.addArrangedSubview(instructions)
    }

    private func heading(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.accessibilityTraits.insert(.header)
        return label
    }
}
