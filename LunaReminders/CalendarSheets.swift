import EventKit
import UIKit

final class CalendarSources: UITableViewController {
    private weak var workspace: CalendarWorkspace?
    private let agenda: CalendarAgenda
    private var sources: [(EKSource, [EKCalendar])] = []
    private var collapsed = Set<Int>()
    private var otherCalendars: [EKCalendar] = []
    private var other: Int { sources.count }

    init(workspace: CalendarWorkspace) {
        self.workspace = workspace
        self.agenda = workspace.agenda
        super.init(style: .insetGrouped)
        title = String(localized: "Calendars")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let style = UIButton(type: .system)
        style.setTitle(CalendarStyle.current.rawValue, for: .normal)
        style.accessibilityLabel = String(localized: "Calendar Style")
        style.accessibilityValue = CalendarStyle.current.rawValue
        style.showsMenuAsPrimaryAction = true
        style.menu = CalendarStyle.menu { [weak self, weak workspace] in
            self?.dismiss(animated: true) { workspace?.showCalendar() }
        }
        style.sizeToFit()
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: style)
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "calendar-sheet-close"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 58
        loadSources()
    }

    private func loadSources() {
        let calendars = agenda.calendars
        otherCalendars = calendars.filter { $0.type == .birthday || $0.isSubscribed }
        sources = agenda.store.sources.compactMap { source in
            let items = calendars.filter { $0.source.sourceIdentifier == source.sourceIdentifier && $0.type != .birthday && !$0.isSubscribed }
            return items.isEmpty ? nil : (source, items)
        }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { other + 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if collapsed.contains(section) { return 0 }
        if section < other { return sources[section].1.count }
        if section == other { return otherCalendars.count + 1 }
        return section == other + 1 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section <= other ? 54 : 28
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section <= other else { return nil }
        var config = UIButton.Configuration.plain()
        config.title = section == other ? String(localized: "Other") : sources[section].0.title
        config.image = UIImage(systemName: collapsed.contains(section) ? "chevron.right" : "chevron.down")
        config.imagePlacement = .trailing
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = .init(top: 8, leading: 30, bottom: 4, trailing: 34)
        config.titleTextAttributesTransformer = .init { attributes in
            var result = attributes
            result.font = .preferredFont(forTextStyle: .headline)
            return result
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            if !collapsed.insert(section).inserted { collapsed.remove(section) }
            tableView.reloadSections(IndexSet(integer: section), with: .automatic)
        })
        button.contentHorizontalAlignment = .fill
        return button
    }

    private func calendar(at path: IndexPath) -> EKCalendar? {
        if path.section < other { return sources[path.section].1[path.row] }
        return path.row < otherCalendars.count ? otherCalendars[path.row] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.directionalLayoutMargins.top = 15
        content.directionalLayoutMargins.bottom = 15
        if path.section <= other {
            let item = calendar(at: path)
            let visible = item.map { !agenda.hidden.contains($0.calendarIdentifier) } ?? (agenda.showReminders && ReminderStore.authorization == .fullAccess)
            content.image = UIImage(systemName: visible ? "checkmark.circle.fill" : "circle")
            content.imageProperties.tintColor = item?.cgColor.map(UIColor.init(cgColor:)) ?? .systemBlue
            content.imageProperties.preferredSymbolConfiguration = .init(pointSize: 25)
            content.text = item?.title ?? String(localized: "Scheduled Reminders")
            if visible { cell.accessibilityTraits.insert(.selected) }
            if let item {
                if item.isSubscribed { content.secondaryText = String(localized: "Subscribed") }
                else if !item.allowsContentModifications { content.secondaryText = String(localized: "Read Only") }
                cell.accessoryType = .detailButton
            }
        } else if path.section == other + 1 {
            let declined = path.row == 0
            content.text = declined ? String(localized: "Show Declined Events") : String(localized: "Show Completed Reminders")
            let toggle = UISwitch()
            toggle.isOn = declined ? agenda.showDeclined : agenda.showCompleted
            toggle.accessibilityLabel = content.text
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, let toggle else { return }
                if declined { agenda.showDeclined = toggle.isOn }
                else { agenda.showCompleted = toggle.isOn }
                workspace?.reload()
            }, for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        } else {
            content.text = String(localized: "Add Calendar")
            content.image = UIImage(systemName: "calendar.badge.plus")
            content.imageProperties.tintColor = .label
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == other + 2 { chooseSource(); return }
        guard path.section <= other else { return }
        if let calendar = calendar(at: path) {
            let id = calendar.calendarIdentifier
            if !agenda.hidden.insert(id).inserted { agenda.hidden.remove(id) }
        } else {
            if ReminderStore.authorization != .fullAccess {
                Task {
                    do {
                        try await ReminderStore.shared.requireAccess()
                        agenda.showReminders = true
                        tableView.reloadData()
                        workspace?.reload()
                    } catch { presentReminderError(error) }
                }
                return
            }
            agenda.showReminders.toggle()
        }
        tableView.reloadRows(at: [path], with: .automatic)
        workspace?.reload()
    }

    override func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith path: IndexPath) {
        guard let item = calendar(at: path), let source = item.source else { return }
        edit(item, source: source)
    }

    private func chooseSource() {
        let available = agenda.store.sources.filter { source in
            source.sourceType == .local || source.calendars(for: .event).contains(where: \.allowsContentModifications)
        }
        if available.count == 1, let source = available.first { edit(nil, source: source); return }
        let sheet = UIAlertController(title: available.isEmpty ? String(localized: "No writable accounts") :
                                        String(localized: "Account"), message: nil, preferredStyle: .actionSheet)
        for source in available {
            sheet.addAction(UIAlertAction(title: source.title, style: .default) { [weak self] _ in self?.edit(nil, source: source) })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = tableView.rectForRow(at: IndexPath(row: 0, section: other + 2))
        present(sheet, animated: true)
    }

    private func edit(_ existing: EKCalendar?, source: EKSource) {
        let readOnly = existing.map { $0.isImmutable || !$0.allowsContentModifications } ?? false
        let alert = UIAlertController(title: existing?.title ?? String(localized: "New Calendar"),
                                      message: source.title, preferredStyle: .alert)
        if !readOnly {
            alert.addTextField { field in
                field.placeholder = String(localized: "Name")
                field.text = existing?.title
                field.autocapitalizationType = .words
            }
            alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self, weak alert] _ in
                guard let self, let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { return }
                let item = existing ?? EKCalendar(for: .event, eventStore: agenda.store)
                if existing == nil { item.source = source }
                item.title = name
                do {
                    try agenda.store.saveCalendar(item, commit: true)
                    loadSources()
                    workspace?.didEdit()
                } catch {
                    item.refresh()
                    presentReminderError(error)
                }
            })
        }
        alert.addAction(UIAlertAction(title: readOnly ? String(localized: "Done") : String(localized: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
}

final class CalendarInvitations: UITableViewController {
    private weak var workspace: CalendarWorkspace?
    private let segment = UISegmentedControl(items: [String(localized: "New"), String(localized: "Replied")])
    private var items: [AgendaEntry] = []
    private var invitations: [AgendaEntry] = []
    private var loading: Task<Void, Never>?

    init(workspace: CalendarWorkspace) {
        self.workspace = workspace
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "calendar-sheet-close"
        segment.selectedSegmentIndex = 0
        segment.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .valueChanged)
        navigationItem.titleView = segment
        NotificationCenter.default.addObserver(self, selector: #selector(loadInbox), name: CalendarAgenda.didLoad,
                                               object: workspace?.agenda.store)
        loadInbox()
    }

    @objc private func loadInbox() {
        loading?.cancel()
        guard let agenda = workspace?.agenda else { return }
        loading = Task { [weak self] in
            let replies = await agenda.upcomingInvitations()
            guard let self, !Task.isCancelled else { return }
            invitations = replies
            refresh()
        }
    }

    @objc private func refresh() {
        let new = segment.selectedSegmentIndex == 0
        var seen = Set<String>()
        items = invitations.filter {
            let pending = $0.reply == .pending || $0.reply == .unknown
            return pending == new && $0.end >= Date.now && seen.insert($0.id).inserted
        }
        tableView.backgroundView = items.isEmpty ? UILabel.calendarText(String(localized: "No Invitations"), 26, .semibold) : nil
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let item = items[path.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: "person.crop.circle.fill")
        content.imageProperties.tintColor = item.color
        content.imageProperties.preferredSymbolConfiguration = .init(pointSize: 32)
        content.text = item.title
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        let status: String?
        switch item.reply {
        case .accepted: status = String(localized: "Accepted")
        case .declined: status = String(localized: "Declined")
        case .tentative: status = String(localized: "Maybe")
        default: status = nil
        }
        content.secondaryText = [item.organizer, item.start.formatted(date: .abbreviated, time: item.allDay ? .omitted : .shortened),
                                 status].compactMap { $0 }.joined(separator: "\n")
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = .secondaryLabel
        content.directionalLayoutMargins.top = 16
        content.directionalLayoutMargins.bottom = 16
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        workspace?.open(items[path.row], from: self)
    }
}
