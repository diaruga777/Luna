import UIKit

final class ReminderAutomationSettings: UITableViewController {
    private let notifications = ReminderCompletionNotifications.shared

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Automations")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return String(localized: "In Shortcuts on iOS 27, choose Luna Reminders for the Notification trigger and filter for Luna.reminders.changed.")
        }
        return String(localized: "For completion-only automations, filter for Luna.reminders.reminder.completed.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let changes = indexPath.section == 0
        let cell = UITableViewCell()
        let label = changes ? String(localized: "Change Notifications") : String(localized: "Completion Notifications")
        var content = cell.defaultContentConfiguration()
        content.text = label
        cell.contentConfiguration = content
        cell.selectionStyle = .none

        let toggle = UISwitch()
        toggle.isOn = changes ? ReminderChangeNotifications.isEnabled : notifications.isEnabled
        toggle.accessibilityLabel = label
        toggle.accessibilityIdentifier = changes ? "automation.change-notifications" : "automation.completion-notifications"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            let enabled = toggle.isOn
            toggle.isEnabled = false
            Task {
                defer {
                    toggle.isOn = changes ? ReminderChangeNotifications.isEnabled : self.notifications.isEnabled
                    toggle.isEnabled = true
                }
                do {
                    if changes { try await ReminderChangeNotifications.setEnabled(enabled) }
                    else { try await self.notifications.setEnabled(enabled) }
                } catch {
                    self.presentReminderError(error)
                }
            }
        }, for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }
}
