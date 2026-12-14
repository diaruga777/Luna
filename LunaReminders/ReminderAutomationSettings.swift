import UIKit

final class ReminderAutomationSettings: UITableViewController {
    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Automations")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        Self.instructions(for: ReminderWallpaperSettings.load()?.mode ?? .reminders)
    }

    static func instructions(for mode: ReminderWallpaperSettings.ContentMode) -> String {
        let title = mode == .wordOfDay
            ? ReminderChangeNotifications.wordOfDayTitle : ReminderChangeNotifications.title
        return String(localized: "In Shortcuts on iOS 27, choose Luna Wallpaper for the Notification trigger and filter for “\(title)”.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        let label = String(localized: "Change Notifications")
        var content = cell.defaultContentConfiguration()
        content.text = label
        cell.contentConfiguration = content
        cell.selectionStyle = .none

        cell.accessoryView = makeChangeNotificationsSwitch()
        return cell
    }
}

extension UIViewController {
    func makeChangeNotificationsSwitch() -> UISwitch {
        let label = String(localized: "Change Notifications")
        let toggle = UISwitch()
        toggle.isOn = ReminderChangeNotifications.isEnabled
        toggle.accessibilityLabel = label
        toggle.accessibilityIdentifier = "automation.change-notifications"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            let enabled = toggle.isOn
            toggle.isEnabled = false
            Task {
                defer {
                    toggle.isOn = ReminderChangeNotifications.isEnabled
                    toggle.isEnabled = true
                }
                do {
                    try await ReminderChangeNotifications.setEnabled(enabled)
                } catch {
                    self.presentReminderError(error)
                }
            }
        }, for: .valueChanged)
        return toggle
    }
}
