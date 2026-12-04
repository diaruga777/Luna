import UIKit

final class ReminderAutomationSettings: UITableViewController {
    private let notifications = ReminderCompletionNotifications.shared

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Automations")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        String(localized: "In Shortcuts, choose Luna Reminders for the Notification trigger. Open Luna Reminders to catch up on completions while it was closed.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        let label = String(localized: "Completion Notifications")
        var content = cell.defaultContentConfiguration()
        content.text = label
        cell.contentConfiguration = content
        cell.selectionStyle = .none

        let toggle = UISwitch()
        toggle.isOn = notifications.isEnabled
        toggle.accessibilityLabel = label
        toggle.accessibilityIdentifier = "automation.completion-notifications"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            let enabled = toggle.isOn
            toggle.isEnabled = false
            Task {
                defer {
                    toggle.isOn = self.notifications.isEnabled
                    toggle.isEnabled = true
                }
                do { try await self.notifications.setEnabled(enabled) }
                catch { self.presentReminderError(error) }
            }
        }, for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }
}
