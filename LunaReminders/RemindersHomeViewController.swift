import EventKit
import UIKit

final class RemindersHomeViewController: UITableViewController {
    private struct ViewSummary {
        let scope: ReminderScope
        let count: Int
    }

    private enum Row {
        case views([ViewSummary])
        case scope(ReminderScope, Int)
        case list(EKCalendar, Int)
        case group(ReminderGroup)
    }

    private struct Section {
        var title: String?
        var rows: [Row]
    }

    private let store = ReminderStore.shared
    private var sections: [Section] = []
    private var loadTask: Task<Void, Never>?

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Luna Reminders")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = RemindersStyle.paper
        navigationItem.largeTitleDisplayMode = .always
        navigationController?.navigationBar.prefersLargeTitles = true

        let add = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak self] _ in
            self?.quickReminder()
        })
        add.accessibilityLabel = String(localized: "New Reminder")
        add.accessibilityIdentifier = "home-new-reminder"
        let options = UIBarButtonItem(image: UIImage(systemName: "ellipsis"))
        options.accessibilityLabel = String(localized: "More")
        options.menu = UIMenu(children: [
            UIAction(title: String(localized: "New List"), image: UIImage(systemName: "list.bullet")) {
                [weak self] _ in self?.newList()
            },
            UIAction(title: String(localized: "Templates"), image: UIImage(systemName: "square.on.square")) {
                [weak self] _ in self?.browseTemplates()
            },
            UIAction(title: String(localized: "New Smart List"), image: UIImage(systemName: "line.3.horizontal.decrease")) {
                [weak self] _ in self?.newSmartList()
            },
            UIAction(title: String(localized: "New Group"), image: UIImage(systemName: "folder.badge.plus")) {
                [weak self] _ in self?.editGroup(nil)
            },
            UIAction(title: String(localized: "Automations"), image: UIImage(systemName: "gearshape")) {
                [weak self] _ in self?.navigationController?.pushViewController(ReminderAutomationSettings(), animated: true)
            }
        ])
        let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in
            self?.open(.all, searching: "")
        })
        search.accessibilityLabel = String(localized: "Search")
        navigationItem.rightBarButtonItems = [add, search, options]

        for notification in [.EKEventStoreChanged, ReminderChangeNotifications.didCommit,
                             UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification,
                             UIContentSizeCategory.didChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: notification, object: nil)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    @objc private func reload() {
        loadTask?.cancel()
        let authorized = ReminderStore.authorization == .fullAccess
        navigationItem.rightBarButtonItems?.prefix(2).forEach { $0.isEnabled = authorized }
        guard authorized else {
            sections = []
            tableView.reloadData()
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "checklist")
            content.text = String(localized: "Connect your reminders")
            content.button.title = ReminderStore.authorization == .notDetermined
                ? String(localized: "Allow Access") : String(localized: "Open Settings")
            content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.requestAccess() }
            contentUnavailableConfiguration = content
            return
        }
        contentUnavailableConfiguration = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await store.reminders()
                guard !Task.isCancelled else { return }
                render(items)
            } catch {
                guard !Task.isCancelled else { return }
                var content = UIContentUnavailableConfiguration.empty()
                content.text = String(localized: "Couldn’t load reminders")
                content.button.title = String(localized: "Try Again")
                content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.reload() }
                contentUnavailableConfiguration = content
            }
        }
    }

    private func render(_ items: [EKReminder]) {
        let detailsStore = ReminderDetailsStore.shared
        let end = Calendar.current.dateInterval(of: .day, for: .now)?.end ?? .now
        let count: (ReminderScope) -> Int = { scope in
            items.count(where: {
                scope.includes($0, details: detailsStore.details(for: $0.calendarItemIdentifier), endOfToday: end)
            })
        }
        let summaries = ReminderScope.standard.map { ViewSummary(scope: $0, count: count($0)) }
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 3
        let tiles = stride(from: 0, to: summaries.count, by: columns).map { start in
            Row.views(Array(summaries[start..<min(start + columns, summaries.count)]))
        }
        let smartLists = ReminderSmartLists.all.map { list in
            let scope = ReminderScope.smart(list)
            return Row.scope(scope, count(scope))
        }
        let lists = store.lists
        let groups = ReminderGroups.all
        let groupedIDs = Set(groups.flatMap(\.listIDs))
        let counts = Dictionary(grouping: items.filter { !$0.isCompleted }, by: { $0.calendar.calendarIdentifier })
        func row(_ list: EKCalendar) -> Row {
            .list(list, counts[list.calendarIdentifier]?.count ?? 0)
        }
        sections = [Section(rows: tiles)]
        if !smartLists.isEmpty {
            sections.append(Section(title: String(localized: "Smart Lists"), rows: smartLists))
        }
        let ungrouped = lists.filter { !groupedIDs.contains($0.calendarIdentifier) }.map(row)
        sections.append(Section(title: String(localized: "My Lists"), rows: ungrouped))
        for group in groups {
            let members = group.listIDs.compactMap { id in lists.first { $0.calendarIdentifier == id } }.map(row)
            sections.append(Section(rows: [.group(group)] + members))
        }
        tableView.reloadData()
    }

    private func requestAccess() {
        if ReminderStore.authorization != .notDetermined {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        Task {
            do { try await store.requireAccess() }
            catch ReminderProblem.permission {}
            catch { presentReminderError(error) }
            reload()
        }
    }

    func open(_ scope: ReminderScope, searching query: String? = nil) {
        let workspace = RemindersViewController()
        workspace.navigationItem.largeTitleDisplayMode = .never
        workspace.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(workspace, animated: true)
        workspace.show(scope, searching: query)
    }

    func quickReminder(text: String? = nil, listID: String? = nil) {
        let editor = ReminderEditorViewController(listID: listID ?? store.defaultList?.calendarIdentifier,
                                                  initialText: text) { [weak self] in self?.reload() }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func newList() {
        let editor = ReminderListEditorViewController(list: nil) { [weak self] id in
            self?.open(.list(id))
        }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func browseTemplates() {
        let browser = ReminderTemplatesViewController { [weak self] id in self?.open(.list(id)) }
        present(UINavigationController(rootViewController: browser), animated: true)
    }

    private func newSmartList() {
        let editor = ReminderSmartListEditor { [weak self] list in
            if let list { self?.open(.smart(list)) }
        }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func editGroup(_ group: ReminderGroup?) {
        present(UINavigationController(rootViewController: ReminderGroupEditor(group: group)), animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if case .views = sections[indexPath.section].rows[indexPath.row] {
            cell.separatorInset = UIEdgeInsets(top: 0, left: tableView.bounds.width, bottom: 0, right: tableView.bounds.width)
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        var content = UIListContentConfiguration.valueCell()
        cell.backgroundColor = RemindersStyle.surface
        switch sections[indexPath.section].rows[indexPath.row] {
        case .views(let summaries):
            return viewTiles(summaries)
        case .scope(let scope, let count):
            content.text = scope.title
            content.image = UIImage(systemName: scope.symbol)
            content.secondaryText = count.formatted()
            cell.accessibilityIdentifier = "reminder-view-\(scope.symbol)"
        case .list(let list, let count):
            let profile = ReminderListProfiles.profile(for: list.calendarIdentifier)
            content.text = profile.emoji.map { $0 + "  " + list.title } ?? list.title
            if profile.emoji == nil { content.image = UIImage(systemName: profile.symbol) }
            content.imageProperties.tintColor = list.cgColor.map(UIColor.init(cgColor:))
            content.secondaryText = count.formatted()
        case .group(let group):
            content.text = group.name
            content.textProperties.font = .preferredFont(forTextStyle: .headline)
            content.image = UIImage(systemName: "folder")
        }
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private func viewTiles(_ summaries: [ViewSummary]) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        cell.backgroundColor = .clear
        let tiles = UIStackView()
        tiles.spacing = 8
        tiles.distribution = .fillEqually
        tiles.translatesAutoresizingMaskIntoConstraints = false
        for summary in summaries {
            let scope = summary.scope
            var configuration = UIButton.Configuration.tinted()
            configuration.baseForegroundColor = RemindersStyle.accent
            configuration.background.backgroundColor = RemindersStyle.surface
            configuration.background.strokeColor = RemindersStyle.accent.withAlphaComponent(0.18)
            configuration.background.strokeWidth = 1
            configuration.cornerStyle = .medium
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 10, bottom: 12, trailing: 10)
            configuration.image = UIImage(systemName: scope.symbol)
            configuration.imagePlacement = .top
            configuration.imagePadding = 7
            configuration.title = scope == .all ? String(localized: "All") : scope.title
            configuration.subtitle = summary.count.formatted()
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .preferredFont(forTextStyle: .subheadline)
                return attributes
            }
            configuration.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                let font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
                attributes.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
                return attributes
            }
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                self?.open(scope)
            })
            button.accessibilityLabel = scope.title
            button.accessibilityValue = summary.count.formatted()
            button.accessibilityIdentifier = "reminder-view-\(scope.symbol)"
            tiles.addArrangedSubview(button)
        }
        cell.contentView.addSubview(tiles)
        NSLayoutConstraint.activate([
            tiles.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
            tiles.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
            tiles.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
            tiles.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4)
        ])
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .views: break
        case .scope(let scope, _): open(scope)
        case .list(let list, _): open(.list(list.calendarIdentifier))
        case .group(let group): editGroup(group)
        }
    }
}
