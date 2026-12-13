import UIKit

final class ReminderGroupEditor: UITableViewController {
    private let name = ReminderForm.field(placeholder: String(localized: "Group name"), id: "group-name")
    private let original: ReminderGroup?
    private let lists = ReminderStore.shared.lists
    private var selected: Set<String>

    init(group: ReminderGroup? = nil) {
        original = group
        selected = Set(group?.listIDs ?? [])
        super.init(style: .insetGrouped)
        name.text = group?.name
        title = group == nil ? String(localized: "New Group") : String(localized: "Edit Group")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(group:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
    }

    override func numberOfSections(in tableView: UITableView) -> Int { original == nil ? 2 : 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 1 ? lists.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? String(localized: "Lists") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        switch indexPath.section {
        case 0:
            name.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(name)
            let guide = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: guide.leadingAnchor), name.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                name.topAnchor.constraint(equalTo: guide.topAnchor), name.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
            ])
            cell.selectionStyle = .none
        case 1:
            let list = lists[indexPath.row]
            cell.textLabel?.text = list.title
            cell.detailTextLabel?.text = list.source.title
            cell.accessoryType = selected.contains(list.calendarIdentifier) ? .checkmark : .none
        default:
            cell.textLabel?.text = String(localized: "Remove Group")
            cell.textLabel?.textColor = .systemRed
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 1:
            let id = lists[indexPath.row].calendarIdentifier
            if selected.remove(id) == nil { selected.insert(id) }
            tableView.reloadRows(at: [indexPath], with: .none)
        case 2:
            guard let original else { return }
            do {
                try ReminderGroups.delete([original.id])
                dismiss(animated: true)
            } catch { presentReminderError(error) }
        default:
            break
        }
    }

    private func save() {
        do {
            let available = lists.map(\.calendarIdentifier).filter(selected.contains)
            let ids = original?.retainingOrder(of: available) ?? available
            try ReminderGroups.save(name: name.text ?? "", listIDs: ids, editing: original?.id)
            dismiss(animated: true)
        } catch { presentReminderError(error) }
    }
}
