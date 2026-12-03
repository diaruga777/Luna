import EventKit
import UIKit

private enum ReminderScope: Equatable {
    case all, today, scheduled, flagged, completed, list(String), tag(String)

    var title: String {
        switch self {
        case .all: return String(localized: "All Reminders")
        case .today: return String(localized: "Today")
        case .scheduled: return String(localized: "Scheduled")
        case .flagged: return String(localized: "Flagged")
        case .completed: return String(localized: "Completed")
        case .list: return String(localized: "List")
        case .tag(let name): return name
        }
    }

    var symbol: String {
        switch self {
        case .all: return "tray"
        case .today: return "sun.horizon"
        case .scheduled: return "calendar"
        case .flagged: return "flag"
        case .completed: return "checkmark.circle"
        case .list: return "list.bullet"
        case .tag: return "number"
        }
    }

    var listID: String? {
        if case let .list(id) = self { return id }
        return nil
    }

    static let standard: [Self] = [.all, .today, .scheduled, .flagged, .completed]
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
    private var visible: [EKReminder] = []
    private var scope = ReminderScope.all
    private var loadTask: Task<Void, Never>?
    private var urgencyTimer: Timer?
    private var loadError: Error?
    private var showsCompletedInList = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Luna Reminders")
        view.backgroundColor = RemindersStyle.paper
        configureTable()
        configureNavigation()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: .EKEventStoreChanged, object: nil)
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
            self?.editReminder(nil)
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
        navigationItem.leftBarButtonItem = lists
    }

    private func configureTable() {
        let header = UIStackView()
        header.alignment = .center
        header.spacing = 16
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        header.backgroundColor = RemindersStyle.deepTeal
        header.translatesAutoresizingMaskIntoConstraints = false

        let labels = UIStackView(arrangedSubviews: [heading, counter])
        labels.axis = .vertical
        labels.spacing = 7
        heading.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: RemindersStyle.heading(38))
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
        table.dataSource = self
        table.delegate = self
        table.register(ReminderCell.self, forCellReuseIdentifier: "Reminder")
        table.refreshControl = refreshControl
        refreshControl.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)

        view.addSubview(header)
        view.addSubview(table)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            table.topAnchor.constraint(equalTo: header.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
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
        render()
    }

    private func render() {
        let calendar = Calendar.current
        let now = Date.now
        let endOfToday = calendar.dateInterval(of: .day, for: now)?.end ?? now
        let query = search.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let order = store.reminderOrder
        let matching = all.filter { reminder in
            let details = detailsStore.details(for: reminder.calendarItemIdentifier)
            let due = ReminderDue(reminder.dueDateComponents)
            let matchesScope: Bool
            switch scope {
            case .all: matchesScope = !reminder.isCompleted
            case .today:
                matchesScope = !reminder.isCompleted && (due.map { $0.date < endOfToday } ?? false)
            case .scheduled: matchesScope = !reminder.isCompleted && due != nil
            case .flagged: matchesScope = !reminder.isCompleted && details.isFlagged
            case .completed: matchesScope = reminder.isCompleted
            case .tag(let name):
                matchesScope = !reminder.isCompleted && details.tags.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
            case .list(let id):
                matchesScope = reminder.calendar?.calendarIdentifier == id && (showsCompletedInList || !reminder.isCompleted)
            }
            guard matchesScope else { return false }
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
        table.reloadData()
        if loadTask == nil { refreshControl.endRefreshing() }
        updateMenus(list: calendarList)
        updateEmptyState(query: query)
    }

    private func updateEmptyState(query: String) {
        let authorization = ReminderStore.authorization
        guard visible.isEmpty else {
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
        let authorized = ReminderStore.authorization == .fullAccess
        let searchController = authorized ? search : nil
        if navigationItem.searchController !== searchController { navigationItem.searchController = searchController }
        navigationItem.rightBarButtonItems?.first?.isEnabled =
            authorized && (list?.allowsContentModifications ?? store.lists.contains(where: \.allowsContentModifications))
        navigationItem.rightBarButtonItems?.last?.isEnabled = authorized
        navigationItem.leftBarButtonItem?.isEnabled = authorized
        guard authorized else { return }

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
        var options: [UIMenuElement] = [sort]
        if let wallpaperListID = list?.calendarIdentifier ?? defaultListID {
            options.append(UIAction(title: String(localized: "Make Wallpaper"), image: UIImage(systemName: "photo")) {
                [weak self] _ in self?.showWallpaper(listID: wallpaperListID)
            })
        }
        if let list {
            let listID = list.calendarIdentifier
            options.append(UIAction(title: String(localized: "Show Completed"), image: UIImage(systemName: "checkmark.circle"),
                                    state: showsCompletedInList ? .on : .off) { [weak self] _ in
                guard let self else { return }
                showsCompletedInList.toggle()
                render()
            })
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

    private func select(_ scope: ReminderScope) {
        self.scope = scope
        search.isActive = false
        search.searchBar.text = nil
        render()
    }

    private func editReminder(_ reminder: EKReminder?) {
        if let reminder, !reminder.calendar.allowsContentModifications { return }
        let initiallySelected = scope.listID ?? store.defaultList?.calendarIdentifier
            ?? store.lists.first(where: \.allowsContentModifications)?.calendarIdentifier
        let suggestedDue = reminder == nil && scope == .today
            ? ReminderDue(date: Calendar.current.startOfDay(for: .now), includesTime: false) : nil
        let editor = ReminderEditorViewController(reminder: reminder, listID: initiallySelected,
                                                  suggestedDue: suggestedDue) { [weak self] in self?.reload() }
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

    private func showWallpaper(listID: String) {
        Task {
            do {
                let list = try store.list(id: listID)
                let data = try await ReminderWallpaper.make(list: list, store: store,
                                                            screen: view.window?.windowScene?.screen ?? ReminderWallpaper.deviceScreen)
                let preview = try ReminderWallpaperPreview(data: data)
                present(UINavigationController(rootViewController: preview), animated: true)
            } catch {
                presentReminderError(error)
            }
        }
    }

    private func toggleCompletion(_ id: String) {
        do {
            try store.toggleCompletion(id)
            reload()
        } catch {
            presentReminderError(error)
        }
    }
}

extension RemindersViewController: UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) { render() }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visible.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let reminder = visible[indexPath.row]
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "Reminder", for: indexPath) as? ReminderCell else {
            return UITableViewCell()
        }
        var details: [String] = []
        if let due = ReminderDue(reminder.dueDateComponents) { details.append(due.label) }
        if let place = reminder.alarms?.compactMap({ $0.structuredLocation?.title }).first { details.append(place) }
        if scope.listID == nil, let list = reminder.calendar { details.append(list.title) }
        if let notes = reminder.notes, !notes.isEmpty { details.append(notes) }
        let id = reminder.calendarItemIdentifier
        let annotations = detailsStore.details(for: id)
        for tag in annotations.tags { details.append("#" + tag) }
        if !annotations.steps.isEmpty {
            let done = annotations.steps.filter(\.isComplete).count
            let total = annotations.steps.count
            details.append(String(localized: "\(done)/\(total) subtasks"))
        }
        cell.configure(title: reminder.title ?? "", details: details, completed: reminder.isCompleted,
                       canComplete: reminder.calendar.allowsContentModifications, flagged: annotations.isFlagged) {
            [weak self] in self?.toggleCompletion(id)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        editReminder(visible[indexPath.row])
    }

    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let reminder = visible[indexPath.row]
        let id = reminder.calendarItemIdentifier
        let flagged = detailsStore.details(for: id).isFlagged
        let flag = UIContextualAction(style: .normal, title: flagged ? String(localized: "Unflag") : String(localized: "Flag")) {
            [weak self] _, _, reply in
            guard let self else { reply(false); return }
            do {
                var details = detailsStore.details(for: id)
                details.isFlagged.toggle()
                try detailsStore.save(details, id: id)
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
        let reminder = visible[indexPath.row]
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
