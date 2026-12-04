import EventKit
import UIKit

enum ReminderScope: Equatable {
    case all, today, scheduled, flagged, urgent, completed, list(String), tag(String), smart(ReminderSmartList)

    var title: String {
        switch self {
        case .all: return String(localized: "All Reminders")
        case .today: return String(localized: "Today")
        case .scheduled: return String(localized: "Scheduled")
        case .flagged: return String(localized: "Flagged")
        case .urgent: return String(localized: "Urgent")
        case .completed: return String(localized: "Completed")
        case .list: return String(localized: "List")
        case .tag(let name): return name
        case .smart(let list): return list.name
        }
    }

    var symbol: String {
        switch self {
        case .all: return "tray"
        case .today: return "sun.horizon"
        case .scheduled: return "calendar"
        case .flagged: return "flag"
        case .urgent: return "alarm"
        case .completed: return "checkmark.circle"
        case .list: return "list.bullet"
        case .tag: return "number"
        case .smart: return "line.3.horizontal.decrease"
        }
    }

    var listID: String? {
        if case let .list(id) = self { return id }
        return nil
    }

    static let standard: [Self] = [.today, .scheduled, .all, .flagged, .urgent, .completed]

    func includes(_ reminder: EKReminder, details: ReminderDetails, endOfToday: Date,
                  showsCompletedInList: Bool = false) -> Bool {
        let due = ReminderDue(reminder.dueDateComponents)
        switch self {
        case .all: return !reminder.isCompleted
        case .today: return !reminder.isCompleted && (due.map { $0.date < endOfToday } ?? false)
        case .scheduled: return !reminder.isCompleted && due != nil
        case .flagged: return !reminder.isCompleted && details.isFlagged
        case .urgent: return !reminder.isCompleted && details.alarmID != nil
        case .completed: return reminder.isCompleted
        case .smart(let list): return list.includes(reminder, details: details, endOfToday: endOfToday)
        case .tag(let name):
            return !reminder.isCompleted && details.tags.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
        case .list(let id):
            return reminder.calendar?.calendarIdentifier == id && (showsCompletedInList || !reminder.isCompleted)
        }
    }
}

final class RemindersViewController: UIViewController {
    private let store = ReminderStore.shared
    private let detailsStore = ReminderDetailsStore.shared
    private let table = UITableView(frame: .zero, style: .plain)
    private let search = UISearchController(searchResultsController: nil)
    private let heading = UILabel()
    private let counter = UILabel()
    private let emblem = UIImageView()
    private let refreshControl = UIRefreshControl()
    private var all: [EKReminder] = []
    private enum GroupID: Hashable {
        case workspace, section(String), aisle(ReminderGroceryAisle), unsectioned
    }

    private struct RowGroup {
        var id: GroupID = .workspace
        var name: String?
        var reminders: [EKReminder]
    }

    private struct PendingCompletion {
        let scope: ReminderScope
        let completed: Bool
        let row: Int
    }

    private var pendingCompletions: [String: PendingCompletion] = [:]
    private var rowsByID: [String: EKReminder] = [:]
    private var groupNames: [GroupID: String] = [:]
    private var dataSource: RowsDataSource!
    private let composerTitle = ReminderForm.field(placeholder: String(localized: "Reminder title"), id: "inline-reminder-title", inset: true)
    private let composer = UIStackView()
    private let composerSave = UIButton(configuration: .filled())
    private var composerItem: EKReminder?
    private var tableComposerBottom: NSLayoutConstraint!
    private var tableBottom: NSLayoutConstraint!


    private var visible: [EKReminder] = []
    private var scope = ReminderScope.all
    private var loadTask: Task<Void, Never>?
    private var urgencyTimer: Timer?
    private var loadError: Error?
    private var showsCompletedInList = false
    private var selection = Set<String>()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Luna Reminders")
        view.backgroundColor = RemindersStyle.paper
        configureTable()
        configureComposer()
        configureNavigation()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: ReminderChangeNotifications.didCommit, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
        reload()
    }

    @objc private func storeChanged() { reload() }
    @objc private func timeChanged(_ notification: Notification) { render() }

    private func configureNavigation() {
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = String(localized: "Find a reminder")
        definesPresentationContext = true

        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak self] _ in
            self?.beginComposing(nil)
        })
        add.accessibilityLabel = String(localized: "New Reminder")
        add.accessibilityIdentifier = "new-reminder"
        let options = UIBarButtonItem(image: UIImage(systemName: "ellipsis"))
        options.accessibilityLabel = String(localized: "Options")
        options.accessibilityIdentifier = "reminder-options"
        navigationItem.rightBarButtonItems = [add, options]
        let lists = UIBarButtonItem(title: String(localized: "Lists"), image: UIImage(systemName: "line.3.horizontal"))
        lists.accessibilityLabel = String(localized: "Lists")
        lists.accessibilityIdentifier = "reminder-lists"
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.leftBarButtonItem = lists
    }

    private func configureTable() {
        let header = UIStackView()
        header.alignment = .center
        header.spacing = 16
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 12, left: 24, bottom: 12, right: 24)
        header.backgroundColor = RemindersStyle.deepTeal
        header.translatesAutoresizingMaskIntoConstraints = false

        let labels = UIStackView(arrangedSubviews: [heading, counter])
        labels.axis = .vertical
        labels.spacing = 7
        heading.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: RemindersStyle.heading(34))
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = .white
        heading.accessibilityTraits.insert(.header)
        heading.numberOfLines = 0
        heading.accessibilityIdentifier = "reminder-heading"
        counter.font = .preferredFont(forTextStyle: .subheadline)
        counter.adjustsFontForContentSizeCategory = true
        counter.textColor = RemindersStyle.mint
        counter.numberOfLines = 0
        emblem.tintColor = RemindersStyle.mint
        emblem.contentMode = .scaleAspectFit
        emblem.widthAnchor.constraint(equalToConstant: 42).isActive = true
        emblem.heightAnchor.constraint(equalToConstant: 42).isActive = true
        header.addArrangedSubview(labels)
        header.addArrangedSubview(emblem)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorInset = UIEdgeInsets(top: 0, left: 67, bottom: 0, right: 20)
        table.keyboardDismissMode = .onDrag
        table.allowsMultipleSelectionDuringEditing = true
        table.delegate = self
        table.register(ReminderCell.self, forCellReuseIdentifier: "Reminder")
        dataSource = RowsDataSource(tableView: table) { [weak self] table, path, id in
            self?.reminderCell(in: table, at: path, id: id)
        }
        dataSource.header = { [weak self] id in self?.groupNames[id] }
        table.refreshControl = refreshControl
        refreshControl.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)

        view.addSubview(header)
        view.addSubview(table)
        tableBottom = table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            table.topAnchor.constraint(equalTo: header.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tableBottom
        ])
    }

    private func configureComposer() {
        composer.spacing = 8
        composer.alignment = .center
        composer.isLayoutMarginsRelativeArrangement = true
        composer.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        composer.backgroundColor = RemindersStyle.surface
        composer.layer.cornerRadius = 16
        composer.layer.cornerCurve = .continuous
        composer.translatesAutoresizingMaskIntoConstraints = false

        let cancel = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
            self?.endComposing()
        })
        cancel.configuration?.image = UIImage(systemName: "xmark")
        cancel.accessibilityLabel = String(localized: "Cancel")
        let details = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
            self?.expandComposer()
        })
        details.configuration?.image = UIImage(systemName: "slider.horizontal.3")
        details.accessibilityLabel = String(localized: "Reminder Details")
        details.accessibilityIdentifier = "inline-reminder-details"
        composerSave.configuration?.image = UIImage(systemName: "checkmark")
        composerSave.accessibilityLabel = String(localized: "Save")
        composerSave.accessibilityIdentifier = "inline-reminder-save"
        composerSave.addAction(UIAction { [weak self] _ in self?.saveComposer() }, for: .touchUpInside)
        [cancel, details, composerSave].forEach { button in
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        [cancel, composerTitle, details, composerSave].forEach { composer.addArrangedSubview($0) }
        composerTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        composerTitle.returnKeyType = .done
        composerTitle.addAction(UIAction { [weak self] _ in self?.updateComposerSave() }, for: .editingChanged)
        composerTitle.addAction(UIAction { [weak self] _ in self?.saveComposer() }, for: .editingDidEndOnExit)

        view.addSubview(composer)
        tableComposerBottom = table.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -8)
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            composer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            composer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8)
        ])
        composer.isHidden = true
    }

    private func beginComposing(_ reminder: EKReminder?) {
        guard !tableComposerBottom.isActive, reminder?.calendar.allowsContentModifications != false else { return }
        if search.isActive || (reminder == nil && !allowsQuickCreation)
            || reminder.map({ detailsStore.details(for: $0.calendarItemIdentifier).alarmID != nil }) == true {
            editReminder(reminder)
            return
        }
        composerItem = reminder
        composerTitle.text = reminder?.title ?? ""
        updateComposerSave()
        if composer.isHidden { composer.alpha = 0 }
        composer.isHidden = false
        composer.isUserInteractionEnabled = true
        composer.accessibilityElementsHidden = false
        view.layoutIfNeeded()
        tableBottom.isActive = false
        tableComposerBottom.isActive = true
        updateEmptyState(query: "")
        composerTitle.becomeFirstResponder()
        animateComposer(visible: true)
        if let reminder, let path = dataSource.indexPath(for: reminder.calendarItemIdentifier) {
            table.scrollToRow(at: path, at: .none, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private var allowsQuickCreation: Bool {
        switch scope {
        case .today, .all, .list: return true
        default: return false
        }
    }

    private func endComposing() {
        guard tableComposerBottom.isActive else { return }
        composer.isUserInteractionEnabled = false
        composer.accessibilityElementsHidden = true
        view.layoutIfNeeded()
        composerTitle.resignFirstResponder()
        composerItem = nil
        tableComposerBottom.isActive = false
        tableBottom.isActive = true
        animateComposer(visible: false)
        updateEmptyState(query: search.searchBar.text ?? "")
    }

    private func animateComposer(visible: Bool) {
        let changes = {
            self.composer.alpha = visible ? 1 : 0
            self.view.layoutIfNeeded()
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            guard let self, !visible, !tableComposerBottom.isActive else { return }
            composer.isHidden = true
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(changes)
            completion(true)
        } else {
            UIView.animate(withDuration: 0.26, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes, completion: completion)
        }
    }

    private func updateComposerSave() {
        composerSave.isEnabled = !(composerTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func expandComposer() {
        let reminder = composerItem
        let text = composerTitle.text
        endComposing()
        editReminder(reminder, initialText: text)
    }

    private func saveComposer() {
        let title = (composerTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard tableComposerBottom.isActive, !title.isEmpty else { return }
        do {
            let updated: EKReminder
            if let id = composerItem?.calendarItemIdentifier {
                let current = try store.reminder(id: id)
                if detailsStore.details(for: id).alarmID != nil {
                    endComposing()
                    editReminder(current, initialText: title)
                    return
                }
                let draft = ReminderDraft(title: title, notes: current.notes ?? "", link: current.url,
                                          listID: current.calendar.calendarIdentifier, priority: current.priority)
                updated = try store.save(draft, editing: id, updateDue: false, updateLocation: false)
                all.removeAll { $0.calendarItemIdentifier == id }
            } else {
                let listID = scope.listID ?? store.defaultList?.calendarIdentifier
                    ?? store.lists.first(where: \.allowsContentModifications)?.calendarIdentifier
                let due = scope == .today ? ReminderDue(date: Calendar.current.startOfDay(for: .now), includesTime: false) : nil
                updated = try store.save(ReminderDraft(title: title, listID: listID, due: due))
            }
            all.removeAll { $0.calendarItemIdentifier == updated.calendarItemIdentifier }
            all.append(updated)
            endComposing()
            render()
            reload()
        } catch {
            presentReminderError(error)
        }
    }

    private func reload() {
        loadTask?.cancel()
        loadError = nil
        guard ReminderStore.authorization == .fullAccess else {
            all = []
            loadTask = nil
            render()
            return
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await store.reminders()
                guard !Task.isCancelled else { return }
                all = items
            } catch {
                guard !Task.isCancelled else { return }
                loadError = error
            }
            loadTask = nil
            if let listID = scope.listID, (try? store.list(id: listID)) == nil { scope = .all }
            render()
        }
        if all.isEmpty, pendingCompletions.isEmpty { render() }
    }

    private func render() {
        let calendar = Calendar.current
        let now = Date.now
        let endOfToday = calendar.dateInterval(of: .day, for: now)?.end ?? now
        let query = search.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let order = store.reminderOrder
        let matching = all.filter { reminder in
            let details = detailsStore.details(for: reminder.calendarItemIdentifier)
            let wasVisible = pendingCompletions[reminder.calendarItemIdentifier]?.scope == scope
            guard wasVisible || scope.includes(reminder, details: details, endOfToday: endOfToday,
                                               showsCompletedInList: showsCompletedInList) else { return false }
            return query.isEmpty || (reminder.title?.localizedStandardContains(query) ?? false)
                || (reminder.notes?.localizedStandardContains(query) ?? false)
                || details.tags.contains(where: { $0.localizedStandardContains(query) })
        }
        visible = order.sorted(matching, now: now, calendar: calendar)
        urgencyTimer?.invalidate()
        if let nextChange = order.nextSoonChange(for: matching, after: now, calendar: calendar) {
            let timer = Timer(fire: nextChange, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.render() }
            }
            RunLoop.main.add(timer, forMode: .default)
            urgencyTimer = timer
        } else {
            urgencyTimer = nil
        }
        let calendarList = scope.listID.flatMap { try? store.list(id: $0) }
        heading.text = calendarList?.title ?? scope.title
        let count = visible.count
        counter.text = count == 1 ? String(localized: "1 reminder") : String(localized: "\(count) reminders")
        counter.isHidden = ReminderStore.authorization != .fullAccess
        emblem.image = UIImage(systemName: scope.symbol, withConfiguration: UIImage.SymbolConfiguration(weight: .light))
        if let color = calendarList?.cgColor {
            emblem.tintColor = RemindersStyle.listAccent(color)
        } else {
            emblem.tintColor = RemindersStyle.mint
        }
        let groups = rowGroups().map { group in
            var group = group
            let held = group.reminders.compactMap { reminder -> (EKReminder, Int)? in
                guard let pending = pendingCompletions[reminder.calendarItemIdentifier],
                      pending.scope == scope else { return nil }
                return (reminder, pending.row)
            }.sorted { $0.1 < $1.1 }
            if !held.isEmpty {
                let heldIDs = Set(held.map { $0.0.calendarItemIdentifier })
                group.reminders.removeAll { heldIDs.contains($0.calendarItemIdentifier) }
                for (reminder, row) in held {
                    group.reminders.insert(reminder, at: min(row, group.reminders.count))
                }
            }
            return group
        }
        rowsByID = Dictionary(groups.flatMap { $0.reminders }.map { ($0.calendarItemIdentifier, $0) },
                              uniquingKeysWith: { first, _ in first })
        groupNames = Dictionary(uniqueKeysWithValues: groups.compactMap { group in
            group.name.map { (group.id, $0) }
        })
        var snapshot = NSDiffableDataSourceSnapshot<GroupID, String>()
        for group in groups {
            snapshot.appendSections([group.id])
            snapshot.appendItems(group.reminders.map(\.calendarItemIdentifier), toSection: group.id)
        }
        let existing = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(existing.contains))
        let animated = view.window != nil && !table.isEditing && !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(snapshot, animatingDifferences: animated)
        if table.isEditing {
            selection.formIntersection(snapshot.itemIdentifiers)
            for id in selection {
                if let indexPath = dataSource.indexPath(for: id) {
                    table.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                }
            }
        }
        if loadTask == nil { refreshControl.endRefreshing() }
        updateMenus(list: calendarList)
        updateEmptyState(query: query)
    }

    private func rowGroups() -> [RowGroup] {
        guard let listID = scope.listID else { return [RowGroup(reminders: visible)] }
        let sections = ReminderSections.items(in: listID)
        let kind = ReminderListProfiles.profile(for: listID).kind
        guard kind == .groceries || !sections.isEmpty else { return [RowGroup(reminders: visible)] }

        let knownIDs = Set(sections.map(\.id))
        let assignments = Dictionary(grouping: visible) { reminder -> String? in
            let details = detailsStore.details(for: reminder.calendarItemIdentifier)
            return details.sectionID.flatMap { knownIDs.contains($0) ? $0 : nil }
        }
        var result = sections.map { RowGroup(id: .section($0.id), name: $0.name, reminders: assignments[$0.id] ?? []) }
        if let unsectioned = assignments[nil], !unsectioned.isEmpty {
            if kind == .groceries {
                let aisles = Dictionary(grouping: unsectioned) { ReminderGroceryAisle.category(for: $0.title ?? "") }
                result += ReminderGroceryAisle.allCases.compactMap { aisle in
                    aisles[aisle].map { RowGroup(id: .aisle(aisle), name: aisle.title, reminders: $0) }
                }
            } else {
                result.insert(RowGroup(id: .unsectioned, name: String(localized: "No Section"), reminders: unsectioned), at: 0)
            }
        }
        return result
    }

    private func item(at indexPath: IndexPath) -> EKReminder? {
        dataSource.itemIdentifier(for: indexPath).flatMap { rowsByID[$0] }
    }

    private final class RowsDataSource: UITableViewDiffableDataSource<GroupID, String> {
        var header: ((GroupID) -> String?)?

        override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            let sections = snapshot().sectionIdentifiers
            guard sections.indices.contains(section) else { return nil }
            return header?(sections[section])
        }
    }

    private func updateEmptyState(query: String) {
        let authorization = ReminderStore.authorization
        guard visible.isEmpty, !tableComposerBottom.isActive else {
            contentUnavailableConfiguration = nil
            return
        }
        if authorization != .fullAccess {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "checklist")
            content.text = String(localized: "Connect your reminders")
            content.secondaryText = String(localized: "Allow access to use your lists in Luna.")
            var button = UIButton.Configuration.filled()
            button.title = authorization == .notDetermined ? String(localized: "Allow Access") : String(localized: "Open Settings")
            content.button = button
            content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.requestAccess() }
            contentUnavailableConfiguration = content
        } else if loadError != nil {
            var content = UIContentUnavailableConfiguration.empty()
            content.text = String(localized: "Couldn’t load reminders")
            content.button.title = String(localized: "Try Again")
            content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.reload() }
            contentUnavailableConfiguration = content
        } else if loadTask != nil {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        } else if !query.isEmpty {
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.search()
        } else {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "checkmark.circle")
            content.text = scope == .completed ? String(localized: "No completed reminders") : String(localized: "All caught up")
            contentUnavailableConfiguration = content
        }
    }

    private func requestAccess() {
        guard ReminderStore.authorization == .notDetermined else {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        Task {
            do {
                try await store.requireAccess()
            } catch ReminderProblem.permission {
                // The empty state switches to Settings after the system response.
            } catch {
                presentReminderError(error)
            }
            reload()
        }
    }

    private func updateMenus(list: EKCalendar?) {
        if table.isEditing {
            updateSelectionMenu()
            return
        }
        let authorized = ReminderStore.authorization == .fullAccess
        let searchController = authorized ? search : nil
        if navigationItem.searchController !== searchController { navigationItem.searchController = searchController }
        navigationItem.rightBarButtonItems?.first?.isEnabled =
            authorized && (list?.allowsContentModifications ?? store.lists.contains(where: \.allowsContentModifications))
        navigationItem.rightBarButtonItems?.last?.isEnabled = true
        navigationItem.leftBarButtonItem?.isEnabled = authorized
        let automations = UIAction(title: String(localized: "Automations"), image: UIImage(systemName: "gearshape")) {
            [weak self] _ in
            self?.navigationController?.pushViewController(ReminderAutomationSettings(), animated: true)
        }
        guard authorized else {
            navigationItem.rightBarButtonItems?.last?.menu = UIMenu(children: [automations])
            return
        }

        let views = ReminderScope.standard.map { item in
            UIAction(title: item.title, image: UIImage(systemName: item.symbol), state: scope == item ? .on : .off) {
                [weak self] _ in self?.select(item)
            }
        }
        let defaultListID = store.defaultList?.calendarIdentifier
        let lists = store.lists.map { list in
            let item = ReminderScope.list(list.calendarIdentifier)
            let subtitle = list.calendarIdentifier == defaultListID ? String(localized: "Default list") : list.source.title
            return UIAction(title: list.title, subtitle: subtitle, image: UIImage(systemName: item.symbol),
                            state: scope == item ? .on : .off) { [weak self] _ in self?.select(item) }
        }
        let newList = UIAction(title: String(localized: "New List"), image: UIImage(systemName: "plus")) {
            [weak self] _ in self?.editList(nil)
        }
        var sections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: views),
            UIMenu(title: String(localized: "My Lists"), options: .displayInline, children: lists)
        ]
        let tags = ReminderDetails.tags(from: all.flatMap {
            detailsStore.details(for: $0.calendarItemIdentifier).tags
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: ","))
        if !tags.isEmpty {
            sections.append(UIMenu(title: String(localized: "Tags"), image: UIImage(systemName: "number"), children: tags.map { tag in
                let item = ReminderScope.tag(tag)
                return UIAction(title: tag, state: scope == item ? .on : .off) { [weak self] _ in self?.select(item) }
            }))
        }
        sections.append(newList)
        navigationItem.leftBarButtonItem?.menu = UIMenu(children: sections)

        let sort = UIMenu(title: String(localized: "Sort By"), image: UIImage(systemName: "arrow.up.arrow.down"),
                          children: ReminderOrder.allCases.map { option in
            UIAction(title: option.label, state: store.reminderOrder == option ? .on : .off) { [weak self] _ in
                self?.store.reminderOrder = option
                self?.render()
            }
        })
        var options: [UIMenuElement] = [sort, automations]
        if case .smart(let smart) = scope {
            options.append(UIAction(title: String(localized: "Edit Smart List"), image: UIImage(systemName: "pencil")) {
                [weak self] _ in
                guard let self else { return }
                let editor = ReminderSmartListEditor(list: smart) { [weak self] updated in
                    self?.select(updated.map(ReminderScope.smart) ?? .all)
                }
                present(UINavigationController(rootViewController: editor), animated: true)
            })
        }
        if visible.contains(where: { $0.calendar.allowsContentModifications }) {
            options.insert(UIAction(title: String(localized: "Select Reminders"),
                                    image: UIImage(systemName: "checklist")) { [weak self] _ in
                self?.setSelecting(true)
            }, at: 0)
        }
        if let list {
            let listID = list.calendarIdentifier
            options.append(UIAction(title: String(localized: "Share List"), image: UIImage(systemName: "square.and.arrow.up")) {
                [weak self] _ in self?.share(list)
            })
            options.append(UIAction(title: String(localized: "Save as Template"), image: UIImage(systemName: "square.on.square")) {
                [weak self] _ in self?.saveTemplate(list)
            })
            options.append(UIAction(title: String(localized: "Show Completed"), image: UIImage(systemName: "checkmark.circle"),
                                    state: showsCompletedInList ? .on : .off) { [weak self] _ in
                guard let self else { return }
                showsCompletedInList.toggle()
                render()
            })
            if list.allowsContentModifications {
                options.append(sectionMenu(listID: listID))
            }
            if list.allowsContentModifications, listID != defaultListID {
                options.append(UIAction(title: String(localized: "Use as Default List"), image: UIImage(systemName: "tray")) {
                    [weak self] _ in
                    self?.store.setDefaultList(listID)
                    self?.render()
                })
            }
            if !list.isImmutable {
                options.append(UIAction(title: String(localized: "Edit List"), image: UIImage(systemName: "pencil")) {
                    [weak self] _ in self?.editList(list)
                })
                options.append(UIAction(title: String(localized: "Delete List"), image: UIImage(systemName: "trash"),
                                        attributes: .destructive) { [weak self] _ in self?.deleteList(list) })
            }
        }
        if store.hasCustomDefault {
            options.append(UIAction(title: String(localized: "Use System Default List")) { [weak self] _ in
                self?.store.setDefaultList(nil)
                self?.render()
            })
        }
        navigationItem.rightBarButtonItems?.last?.menu = UIMenu(children: options)
    }

    private func share(_ list: EKCalendar) {
        let reminders = all.filter { item in
            item.calendar.calendarIdentifier == list.calendarIdentifier && !item.isCompleted
        }
        let rows = store.reminderOrder.sorted(reminders).compactMap { item -> String? in
            guard let title = item.title, !title.isEmpty else { return nil }
            return "• " + title
        }
        let body = ([list.title] + rows).joined(separator: "\n")
        let activity = UIActivityViewController(activityItems: [body], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.last
        present(activity, animated: true)
    }

    private func saveTemplate(_ list: EKCalendar) {
        let alert = UIAlertController(title: String(localized: "Save as Template"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = list.title }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        for includeCompleted in [false, true] {
            let title = includeCompleted ? String(localized: "Include Completed") : String(localized: "Save Active Reminders")
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                guard let self, let name = alert?.textFields?.first?.text else { return }
                Task {
                    do { try await ReminderListTemplates.capture(list, name: name, includeCompleted: includeCompleted) }
                    catch { self.presentReminderError(error) }
                }
            })
        }
        present(alert, animated: true)
    }

    private func sectionMenu(listID: String) -> UIMenu {
        let add = UIAction(title: String(localized: "New Section"), image: UIImage(systemName: "plus")) {
            [weak self] _ in self?.editSection(nil, in: listID)
        }
        let existing = ReminderSections.items(in: listID).map { section in
            let rename = UIAction(title: String(localized: "Rename"), image: UIImage(systemName: "pencil")) {
                [weak self] _ in self?.editSection(section, in: listID)
            }
            let remove = UIAction(title: String(localized: "Remove Section"), image: UIImage(systemName: "trash"),
                                  attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                do { try ReminderSections.delete(section.id, in: listID) }
                catch { self.presentReminderError(error) }
            }
            return UIMenu(title: section.name, children: [rename, remove])
        }
        return UIMenu(title: String(localized: "Sections"), image: UIImage(systemName: "rectangle.split.3x1"),
                      children: [add] + existing)
    }

    private func editSection(_ section: ReminderSection?, in listID: String) {
        let title = section == nil ? String(localized: "New Section") : String(localized: "Rename Section")
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = String(localized: "Section name")
            field.text = section?.name
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do { try ReminderSections.save(name: name, in: listID, editing: section?.id) }
            catch { self.presentReminderError(error) }
        })
        present(alert, animated: true)
    }

    private func setSelecting(_ selecting: Bool) {
        endComposing()
        selection.removeAll()
        if selecting {
            navigationItem.leftItemsSupplementBackButton = false
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.setSelecting(false)
            })
            let actions = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"))
            actions.accessibilityLabel = String(localized: "Actions")
            actions.accessibilityIdentifier = "reminder-batch-actions"
            navigationItem.rightBarButtonItems = [actions]
        } else {
            configureNavigation()
        }
        table.setEditing(selecting, animated: true)
        render()
    }

    private func updateSelectionMenu() {
        let ids = visible.map(\.calendarItemIdentifier).filter(selection.contains)
        let complete = UIAction(title: String(localized: "Complete"), image: UIImage(systemName: "checkmark.circle")) {
            [weak self] _ in self?.applyToSelection { try $0.setCompletion(ids, completed: true) }
        }
        let reopen = UIAction(title: String(localized: "Reopen"), image: UIImage(systemName: "arrow.uturn.backward")) {
            [weak self] _ in self?.applyToSelection { try $0.setCompletion(ids, completed: false) }
        }
        let destinations = store.lists.filter(\.allowsContentModifications).map { list in
            let id = list.calendarIdentifier
            return UIAction(title: list.title, subtitle: list.source.title) { [weak self] _ in
                self?.applyToSelection { try $0.moveReminders(ids, to: id) }
            }
        }
        let move = UIMenu(title: String(localized: "Move to List"), image: UIImage(systemName: "tray.and.arrow.down"),
                          children: destinations)
        let delete = UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"),
                              attributes: .destructive) { [weak self] _ in self?.confirmDeletion(ids) }
        navigationItem.rightBarButtonItem?.isEnabled = !ids.isEmpty
        navigationItem.rightBarButtonItem?.menu = UIMenu(children: [complete, reopen, move, delete])
    }

    private func applyToSelection(_ update: (ReminderStore) throws -> Void) {
        do {
            try update(store)
            setSelecting(false)
        } catch {
            presentReminderError(error)
        }
        reload()
    }

    private func confirmDeletion(_ ids: [String]) {
        let alert = UIAlertController(title: String(localized: "Delete selected reminders?"),
                                      message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
            self?.applyToSelection { try $0.deleteReminders(ids) }
        })
        present(alert, animated: true)
    }

    func show(_ scope: ReminderScope, searching query: String? = nil) {
        loadViewIfNeeded()
        select(scope)
        if let query {
            search.searchBar.text = query
            if query.isEmpty { search.searchBar.becomeFirstResponder() }
        }
        reload()
    }

    private func select(_ scope: ReminderScope) {
        endComposing()
        if table.isEditing { setSelecting(false) }
        self.scope = scope
        search.isActive = false
        search.searchBar.text = nil
        render()
    }

    private func editReminder(_ reminder: EKReminder?, initialText: String? = nil) {
        if let reminder, !reminder.calendar.allowsContentModifications { return }
        let initiallySelected = scope.listID ?? store.defaultList?.calendarIdentifier
            ?? store.lists.first(where: \.allowsContentModifications)?.calendarIdentifier
        let suggestedDue = reminder == nil && scope == .today
            ? ReminderDue(date: Calendar.current.startOfDay(for: .now), includesTime: false) : nil
        let editor = ReminderEditorViewController(reminder: reminder, listID: initiallySelected,
                                                  suggestedDue: suggestedDue, initialText: initialText) { [weak self] in self?.reload() }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func editList(_ list: EKCalendar?) {
        let editor = ReminderListEditorViewController(list: list) { [weak self] id in
            self?.select(.list(id))
            self?.reload()
        }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func deleteList(_ list: EKCalendar) {
        let name = list.title
        let alert = UIAlertController(title: String(localized: "Delete \(name)?"),
                                      message: String(localized: "This will delete the list and all its reminders."),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                let id = list.calendarIdentifier
                let reminderIDs = all.filter { $0.calendar?.calendarIdentifier == id }.map(\.calendarItemIdentifier)
                try store.deleteList(id, knownReminderIDs: reminderIDs)
                select(.all)
                reload()
            } catch {
                presentReminderError(error)
            }
        })
        present(alert, animated: true)
    }

    private func toggleCompletion(_ id: String) {
        guard pendingCompletions[id] == nil, let reminder = rowsByID[id],
              let path = dataSource.indexPath(for: id) else { return }
        let completed = !reminder.isCompleted
        let animate = !UIAccessibility.isReduceMotionEnabled
        pendingCompletions[id] = PendingCompletion(scope: scope, completed: completed, row: path.row)
        do {
            try store.setCompletion(id, completed: completed)
            if let updated = try? store.reminder(id: id),
               let index = all.firstIndex(where: { $0.calendarItemIdentifier == id }) {
                all[index] = updated
            }
            if let cell = table.cellForRow(at: path) as? ReminderCell {
                cell.setCompleted(completed, animated: animate)
            }
            if animate {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(750))
                    self?.finishCompletion(id)
                }
            } else {
                finishCompletion(id)
            }
        } catch {
            pendingCompletions[id] = nil
            presentReminderError(error)
        }
    }

    private func finishCompletion(_ id: String) {
        guard pendingCompletions.removeValue(forKey: id) != nil else { return }
        render()
        reload()
    }
}

extension RemindersViewController: UITableViewDelegate, UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) { render() }

    private func reminderCell(in tableView: UITableView, at indexPath: IndexPath, id: String) -> UITableViewCell? {
        guard let reminder = rowsByID[id] else { return nil }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "Reminder", for: indexPath) as? ReminderCell else {
            return UITableViewCell()
        }
        var details: [String] = []
        if let due = ReminderDue(reminder.dueDateComponents) { details.append(due.label) }
        if let place = reminder.alarms?.compactMap({ $0.structuredLocation?.title }).first { details.append(place) }
        if scope.listID == nil, let list = reminder.calendar { details.append(list.title) }
        if let notes = reminder.notes, !notes.isEmpty { details.append(notes) }
        let annotations = detailsStore.details(for: id)
        if reminder.hasRecurrenceRules { details.append(ReminderRepeat(rules: reminder.recurrenceRules).title) }
        if annotations.alarmID != nil { details.append(String(localized: "Urgent Alarm")) }
        for tag in annotations.tags { details.append("#" + tag) }
        if !annotations.steps.isEmpty {
            let done = annotations.steps.filter(\.isComplete).count
            let total = annotations.steps.count
            details.append(String(localized: "\(done)/\(total) subtasks"))
        }
        cell.configure(title: reminder.title ?? "", details: details, completed: pendingCompletions[id]?.completed ?? reminder.isCompleted,
                       canComplete: reminder.calendar.allowsContentModifications && !tableView.isEditing,
                       flagged: annotations.isFlagged) {
            [weak self] in self?.toggleCompletion(id)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        if tableView.isEditing, item(at: indexPath)?.calendar.allowsContentModifications != true { return nil }
        return indexPath
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard tableView.isEditing, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        selection.remove(id)
        updateSelectionMenu()
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let reminder = item(at: indexPath) else { return }
        if tableView.isEditing {
            selection.insert(reminder.calendarItemIdentifier)
            updateSelectionMenu()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        beginComposing(reminder)
    }

    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !tableView.isEditing, let reminder = item(at: indexPath) else { return nil }
        let id = reminder.calendarItemIdentifier
        let flagged = detailsStore.details(for: id).isFlagged
        let flag = UIContextualAction(style: .normal, title: flagged ? String(localized: "Unflag") : String(localized: "Flag")) {
            [weak self] _, _, reply in
            guard let self else { reply(false); return }
            do {
                var details = detailsStore.details(for: id)
                details.isFlagged.toggle()
                try detailsStore.save(details, id: id)
                ReminderChangeNotifications.committed(.edited)
                reply(true)
                render()
            } catch {
                reply(false)
                presentReminderError(error)
            }
        }
        flag.backgroundColor = .systemOrange
        return UISwipeActionsConfiguration(actions: [flag])
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !tableView.isEditing, let reminder = item(at: indexPath) else { return nil }
        guard reminder.calendar.allowsContentModifications else { return nil }
        let id = reminder.calendarItemIdentifier
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, reply in
            guard let self else { reply(false); return }
            do {
                try store.deleteReminder(id)
                reply(true)
                reload()
            } catch {
                reply(false)
                presentReminderError(error)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
