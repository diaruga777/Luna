import EventKit
import UIKit

struct ReminderSmartList: Codable, Equatable, Identifiable {
    enum Schedule: String, CaseIterable, Codable {
        case any, today, upcoming, unscheduled

        var label: String {
            switch self {
            case .any: String(localized: "Any Date")
            case .today: String(localized: "Today and Overdue")
            case .upcoming: String(localized: "Scheduled")
            case .unscheduled: String(localized: "No Date")
            }
        }
    }

    var id = UUID().uuidString
    var name = ""
    var schedule = Schedule.any
    var tag = ""
    var flagged = false
    var urgent = false
    var highPriority = false

    func includes(_ item: EKReminder, details: ReminderDetails, endOfToday: Date) -> Bool {
        guard !item.isCompleted,
              !flagged || details.isFlagged,
              !urgent || details.alarmID != nil,
              !highPriority || (1...4).contains(item.priority),
              tag.isEmpty || details.tags.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame })
        else { return false }
        let due = ReminderDue(item.dueDateComponents)?.date
        switch schedule {
        case .any: return true
        case .today: return due.map { $0 < endOfToday } ?? false
        case .upcoming: return due != nil
        case .unscheduled: return due == nil
        }
    }
}

@MainActor
enum ReminderSmartLists {
    private static let key = "reminders.smartLists"

    static var all: [ReminderSmartList] { (try? load()) ?? [] }

    static func save(_ list: ReminderSmartList) throws {
        var lists = try load()
        if let index = lists.firstIndex(where: { $0.id == list.id }) { lists[index] = list }
        else { lists.append(list) }
        try write(lists)
    }

    static func delete(_ id: String) throws {
        try write(load().filter { $0.id != id })
    }

    private static func load() throws -> [ReminderSmartList] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([ReminderSmartList].self, from: data)
    }

    private static func write(_ lists: [ReminderSmartList]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(lists), forKey: key)
        ReminderChangeNotifications.committed(.smartListChanged)
    }
}

final class ReminderSmartListEditor: UIViewController {
    private let form = ReminderForm()
    private let name = ReminderForm.field(placeholder: String(localized: "Smart list name"), id: "smart-list-name")
    private let tag = ReminderForm.field(placeholder: String(localized: "Any Tag"), id: "smart-list-tag")
    private let schedule = ReminderForm.MenuButton(String(localized: "Date"), id: "smart-list-schedule")
    private let flagged = UISwitch()
    private let urgent = UISwitch()
    private let priority = UISwitch()
    private var list: ReminderSmartList
    private let editingList: Bool
    private let didSave: (ReminderSmartList?) -> Void

    init(list: ReminderSmartList? = nil, didSave: @escaping (ReminderSmartList?) -> Void) {
        self.list = list ?? ReminderSmartList()
        editingList = list != nil
        self.didSave = didSave
        super.init(nibName: nil, bundle: nil)
        title = editingList ? String(localized: "Edit Smart List") : String(localized: "New Smart List")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(list:didSave:)") }

    override func loadView() { view = form }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
        name.text = list.name
        tag.text = list.tag
        flagged.isOn = list.flagged
        urgent.isOn = list.urgent
        priority.isOn = list.highPriority
        form.add(String(localized: "Name"), name)
        form.add(row: ReminderForm.selectorPanel(schedule))
        form.add(String(localized: "Tag"), tag)
        form.add(row: ReminderForm.toggle(String(localized: "Flagged"), control: flagged, id: "smart-list-flagged"))
        form.add(row: ReminderForm.toggle(String(localized: "Urgent"), control: urgent, id: "smart-list-urgent"))
        form.add(row: ReminderForm.toggle(String(localized: "High Priority"), control: priority, id: "smart-list-priority"))
        if editingList {
            var config = UIButton.Configuration.tinted()
            config.title = String(localized: "Delete Smart List")
            config.baseForegroundColor = .systemRed
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.delete() })
            form.add(row: button)
        }
        updateScheduleMenu()
    }

    private func updateScheduleMenu() {
        schedule.value = list.schedule.label
        schedule.menu = UIMenu(children: ReminderSmartList.Schedule.allCases.map { value in
            UIAction(title: value.label, state: list.schedule == value ? .on : .off) { [weak self] _ in
                self?.list.schedule = value
                self?.updateScheduleMenu()
            }
        })
    }

    private func save() {
        list.name = (name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        list.tag = (tag.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        list.flagged = flagged.isOn
        list.urgent = urgent.isOn
        list.highPriority = priority.isOn
        do {
            guard !list.name.isEmpty else { throw ReminderProblem.emptyListName }
            try ReminderSmartLists.save(list)
            didSave(list)
            dismiss(animated: true)
        } catch { presentReminderError(error) }
    }

    private func delete() {
        do {
            try ReminderSmartLists.delete(list.id)
            didSave(nil)
            dismiss(animated: true)
        } catch { presentReminderError(error) }
    }
}
