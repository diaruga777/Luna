import EventKit
import UIKit

struct ReminderListTemplate: Codable, Identifiable {
    struct Item: Codable {
        var title: String
        var notes: String?
        var url: URL?
        var priority: Int
        var section: Int?
    }

    let id: UUID
    var name: String
    var color: ReminderWallpaperSettings.Color
    var profile: ReminderListProfile
    var sections: [String]
    var items: [Item]
}

@MainActor
enum ReminderListTemplates {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Reminder Templates")
    private static let file = folder.appending(path: "templates.json")

    static var all: [ReminderListTemplate] { (try? load()) ?? [] }

    static func save(_ template: ReminderListTemplate) throws {
        var templates = try load()
        if let index = templates.firstIndex(where: { $0.id == template.id }) { templates[index] = template }
        else { templates.append(template) }
        try write(templates)
    }

    static func remove(_ id: UUID) throws {
        try write(load().filter { $0.id != id })
    }

    static func capture(_ list: EKCalendar, name: String, includeCompleted: Bool) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptyListName }
        let store = ReminderStore.shared
        let id = list.calendarIdentifier
        let sections = ReminderSections.items(in: id)
        let reminders = try await store.reminders(in: list)
        let items = store.reminderOrder.sorted(reminders.filter { includeCompleted || !$0.isCompleted }).map { item in
            let details = ReminderDetailsStore.shared.details(for: item.calendarItemIdentifier)
            return ReminderListTemplate.Item(title: item.title ?? "", notes: item.notes, url: item.url,
                                             priority: item.priority,
                                             section: sections.firstIndex { $0.id == details.sectionID })
        }
        var profile = ReminderListProfiles.profile(for: id)
        profile.kind = .standard
        let color = list.cgColor.map(UIColor.init(cgColor:)) ?? RemindersStyle.deepTeal
        try save(ReminderListTemplate(id: UUID(), name: name, color: .init(color), profile: profile,
                                      sections: sections.map(\.name), items: items))
    }

    private static func load() throws -> [ReminderListTemplate] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([ReminderListTemplate].self, from: Data(contentsOf: file))
    }

    private static func write(_ templates: [ReminderListTemplate]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(templates)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

final class ReminderTemplatesViewController: UITableViewController {
    private var templates = ReminderListTemplates.all
    private let didCreate: (String) -> Void

    init(didCreate: @escaping (String) -> Void) {
        self.didCreate = didCreate
        super.init(style: .insetGrouped)
        title = String(localized: "Templates")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(didCreate:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        updateEmptyState()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { templates.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let template = templates[indexPath.row]
        let cell = UITableViewCell()
        var content = UIListContentConfiguration.subtitleCell()
        content.text = template.name
        content.secondaryText = String(localized: "\(template.items.count) reminders")
        content.image = template.profile.iconImage
        content.imageProperties.tintColor = template.color.uiColor
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let template = templates[indexPath.row]
        let alert = UIAlertController(title: String(localized: "Create List"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = template.name }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Create"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do {
                let list = try ReminderStore.shared.createList(from: template, name: name)
                dismiss(animated: true) { [didCreate] in didCreate(list.calendarIdentifier) }
            } catch { presentReminderError(error) }
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let id = templates[indexPath.row].id
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, done in
            guard let self else { done(false); return }
            do {
                try ReminderListTemplates.remove(id)
                templates.removeAll { $0.id == id }
                done(true)
                tableView.reloadData()
                updateEmptyState()
            } catch {
                done(false)
                presentReminderError(error)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    private func updateEmptyState() {
        guard templates.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var content = UIContentUnavailableConfiguration.empty()
        content.image = UIImage(systemName: "square.on.square")
        content.text = String(localized: "No Templates")
        content.secondaryText = String(localized: "Save a list as a template from its options menu.")
        contentUnavailableConfiguration = content
    }
}
