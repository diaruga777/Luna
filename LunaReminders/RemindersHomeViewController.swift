import EventKit
import UIKit

final class RemindersHomeViewController: UITableViewController {
    private struct Tile {
        let scope: ReminderScope
        let count: Int
    }

    private enum Row {
        case views([Tile])
        case permission
        case scope(ReminderScope, Int)
        case list(EKCalendar, Int)
        case group(ReminderGroup)
    }

    private struct Section {
        var title: String?
        var rows: [Row]
    }

    private let store = ReminderStore.shared
    private lazy var csvImporter = ReminderCSVImporter(presenter: self) { [weak self] id in self?.open(.list(id)) }
    private var sections: [Section] = []
    private var loadTask: Task<Void, Never>?

    init() {
        super.init(style: .insetGrouped)
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = RemindersStyle.paper
        navigationItem.largeTitleDisplayMode = .never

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
            csvImporter.action(),
            UIAction(title: String(localized: "Templates"), image: UIImage(systemName: "square.on.square")) {
                [weak self] _ in self?.browseTemplates()
            },
            UIAction(title: String(localized: "New Smart List"), image: UIImage(systemName: "line.3.horizontal.decrease")) {
                [weak self] _ in self?.newSmartList()
            },
            UIAction(title: String(localized: "New Group"), image: UIImage(systemName: "folder.badge.plus")) {
                [weak self] _ in self?.editGroup(nil)
            },
            UIDeferredMenuElement.uncached { completion in completion([CalendarStyle.menu()]) },
            UIAction(title: String(localized: "Automations"), image: UIImage(systemName: "gearshape")) {
                [weak self] _ in
                let settings = ReminderAutomationSettings()
                settings.hidesBottomBarWhenPushed = true
                self?.navigationController?.pushViewController(settings, animated: true)
            },
            UIAction(title: String(localized: "About"), image: UIImage(systemName: "info.circle")) {
                [weak self] _ in
                let about = WallpaperAboutViewController()
                about.hidesBottomBarWhenPushed = true
                self?.navigationController?.pushViewController(about, animated: true)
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
        contentUnavailableConfiguration = nil
        guard authorized else {
            sections = [Section(rows: [.permission])]
            tableView.reloadData()
            return
        }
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
        let summaries: [Tile] = ReminderScope.standard.map { scope in
            Tile(scope: scope, count: count(scope))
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
        sections = [Section(rows: [.views(summaries)])]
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
        workspace.hidesBottomBarWhenPushed = true
        workspace.navigationItem.largeTitleDisplayMode = .never
        navigationController?.pushViewController(workspace, animated: true)
        workspace.show(scope, searching: query)
    }

    func quickReminder(text: String? = nil, listID: String? = nil, compact: Bool = false) {
        var presenter: UIViewController = navigationController ?? self
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            if let editor = (presented as? UINavigationController)?.viewControllers.first as? ReminderEditorViewController,
               editor.isQuickComposer { return }
            presenter = presented
        }
        let editor = ReminderEditorViewController(listID: listID ?? store.defaultList?.calendarIdentifier,
                                                  initialText: text, quick: compact) { [weak self] in self?.reload() }
        let navigation = UINavigationController(rootViewController: editor)
        if compact {
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
        }
        presenter.present(navigation, animated: true)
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
        case .permission:
            content.text = ReminderStore.authorization == .notDetermined
                ? String(localized: "Allow Reminders Access") : String(localized: "Open Settings")
            content.image = UIImage(systemName: "checklist")
        case .scope(let scope, let count):
            content.text = scope.title
            content.image = UIImage(systemName: scope.symbol)
            content.secondaryText = count.formatted()
            cell.accessibilityIdentifier = "reminder-view-\(scope.symbol)"
        case .list(let list, let count):
            let profile = ReminderListProfiles.profile(for: list.calendarIdentifier)
            content.text = list.title
            content.image = profile.iconImage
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

    private func viewTiles(_ summaries: [Tile]) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        cell.backgroundColor = .clear
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
        let tiles = UIStackView()
        tiles.axis = .vertical
        tiles.spacing = 8
        tiles.translatesAutoresizingMaskIntoConstraints = false
        for start in stride(from: 0, to: summaries.count, by: columns) {
            let row = UIStackView()
            row.spacing = 8
            row.distribution = .fillEqually
            for summary in summaries[start..<min(start + columns, summaries.count)] {
                let tile = ReminderOverviewTile(scope: summary.scope, count: summary.count)
                tile.addAction(UIAction { [weak self] _ in self?.open(summary.scope) }, for: .primaryActionTriggered)
                row.addArrangedSubview(tile)
            }
            tiles.addArrangedSubview(row)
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
        case .permission: requestAccess()
        case .scope(let scope, _): open(scope)
        case .list(let list, _): open(.list(list.calendarIdentifier))
        case .group(let group): editGroup(group)
        }
    }
}

private final class ReminderOverviewTile: UIButton {
    init(scope: ReminderScope, count: Int) {
        super.init(frame: .zero)
        let title = scope == .all ? String(localized: "All") : scope.title
        let color: UIColor
        let symbol: String
        switch scope {
        case .today: (color, symbol) = (.systemBlue, "sun.max.fill")
        case .scheduled: (color, symbol) = (.systemRed, "calendar")
        case .all: (color, symbol) = (RemindersStyle.accent, "tray.full.fill")
        case .flagged: (color, symbol) = (.systemOrange, "flag.fill")
        case .urgent: (color, symbol) = (.systemPink, "alarm.fill")
        case .completed: (color, symbol) = (.systemGray, "checkmark")
        default: (color, symbol) = (RemindersStyle.accent, scope.symbol)
        }

        backgroundColor = color.withAlphaComponent(0.16)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        accessibilityIdentifier = "reminder-view-\(scope.symbol)"
        accessibilityLabel = title
        accessibilityValue = count.formatted()

        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 17, weight: .bold)))
        icon.contentMode = .center
        icon.tintColor = color
        icon.backgroundColor = RemindersStyle.surface
        icon.layer.cornerRadius = 11
        icon.layer.cornerCurve = .continuous
        let total = UILabel()
        total.text = count.formatted()
        total.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 26, weight: .bold))
        total.textColor = .label
        total.textAlignment = .natural
        total.adjustsFontForContentSizeCategory = true
        total.adjustsFontSizeToFitWidth = true

        let header = UIStackView(arrangedSubviews: [icon, UIView(), total])
        header.alignment = .center
        header.spacing = 6

        let name = UILabel()
        name.text = title
        name.font = .preferredFont(forTextStyle: .headline)
        name.adjustsFontForContentSizeCategory = true
        name.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [header, name])
        content.axis = .vertical
        content.spacing = 7
        content.isUserInteractionEnabled = false
        content.accessibilityElementsHidden = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(scope:count:)") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.62 : 1 }
    }
}
