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
    private let emptyState = UIContentUnavailableView(configuration: .empty())
    private let heading = UILabel()
    private let refreshControl = UIRefreshControl()
    private let addButton = UIButton(configuration: .prominentGlass())
    private lazy var cancelDraftButton: UIBarButtonItem = {
        let item = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.cancelDraft()
            self?.render()
        })
        item.accessibilityIdentifier = "cancel-new-reminder"
        return item
    }()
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
        let undo: ReminderEventKit.CompletionUndo?
        let removal: Task<Void, Never>
    }

    private var pendingCompletions: [String: PendingCompletion] = [:]
    private var completionOperations = Set<String>()
    private var rowsByID: [String: EKReminder] = [:]
    private var groupNames: [GroupID: String] = [:]
    private var dataSource: RowsDataSource!
    private let composerTitle = ReminderForm.field(placeholder: String(localized: "Reminder title"), id: "inline-reminder-title", inset: true)
    private let composer = UIStackView()
    private let composerSave = UIButton(configuration: .filled())
    private var composerItem: EKReminder?
    private var tableComposerBottom: NSLayoutConstraint!
    private var tableBottom: NSLayoutConstraint!
    private let draftID = UUID().uuidString
    private var draftReminder: EKReminder?
    private var hasDraft: Bool { draftReminder != nil }
    private var wantsDraftFocus = false
    private let draftTitle = ReminderForm.field(placeholder: "", id: "inline-reminder-title")
    private let draftSave = UIButton(configuration: .tinted())
    private lazy var draftCell = makeDraftCell()

    private var visible: [EKReminder] = []
    private var scope = ReminderScope.all
    private var loadTask: Task<Void, Never>?
    private var urgencyTimer: Timer?
    private var loadError: Error?
    private var showsCompletedInList = false
    private var selection = Set<String>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = RemindersStyle.paper
        configureTable()
        configureAddButton()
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
        NotificationCenter.default.addObserver(self, selector: #selector(revealDraft),
                                               name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidEnterBackground),
                                               name: UIScene.didEnterBackgroundNotification, object: nil)
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finishDraft()
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        guard let scene = view.window?.windowScene, notification.object as? UIScene === scene else { return }
        finishDraft()
    }

    @objc private func storeChanged() { reload() }
    @objc private func timeChanged(_ notification: Notification) { render() }

    private func configureNavigation() {
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = String(localized: "Find a reminder")
        definesPresentationContext = true
        navigationItem.preferredSearchBarPlacement = .integratedButton
        navigationItem.searchBarPlacementAllowsToolbarIntegration = false

        let options = UIBarButtonItem(image: UIImage(systemName: "ellipsis"))
        options.accessibilityLabel = String(localized: "Options")
        options.accessibilityIdentifier = "reminder-options"
        navigationItem.rightBarButtonItems = [options]
        let lists = UIBarButtonItem(title: String(localized: "Lists"), image: UIImage(systemName: "line.3.horizontal"))
        lists.accessibilityLabel = String(localized: "Lists")
        lists.accessibilityIdentifier = "reminder-lists"
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.leftBarButtonItem = lists
    }

    private func configureTable() {
        heading.translatesAutoresizingMaskIntoConstraints = false
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 25, weight: .bold))
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = .label
        heading.accessibilityTraits.insert(.header)
        heading.numberOfLines = 2
        heading.setContentHuggingPriority(.required, for: .vertical)
        heading.setContentCompressionResistancePriority(.required, for: .vertical)
        heading.accessibilityIdentifier = "reminder-heading"

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorInset = UIEdgeInsets(top: 0, left: 67, bottom: 0, right: 20)
        table.keyboardDismissMode = .onDrag
        table.allowsMultipleSelectionDuringEditing = true
        table.delegate = self
        table.register(ReminderCell.self, forCellReuseIdentifier: "Reminder")
        dataSource = RowsDataSource(tableView: table) { [weak self] table, path, id in
            guard let self else { return nil }
            return id == draftID ? draftCell : reminderCell(in: table, at: path, id: id)
        }
        dataSource.header = { [weak self] id in self?.groupNames[id] }
        table.refreshControl = refreshControl
        refreshControl.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)

        view.addSubview(heading)
        view.addSubview(table)
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        emptyState.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        emptyState.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        emptyState.isHidden = true
        view.addSubview(emptyState)
        tableBottom = table.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: guide.topAnchor, constant: 5),
            heading.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 22),
            heading.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -22),
            table.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            table.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            emptyState.topAnchor.constraint(equalTo: table.topAnchor),
            emptyState.bottomAnchor.constraint(equalTo: table.bottomAnchor),
            emptyState.leadingAnchor.constraint(equalTo: table.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: table.trailingAnchor),
            tableBottom
        ])
    }

    private func configureAddButton() {
        addButton.configuration?.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24))
        addButton.configuration?.cornerStyle = .capsule
        addButton.configuration?.baseBackgroundColor = RemindersStyle.accent
        addButton.accessibilityLabel = String(localized: "New Reminder")
        addButton.accessibilityIdentifier = "new-reminder"
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.isHidden = true
        addButton.addAction(UIAction { [weak self] _ in self?.beginDraft() }, for: .touchUpInside)
        view.addSubview(addButton)
        NSLayoutConstraint.activate([
            addButton.widthAnchor.constraint(equalToConstant: 56),
            addButton.heightAnchor.constraint(equalTo: addButton.widthAnchor),
            addButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            addButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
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

    private func makeDraftCell() -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        cell.backgroundColor = RemindersStyle.surface
        cell.accessibilityIdentifier = "inline-reminder-row"
        let circle = UIImageView(image: UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22)))
        circle.tintColor = .tertiaryLabel
        circle.contentMode = .center
        circle.widthAnchor.constraint(equalToConstant: 44).isActive = true

        draftTitle.borderStyle = .none
        draftTitle.clearButtonMode = .never
        draftTitle.accessibilityLabel = String(localized: "Reminder title")
        draftTitle.returnKeyType = .next
        draftTitle.delegate = self
        draftTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        draftTitle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let title = draftText
            draftSave.isEnabled = !title.isEmpty
            guard let draftReminder, draftTitle.markedTextRange == nil, draftReminder.title != title else { return }
            draftReminder.title = title
            render(animated: false, draftTextChanged: true) { [weak self] in
                self?.revealDraft()
            }
        }, for: .editingChanged)

        let details = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            do {
                let reminder = try commitDraft()
                cancelDraft()
                render(animated: false)
                editReminder(reminder, focusNewTitle: false)
            } catch {
                presentReminderError(error)
            }
        })
        details.configuration?.image = UIImage(systemName: "info.circle")
        details.accessibilityLabel = String(localized: "Reminder Details")
        details.accessibilityIdentifier = "inline-reminder-details"
        draftSave.configuration?.image = UIImage(systemName: "checkmark")
        draftSave.accessibilityLabel = String(localized: "Save")
        draftSave.accessibilityIdentifier = "inline-reminder-save"
        draftSave.addAction(UIAction { [weak self] _ in self?.saveDraft() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [circle, draftTitle, details, draftSave])
        row.setCustomSpacing(9, after: circle)
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        for button in [details, draftSave] {
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -6)
        ])
        return cell
    }

    private var draftText: String {
        (draftTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var newReminderListID: String? {
        scope.listID ?? store.defaultList?.calendarIdentifier
            ?? store.lists.first(where: \.allowsContentModifications)?.calendarIdentifier
    }

    private var suggestedDue: ReminderDue? {
        scope == .today ? ReminderDue(date: Calendar.current.startOfDay(for: .now), includesTime: false) : nil
    }

    private func beginDraft() {
        guard !hasDraft else { return }
        guard !search.isActive, allowsQuickCreation else {
            editReminder(nil)
            return
        }
        do {
            let reminder = try store.previewReminder(listID: newReminderListID, due: suggestedDue)
            endComposing()
            startDraft(reminder)
        } catch {
            presentReminderError(error)
        }
    }

    private func startDraft(_ reminder: EKReminder) {
        draftReminder = reminder
        draftTitle.text = ""
        draftSave.isEnabled = false
        wantsDraftFocus = true
        render(animated: false) { [weak self] in self?.revealDraft() }
    }

    @objc private func revealDraft() {
        guard hasDraft, let path = dataSource.indexPath(for: draftID) else { return }
        view.layoutIfNeeded()
        let row = table.rectForRow(at: path)
        let viewport = table.bounds.inset(by: table.adjustedContentInset)
        if row.minY < viewport.minY || row.maxY > viewport.maxY {
            let animated = !UIAccessibility.isReduceMotionEnabled
            let position: UITableView.ScrollPosition = row.minY < viewport.minY ? .top : .bottom
            table.scrollToRow(at: path, at: position, animated: animated)
            if !animated { table.layoutIfNeeded() }
        }
        focusDraftIfNeeded()
    }

    private func focusDraftIfNeeded() {
        guard wantsDraftFocus, hasDraft, draftCell.window != nil else { return }
        wantsDraftFocus = !draftTitle.becomeFirstResponder()
    }

    private func cancelDraft() {
        guard hasDraft else { return }
        draftReminder = nil
        wantsDraftFocus = false
        draftTitle.resignFirstResponder()
    }

    private func commitDraft() throws -> EKReminder? {
        guard let draftReminder, !draftText.isEmpty else { return nil }
        let saved = try store.save(ReminderDraft(title: draftText, listID: draftReminder.calendar.calendarIdentifier,
                                                 due: ReminderDue(draftReminder.dueDateComponents)))
        all.append(saved)
        return saved
    }

    private func saveDraft(startAnother: Bool = false) {
        do {
            let next = startAnother && !draftText.isEmpty
                ? try store.previewReminder(listID: newReminderListID, due: suggestedDue) : nil
            guard try commitDraft() != nil else { return }
            if let next {
                startDraft(next)
            } else {
                cancelDraft()
                render(animated: false)
            }
        } catch {
            presentReminderError(error)
        }
    }

    @discardableResult
    private func finishDraft() -> Bool {
        guard hasDraft else { return true }
        do {
            _ = try commitDraft()
            cancelDraft()
            render(animated: false)
            return true
        } catch {
            if view.window != nil, presentedViewController == nil { presentReminderError(error) }
            return false
        }
    }

    private func beginComposing(_ reminder: EKReminder) {
        guard !tableComposerBottom.isActive, reminder.calendar.allowsContentModifications,
              finishDraft() else { return }
        if search.isActive || detailsStore.details(for: reminder.calendarItemIdentifier).alarmID != nil {
            editReminder(reminder)
            return
        }
        composerItem = reminder
        composerTitle.text = reminder.title ?? ""
        updateComposerSave()
        if composer.isHidden { composer.alpha = 0 }
        composer.isHidden = false
        composer.isUserInteractionEnabled = true
        composer.accessibilityElementsHidden = false
        view.layoutIfNeeded()
        tableBottom.isActive = false
        tableComposerBottom.isActive = true
        updateEmptyState(query: "")
        updateMenus(list: scope.listID.flatMap { try? store.list(id: $0) })
        composerTitle.becomeFirstResponder()
        animateComposer(visible: true)
        if let path = dataSource.indexPath(for: reminder.calendarItemIdentifier) {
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
        updateMenus(list: scope.listID.flatMap { try? store.list(id: $0) })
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
        guard tableComposerBottom.isActive, let id = composerItem?.calendarItemIdentifier, !title.isEmpty else { return }
        do {
            let current = try store.reminder(id: id)
            if detailsStore.details(for: id).alarmID != nil {
                endComposing()
                editReminder(current, initialText: title)
                return
            }
            let draft = ReminderDraft(title: title, notes: current.notes ?? "", link: current.url,
                                      listID: current.calendar.calendarIdentifier, priority: current.priority)
            let updated = try store.save(draft, editing: id, updateDue: false, updateLocation: false)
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
            render(animated: false)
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
            render(animated: false)
        }
        if all.isEmpty, pendingCompletions.isEmpty, !hasDraft { render(animated: false) }
    }

    private func render(animated: Bool = true, draftTextChanged: Bool = false,
                        completion: (() -> Void)? = nil) {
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
        let displayed = order.sorted(matching + (draftReminder.map { [$0] } ?? []),
                                     now: now, calendar: calendar, newReminder: draftReminder)
        visible = displayed.filter { $0 !== draftReminder }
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
        let groups = rowGroups(displayed).map { group in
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
        rowsByID = Dictionary(visible.map { ($0.calendarItemIdentifier, $0) },
                              uniquingKeysWith: { first, _ in first })
        groupNames = Dictionary(uniqueKeysWithValues: groups.compactMap { group in
            group.name.map { (group.id, $0) }
        })
        var snapshot = NSDiffableDataSourceSnapshot<GroupID, String>()
        for group in groups {
            snapshot.appendSections([group.id])
            let ids = group.reminders.map { $0 === draftReminder ? draftID : $0.calendarItemIdentifier }
            snapshot.appendItems(ids, toSection: group.id)
        }
        let previous = dataSource.snapshot()
        if draftTextChanged {
            guard snapshot.sectionIdentifiers != previous.sectionIdentifiers
                || snapshot.sectionIdentifiers.contains(where: {
                    snapshot.itemIdentifiers(inSection: $0) != previous.itemIdentifiers(inSection: $0)
                }) else { return }
            wantsDraftFocus = draftTitle.isFirstResponder
        } else {
            let existing = Set(previous.itemIdentifiers)
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 != draftID && existing.contains($0) })
        }
        let animateChanges = animated && view.window != nil && !table.isEditing && !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(snapshot, animatingDifferences: animateChanges, completion: completion)
        if draftTextChanged { return }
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

    private func rowGroups(_ reminders: [EKReminder]) -> [RowGroup] {
        guard let listID = scope.listID else { return [RowGroup(reminders: reminders)] }
        let sections = ReminderSections.items(in: listID)
        let kind = ReminderListProfiles.profile(for: listID).kind
        guard kind == .groceries || !sections.isEmpty else { return [RowGroup(reminders: reminders)] }

        let knownIDs = Set(sections.map(\.id))
        let assignments = Dictionary(grouping: reminders) { reminder -> String? in
            guard reminder !== draftReminder else { return nil }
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
        guard visible.isEmpty, !hasDraft, !tableComposerBottom.isActive else {
            emptyState.isHidden = true
            return
        }
        emptyState.isHidden = false
        if authorization != .fullAccess {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "checklist")
            content.text = String(localized: "Connect your reminders")
            content.secondaryText = String(localized: "Allow access to use your lists in Luna.")
            var button = UIButton.Configuration.filled()
            button.title = authorization == .notDetermined ? String(localized: "Allow Access") : String(localized: "Open Settings")
            content.button = button
            content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.requestAccess() }
            emptyState.configuration = content
        } else if loadError != nil {
            var content = UIContentUnavailableConfiguration.empty()
            content.text = String(localized: "Couldn’t load reminders")
            content.button.title = String(localized: "Try Again")
            content.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.reload() }
            emptyState.configuration = content
        } else if loadTask != nil {
            emptyState.configuration = UIContentUnavailableConfiguration.loading()
        } else if !query.isEmpty {
            emptyState.configuration = UIContentUnavailableConfiguration.search()
        } else {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "checkmark.circle")
            content.text = scope == .completed ? String(localized: "No completed reminders") : String(localized: "All caught up")
            emptyState.configuration = content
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
        let canAdd = list?.allowsContentModifications ?? store.lists.contains(where: \.allowsContentModifications)
        addButton.isHidden = !authorized || !canAdd || table.isEditing || search.isActive || hasDraft || tableComposerBottom.isActive
        let bottomInset: CGFloat = addButton.isHidden ? 0 : 76
        table.contentInset.bottom = bottomInset
        table.verticalScrollIndicatorInsets.bottom = bottomInset
        if table.isEditing {
            updateSelectionMenu()
            return
        }
        let searchController = authorized ? search : nil
        if navigationItem.searchController !== searchController { navigationItem.searchController = searchController }
        if let options = navigationItem.rightBarButtonItems?.last {
            let items = hasDraft ? [cancelDraftButton, options] : [options]
            if navigationItem.rightBarButtonItems != items {
                navigationItem.setRightBarButtonItems(items, animated: false)
            }
        }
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
            let icon = ReminderListProfiles.profile(for: list.calendarIdentifier).iconImage
            return UIAction(title: list.title, subtitle: subtitle, image: icon,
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
        guard finishDraft() else { return }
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
            let icon = ReminderListProfiles.profile(for: id).iconImage
            return UIAction(title: list.title, subtitle: list.source.title, image: icon) { [weak self] _ in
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
        guard finishDraft() else { return }
        endComposing()
        if table.isEditing { setSelecting(false) }
        self.scope = scope
        search.isActive = false
        search.searchBar.text = nil
        render(animated: false)
    }

    private func editReminder(_ reminder: EKReminder?, initialText: String? = nil, focusNewTitle: Bool = true) {
        if let reminder, !reminder.calendar.allowsContentModifications { return }
        let editor = ReminderEditorViewController(reminder: reminder, listID: newReminderListID,
                                                  suggestedDue: reminder == nil ? suggestedDue : nil,
                                                  initialText: initialText, focusNewTitle: focusNewTitle) { [weak self] in self?.reload() }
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
                cancelDraft()
                select(.all)
                reload()
            } catch {
                presentReminderError(error)
            }
        })
        present(alert, animated: true)
    }

    private func toggleCompletion(_ id: String) {
        guard completionOperations.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { completionOperations.remove(id) }
            await applyCompletionTap(id)
        }
    }

    private func applyCompletionTap(_ id: String) async {
        guard let reminder = rowsByID[id], let path = dataSource.indexPath(for: id) else { return }
        let pending = pendingCompletions[id]
        let originalScope = scope
        let completed = !(pending?.completed ?? reminder.isCompleted)
        do {
            let undo: ReminderEventKit.CompletionUndo?
            if completed {
                undo = try await store.completeWithUndo(id)
                guard undo != nil else { reload(); return }
            } else {
                if let undo = pending?.undo {
                    guard try store.undoCompletion(id, completion: undo) else { finishCompletion(id); return }
                } else {
                    try store.setCompletion(id, completed: false)
                }
                undo = nil
            }
            pending?.removal.cancel()
            let removal = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ReminderCompletionPresentation.undoInterval))
                guard !Task.isCancelled else { return }
                self?.finishCompletion(id)
            }
            pendingCompletions[id] = PendingCompletion(scope: originalScope, completed: completed,
                                                       row: path.row, undo: undo, removal: removal)
            if let updated = try? store.reminder(id: id),
               let index = all.firstIndex(where: { $0.calendarItemIdentifier == id }) {
                all[index] = updated
            }
            if scope == originalScope, let current = dataSource.indexPath(for: id),
               let cell = table.cellForRow(at: current) as? ReminderCell {
                cell.setCompleted(completed, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        } catch {
            presentReminderError(error)
        }
    }

    private func finishCompletion(_ id: String) {
        guard pendingCompletions.removeValue(forKey: id) != nil else { return }
        render()
        reload()
    }
}

extension RemindersViewController: UITableViewDelegate, UISearchResultsUpdating, UITextFieldDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        if searchController.isActive, hasDraft {
            finishDraft()
        } else {
            render(animated: false)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        saveDraft(startAnother: true)
        return false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        focusDraftIfNeeded()
    }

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
        guard dataSource.itemIdentifier(for: indexPath) != draftID else { return nil }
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
