import UIKit

final class WallpaperSettingsController: UITableViewController {
    var onSelect: ((ReminderWallpaperSettings.ContentMode) -> Void)?
    private let indicator = WallpaperShortcutsIndicator(image: WallpaperShortcutsViewController.icon)
    private let glow = WallpaperShortcutsGlow()
    var mode: ReminderWallpaperSettings.ContentMode = .reminders

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Settings")
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(updateBadge),
                                               name: WallpaperShortcutsDiscovery.didUpdate, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateBadge()
    }

    @objc private func updateBadge() {
        indicator.showsBadge = !WallpaperShortcutsDiscovery.hasSeen(mode)
        glow.isHighlighted = indicator.showsBadge
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 1 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        content.imageProperties.tintColor = RemindersStyle.accent
        content.imageProperties.reservedLayoutSize = CGSize(width: 30, height: 30)
        switch (indexPath.section, indexPath.row) {
        case (0, _):
            content.text = String(localized: "Wallpaper Type")
            content.secondaryText = mode.displayName
            content.image = UIImage(systemName: mode.symbol)
            content.imageProperties.tintColor = mode.tint
            cell.accessibilityIdentifier = "wallpaper-type"
        case (1, 0):
            content.text = String(localized: "Shortcuts")
            content.image = UIImage(systemName: "square.fill")?.withTintColor(.clear, renderingMode: .alwaysOriginal)
            cell.accessibilityIdentifier = "wallpaper-shortcuts"
            if indicator.showsBadge { cell.accessibilityValue = String(localized: "New") }
        case (1, _):
            content.text = String(localized: "Automations")
            content.image = UIImage(systemName: "bell.badge")
        default:
            content.text = String(localized: "About")
            content.image = UIImage(systemName: "info.circle")
        }
        cell.accessoryType = .disclosureIndicator
        cell.contentConfiguration = content
        if indexPath == IndexPath(row: 0, section: 1) {
            for item in [glow, indicator] {
                item.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(item)
                NSLayoutConstraint.activate([
                    item.centerXAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor, constant: 15),
                    item.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                    item.widthAnchor.constraint(equalToConstant: item === glow ? 36 : 27),
                    item.heightAnchor.constraint(equalTo: item.widthAnchor)
                ])
            }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let detail: UIViewController
        switch (indexPath.section, indexPath.row) {
        case (0, _):
            detail = WallpaperTypePicker(selected: mode) { [weak self] selected in
                guard let self else { return }
                if selected != mode { onSelect?(selected) }
                navigationController?.popViewController(animated: true)
            }
        case (1, 0): detail = WallpaperShortcutsViewController(mode: mode)
        case (1, _): detail = ReminderAutomationSettings()
        default: detail = WallpaperAboutViewController()
        }
        detail.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(detail, animated: true)
    }
}
