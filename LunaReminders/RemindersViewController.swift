import EventKit
import VisionKit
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

final class RemindersViewController: UIViewController, UIGestureRecognizerDelegate {
    private let store = ReminderStore.shared
    private let detailsStore = ReminderDetailsStore.shared
    private let table = UITableView(frame: .zero, style: .plain)
    private lazy var tableBottom = table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    private let search = UISearchController(searchResultsController: nil)
    private let emptyState = UIContentUnavailableView(configuration: .empty())
    private let heading = UILabel()
    private let refreshControl = UIRefreshControl()
    private let addButton = UIButton(configuration: .prominentGlass())
    private lazy var cancelDraftButton: UIBarButtonItem = {
        let item = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.clearInlineEditor()
            self?.render(collapseRemovedRows: true)
        })
        item.accessibilityIdentifier = "cancel-new-reminder"
        return item
    }()
    private lazy var inlineSaveButton: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "checkmark.circle.fill"),
                                   primaryAction: UIAction { [weak self] _ in self?.finishInlineEditing() })
        item.accessibilityLabel = String(localized: "Save Reminder")
        item.accessibilityIdentifier = "save-inline-reminder"
        item.tintColor = .systemBlue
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
    private let rowDrag = ReminderRowDrag()
    private var dataSource: RowsDataSource!
    private var draftID = UUID().uuidString
    private var draftCell: ReminderInlineCell?
    private var inlineEdit: InlineReminderEdit?
    private var activeInlineID: String? { inlineEdit.map { $0.id ?? draftID } }
    private var draftReminder: EKReminder? { inlineEdit?.preview }
    private var hasDraft: Bool { draftReminder != nil }
    private var wantsInlineFocus = false
    private var wantsDraftReveal = false
    private var isFinishingInline = false
    private var isUsingInlineTool = false
    private lazy var inlineEditor = makeInlineEditor()
    private lazy var csvImporter = ReminderCSVImporter(presenter: self)
    private lazy var textCapture = ReminderTextCapture(presenter: self)
    private lazy var currentLocation = ReminderCurrentLocation()
    private var afterLocationRequest: (() -> Void)?

    private var visible: [EKReminder] = []
    private var scope = ReminderScope.all
    private var loadTask: Task<Void, Never>?
    private var urgencyTimer: Timer?
    private var loadError: Error?
    private var showsCompletedInList = false
    private var selection = Set<String>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureTable()
        configureAddButton()
        configureNavigation()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: ReminderChangeNotifications.didCommit, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChangeFrame),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidHide),
                                               name: UIResponder.keyboardDidHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidEnterBackground),
                                               name: UIScene.didEnterBackgroundNotification, object: nil)
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finishInlineEditing()
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        guard let scene = view.window?.windowScene, notification.object as? UIScene === scene else { return }
        finishInlineEditing()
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
        heading.textColor = RemindersStyle.accent
        heading.accessibilityTraits.insert(.header)
        heading.numberOfLines = 2
        heading.setContentHuggingPriority(.required, for: .vertical)
        heading.setContentCompressionResistancePriority(.required, for: .vertical)
        heading.accessibilityIdentifier = "reminder-heading"

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.keyboardDismissMode = .onDrag
        table.alwaysBounceVertical = true
        table.allowsMultipleSelectionDuringEditing = true
        table.delegate = self
        rowDrag.install(on: table)
        rowDrag.identifier = { [weak self] path in
            guard let self, inlineEdit == nil, pendingCompletions.isEmpty, completionOperations.isEmpty else { return nil }
            return item(at: path)?.calendarItemIdentifier
        }
        rowDrag.permits = { [weak self] source, target in
            guard let self, let a = item(at: source), let b = item(at: target) else { return false }
            return store.reminderOrder.canMove(a, beside: b)
        }
        rowDrag.move = { [weak self] source, target in
            guard let self, let from = item(at: source), let to = item(at: target),
                  store.reminderOrder.move(from.calendarItemIdentifier, to: to.calendarItemIdentifier, in: all)
            else { return false }
            render()
            ReminderChangeNotifications.committed(.sortOrderChanged)
            return true
        }
        table.register(ReminderCell.self, forCellReuseIdentifier: "Reminder")
        dataSource = RowsDataSource(tableView: table) { [weak self] table, path, id in
            guard let self else { return nil }
            return id == draftID ? draftCell : reminderCell(in: table, at: path, id: id)
        }
        dataSource.defaultRowAnimation = .top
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
        let blankTap = UITapGestureRecognizer(target: self, action: #selector(tappedBlankSpace))
        blankTap.delegate = self
        view.addGestureRecognizer(blankTap)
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

    private func makeInlineEditor() -> ReminderInlineEditor {
        let editor = ReminderInlineEditor()
        editor.titleField.delegate = self
        editor.tagField.delegate = self
        editor.titleField.addAction(UIAction { [weak self] _ in self?.inlineTitleChanged() }, for: .editingChanged)
        editor.completionButton.addAction(UIAction { [weak self] _ in self?.completeInlineReminder() }, for: .touchUpInside)
        editor.detailsButton.addAction(UIAction { [weak self] _ in self?.showInlineDetails() }, for: .touchUpInside)
        editor.flagButton.addAction(UIAction { [weak self] _ in
            guard let self, let edit = inlineEdit else { return }
            edit.isFlagged.toggle()
            updateInlineControls()
        }, for: .touchUpInside)
        return editor
    }

    private var newReminderListID: String? {
        scope.listID ?? store.defaultList?.calendarIdentifier
            ?? store.lists.first(where: \.allowsContentModifications)?.calendarIdentifier
    }

    private var suggestedDue: ReminderDue? {
        scope == .today ? ReminderDue(date: Calendar.current.startOfDay(for: .now), includesTime: false) : nil
    }

    @objc private func tappedBlankSpace() { beginDraft() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: view)
        let listArea = CGRect(x: table.frame.minX, y: heading.frame.maxY, width: table.frame.width,
                              height: table.frame.maxY - heading.frame.maxY)
        guard listArea.contains(point),
              !table.isEditing, !search.isActive, !isUsingInlineTool,
              !addButton.isHidden || inlineEdit != nil else { return false }
        if table.frame.contains(point), table.indexPathForRow(at: touch.location(in: table)) != nil { return false }
        if let listID = scope.listID, (try? store.list(id: listID).allowsContentModifications) != true { return false }
        var touched = touch.view
        while let candidate = touched, candidate !== view {
            if candidate is UIControl || candidate is UITableViewHeaderFooterView || candidate is UITableViewCell {
                return false
            }
            touched = candidate.superview
        }
        return true
    }

    private func beginDraft() {
        guard !hasDraft, !isUsingInlineTool else { return }
        finishInlineEditing { [weak self] in self?.createInlineDraft() }
    }

    private func createInlineDraft(keepingDraft: Bool = false) {
        do {
            let preview = try store.previewReminder(listID: newReminderListID, due: suggestedDue)
            let edit = InlineReminderEdit(reminder: preview, isNew: true, details: .init())
            switch scope {
            case .flagged: edit.isFlagged = true
            case .tag(let name): edit.tags = [name]
            default: break
            }
            startInlineEditor(edit, keepingDraft: keepingDraft)
        } catch {
            presentReminderError(error)
        }
    }

    private func beginInlineEditing(_ reminder: EKReminder) {
        let id = reminder.calendarItemIdentifier
        guard reminder.calendar.allowsContentModifications, !table.isEditing, !isUsingInlineTool,
              inlineEdit?.id != id else { return }
        if inlineEdit == nil {
            openInlineEditor(for: id)
        } else {
            finishInlineEditing(switchingTo: id)
        }
    }

    private func openInlineEditor(for id: String, collapseRemovedRow: Bool = false) {
        guard let reminder = try? store.reminder(id: id), reminder.calendar.allowsContentModifications else {
            clearInlineEditor()
            render(collapseRemovedRows: collapseRemovedRow)
            return
        }
        let edit = InlineReminderEdit(reminder: reminder, isNew: false, details: detailsStore.details(for: id))
        startInlineEditor(edit, collapseRemovedRow: collapseRemovedRow)
    }

    private func startInlineEditor(_ edit: InlineReminderEdit, keepingDraft: Bool = false,
                                   collapseRemovedRow: Bool = false) {
        let handoff = inlineEdit != nil &&
            (inlineEditor.titleField.isFirstResponder || inlineEditor.tagField.isFirstResponder)
        if inlineEdit != nil {
            cancelInlineLocationRequest()
            if !keepingDraft {
                inlineEditor.isUserInteractionEnabled = false
                inlineEditor.accessibilityElementsHidden = true
            }
        }
        if !keepingDraft {
            inlineEditor = makeInlineEditor()
            if edit.id == nil {
                draftID = UUID().uuidString
                draftCell = ReminderInlineCell(editor: inlineEditor)
            } else {
                draftCell = nil
            }
        }
        inlineEdit = edit
        inlineEditor.setTagEntryVisible(false)
        inlineEditor.titleField.text = edit.reminder.title ?? ""
        inlineEditor.titleField.returnKeyType = .default
        inlineEditor.setCompleted(edit.id.flatMap { pendingCompletions[$0]?.completed } ?? edit.reminder.isCompleted)
        inlineEditor.completionButton.isEnabled = !inlineTitle.isEmpty
        wantsInlineFocus = !inlineEditor.titleField.isFirstResponder
        updateInlineControls()
        wantsDraftReveal = hasDraft && !keepingDraft && canAnimateRows
        render(revealEditor: true, collapseRemovedRows: collapseRemovedRow)
        if inlineEditor.window != nil { revealInlineEditor(focusImmediately: handoff) }
    }

    private func revealInlineEditor(focusImmediately: Bool = false) {
        guard let edit = inlineEdit, !isUsingInlineTool else { return }
        view.layoutIfNeeded()
        let focus = { [weak self, weak edit] in
            guard let self, let edit, inlineEdit === edit, !isUsingInlineTool,
                  wantsInlineFocus, let id = activeInlineID, dataSource.indexPath(for: id) != nil else { return }
            table.layoutIfNeeded()
            if inlineEditor.window != nil {
                wantsInlineFocus = !inlineEditor.titleField.becomeFirstResponder()
            }
        }
        if focusImmediately { focus() }
        guard let offset = inlineEditorScrollOffset() else {
            focus()
            return
        }

        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28,
                       delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: {
            self.table.contentOffset.y = offset
            self.table.layoutIfNeeded()
        }, completion: { _ in focus() })
    }

    private func inlineEditorScrollOffset() -> CGFloat? {
        guard let id = activeInlineID, let path = dataSource.indexPath(for: id) else { return nil }
        let row = table.rectForRow(at: path)
        let inset = table.adjustedContentInset
        let viewport = table.bounds.inset(by: inset)
        let offset: CGFloat
        if row.minY < viewport.minY {
            offset = row.minY - inset.top
        } else if row.maxY > viewport.maxY {
            offset = row.maxY - table.bounds.height + inset.bottom
        } else {
            return nil
        }
        let maximum = max(-inset.top, table.contentSize.height - table.bounds.height + inset.bottom)
        let target = min(maximum, max(-inset.top, offset))
        return abs(target - table.contentOffset.y) > 0.5 ? target : nil
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let window = view.window, let info = notification.userInfo,
              let frame = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        view.layoutIfNeeded()
        let keyboard = view.convert(frame, from: window.screen.coordinateSpace)
        // Measure against the unoccluded table so successive keyboard frames use the same baseline.
        let unoccludedBottom = view.safeAreaLayoutGuide.layoutFrame.maxY
        let coversTableBottom = keyboard.maxY >= unoccludedBottom
            && keyboard.minX < table.frame.maxX && keyboard.maxX > table.frame.minX
        let visibleBottom = coversTableBottom ? max(table.frame.minY, keyboard.minY) : unoccludedBottom
        let overlap = max(0, unoccludedBottom - visibleBottom)
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        let options: UIView.AnimationOptions = [
            UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState, .allowUserInteraction
        ]
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : duration,
                       delay: 0, options: options) {
            self.tableBottom.constant = -overlap
            self.view.layoutIfNeeded()
            if overlap > 0, !self.isUsingInlineTool, let offset = self.inlineEditorScrollOffset() {
                self.table.contentOffset.y = offset
                self.table.layoutIfNeeded()
            }
        }
    }

    private var inlineTitle: String {
        (inlineEditor.titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func inlineTitleChanged() {
        guard inlineEditor.titleField.markedTextRange == nil else { return }
        let title = inlineTitle
        inlineEditor.completionButton.isEnabled = !title.isEmpty
        guard let preview = draftReminder, preview.title != title else { return }
        preview.title = title
        renderDraftOrder()
    }

    private func renderDraftOrder() {
        guard hasDraft else { return }
        render(animated: false, draftOrderChanged: true)
    }

    private func clearInlineEditor() {
        cancelInlineLocationRequest()
        inlineEdit = nil
        draftCell = nil
        wantsInlineFocus = false
        wantsDraftReveal = false
        inlineEditor.endEditing(true)
        inlineEditor.setTagEntryVisible(false)
    }

    private func finishInlineEditing(startAnother: Bool = false, switchingTo nextID: String? = nil,
                                     then completion: (() -> Void)? = nil) {
        guard !isFinishingInline, !isUsingInlineTool else { return }
        guard let edit = inlineEdit else { completion?(); return }
        commitInlineTag()
        let title = inlineTitle
        if title.isEmpty {
            do {
                if let id = edit.persistedID {
                    do { try store.deleteReminder(id) }
                    catch ReminderProblem.missingReminder { }
                    all.removeAll { $0.calendarItemIdentifier == id }
                }
                if let nextID {
                    openInlineEditor(for: nextID, collapseRemovedRow: true)
                } else {
                    clearInlineEditor()
                    render(collapseRemovedRows: true)
                    completion?()
                }
            } catch {
                presentReminderError(error)
            }
            return
        }

        if currentLocation.isRequesting {
            afterLocationRequest = { [weak self] in
                self?.finishInlineEditing(startAnother: startAnother, switchingTo: nextID, then: completion)
            }
            return
        }

        let finished = { [weak self] in
            guard let self else { return }
            if let nextID {
                openInlineEditor(for: nextID)
            } else if startAnother {
                createInlineDraft(keepingDraft: true)
                if inlineEdit === edit { clearInlineEditor(); render(animated: false) }
            } else {
                clearInlineEditor()
                render()
            }
            completion?()
        }
        do {
            if let request = try edit.alarmReplacement(for: title, store: store) {
                isFinishingInline = true
                inlineEditor.isUserInteractionEnabled = false
                Task { [weak self] in
                    guard let self else { return }
                    defer {
                        isFinishingInline = false
                        inlineEditor.isUserInteractionEnabled = true
                    }
                    do {
                        let alarm = try await ReminderAlarms.schedule(title: title, due: request)
                        do { try saveInline(edit, title: title, replacementAlarm: alarm) }
                        catch { ReminderAlarms.cancel(alarm); throw error }
                        finished()
                    } catch {
                        presentReminderError(error)
                    }
                }
            } else {
                try saveInline(edit, title: title)
                finished()
            }
        } catch {
            presentReminderError(error)
        }
    }

    private func saveInline(_ edit: InlineReminderEdit, title: String, replacementAlarm: UUID? = nil) throws {
        let saved = try edit.save(title: title, replacementAlarm: replacementAlarm, store: store, detailsStore: detailsStore)
        all.removeAll { $0.calendarItemIdentifier == edit.id || $0.calendarItemIdentifier == saved.calendarItemIdentifier }
        all.append(saved)
    }

    @objc private func keyboardDidHide() {
        guard inlineEdit != nil, !wantsInlineFocus, !isUsingInlineTool, presentedViewController == nil else { return }
        // A moving draft cell can momentarily hide the keyboard while it is reinserted.
        guard !inlineEditor.titleField.isFirstResponder, !inlineEditor.tagField.isFirstResponder else { return }
        finishInlineEditing()
    }

    private func showInlineDetails() {
        guard let edit = inlineEdit, !isUsingInlineTool else { return }
        commitInlineTag()
        do {
            let reminder = try edit.persistedID.map { try store.reminder(id: $0) }
            let editor = ReminderEditorViewController(reminder: reminder,
                                                      listID: edit.reminder.calendar.calendarIdentifier,
                                                      initialText: inlineTitle, focusNewTitle: false,
                                                      inlineChanges: edit) { [weak self] in
                self?.clearInlineEditor()
                self?.reload()
            }
            cancelInlineLocationRequest()
            isUsingInlineTool = true
            view.endEditing(true)
            editor.didClose = { [weak self] in self?.resumeInlineEditing() }
            let navigation = UINavigationController(rootViewController: editor)
            navigation.presentationController?.delegate = editor
            present(navigation, animated: true)
        } catch {
            presentReminderError(error)
        }
    }

    private func resumeInlineEditing() {
        isUsingInlineTool = false
        guard inlineEdit != nil else { return }
        wantsInlineFocus = true
        revealInlineEditor()
    }

    private func updateInlineControls() {
        guard let edit = inlineEdit else { return }
        inlineEditor.updateTools(for: edit)
        inlineEditor.timeButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self, weak edit] reply in
                guard let self, let edit, inlineEdit === edit else { return reply([]) }
                reply(inlineTimeActions(for: edit))
            }
        ])
        inlineEditor.locationButton.menu = inlineLocationMenu(for: edit)
        inlineEditor.locationButton.configuration?.showsActivityIndicator = currentLocation.isRequesting
        inlineEditor.tagsButton.menu = inlineTagsMenu(for: edit)
        inlineEditor.captureButton.menu = UIMenu(children: [
            UIAction.captureTextFromCamera(responder: inlineEditor.titleField, identifier: nil),
            UIAction(title: String(localized: "Scan Document"), image: UIImage(systemName: "doc.viewfinder"),
                     attributes: VNDocumentCameraViewController.isSupported ? [] : .disabled) { [weak self] _ in
                self?.captureInlineText(.document)
            },
            UIAction(title: String(localized: "Choose Photo"), image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.captureInlineText(.library)
            },
            UIAction(title: String(localized: "Take Photo"), image: UIImage(systemName: "camera"),
                     attributes: UIImagePickerController.isSourceTypeAvailable(.camera) ? [] : .disabled) { [weak self] _ in
                self?.captureInlineText(.camera)
            }
        ])
    }

    private func scheduleDetails(_ reminder: EKReminder, due: ReminderDue?, annotations: ReminderDetails) -> [String] {
        guard let due else { return [] }
        var details: [String] = []
        if reminder.hasRecurrenceRules { details.append(ReminderRepeat(rules: reminder.recurrenceRules).title) }
        if due.includesTime {
            if case let .minutesBefore(minutes) = ReminderEarlyAlert(reminder: reminder) {
                let duration = Duration.seconds(Double(minutes) * 60)
                    .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
                details.append(String(localized: "\(duration) before"))
            }
            if annotations.alarmID != nil { details.append(String(localized: "Urgent Alarm")) }
        }
        return details
    }

    func inlineTimeActions(for edit: InlineReminderEdit) -> [UIMenuElement] {
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)
        let weekend = calendar.dateIntervalOfWeekend(containing: now) ?? calendar.nextWeekend(startingAfter: now)
        let choices: [(String, String, ReminderDue?)] = [
            (String(localized: "None"), "bell.slash", nil),
            (String(localized: "Today"), "calendar", ReminderDue(date: today, includesTime: false)),
            (String(localized: "Tomorrow"), "calendar.badge.clock", tomorrow.map { ReminderDue(date: $0, includesTime: false) }),
            (String(localized: "This Weekend"), "sun.max", weekend.map {
                ReminderDue(date: max(today, calendar.startOfDay(for: $0.start)), includesTime: false)
            }),
            (String(localized: "In 1 Hour"), "clock", ReminderDue(date: now.addingTimeInterval(3600), includesTime: true))
        ]
        // Weekend can coincide with today or tomorrow. Check just the first match.
        let selected = choices.firstIndex { $0.2 == edit.due }
        let schedule = scheduleDetails(edit.reminder, due: edit.due, annotations: edit.originalDetails)
        let subtitle = schedule.isEmpty ? nil : schedule.joined(separator: " · ")
        var actions = choices.enumerated().map { index, choice in
            let (label, symbol, due) = choice
            return UIAction(title: label, subtitle: index == selected ? subtitle : nil,
                            image: UIImage(systemName: symbol), state: index == selected ? .on : .off) { [weak self, weak edit] _ in
                guard let self, let edit, inlineEdit === edit else { return }
                edit.due = due
                updateInlineControls()
                renderDraftOrder()
            }
        }
        if selected == nil, let due = edit.due {
            actions.insert(UIAction(title: due.label, subtitle: subtitle, image: UIImage(systemName: "calendar"),
                                    state: .on) { [weak self] _ in self?.showInlineDetails() }, at: 0)
        }
        return [UIMenu(options: .displayInline, children: actions), inlineCustomAction()]
    }

    private func inlineCustomAction() -> UIAction {
        UIAction(title: String(localized: "Custom"), image: UIImage(systemName: "ellipsis")) { [weak self] _ in
            self?.showInlineDetails()
        }
    }

    func inlineLocationMenu(for edit: InlineReminderEdit) -> UIMenu {
        let none = UIAction(title: String(localized: "None"), image: UIImage(systemName: "location.slash"),
                            state: edit.location == nil ? .on : .off) { [weak self, weak edit] _ in
            guard let self, let edit, inlineEdit === edit else { return }
            cancelInlineLocationRequest()
            edit.location = nil
            updateInlineControls()
        }
        let current = UIMenu(title: String(localized: "Current Location"), image: UIImage(systemName: "location.fill"),
                             children: ReminderProximity.allCases.map { proximity in
            UIAction(title: proximity.title) { [weak self, weak edit] _ in
                guard let self, let edit, inlineEdit === edit else { return }
                requestInlineLocation(proximity, for: edit)
            }
        })
        var choices: [UIMenuElement] = [none, current]
        if let location = edit.location {
            for proximity in ReminderProximity.allCases {
                var choice = location
                choice.proximity = proximity
                let selected = proximity == location.proximity
                guard selected || location.place.coordinate != nil else { continue }
                choices.append(UIAction(title: choice.label, image: UIImage(systemName: "mappin"),
                                        state: selected ? .on : .off) { [weak self, weak edit] _ in
                    guard let self, let edit, inlineEdit === edit else { return }
                    cancelInlineLocationRequest()
                    edit.location?.proximity = proximity
                    updateInlineControls()
                })
            }
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: choices), inlineCustomAction()])
    }

    private func requestInlineLocation(_ proximity: ReminderProximity, for edit: InlineReminderEdit) {
        currentLocation.request { [weak self, weak edit] place in
            guard let self, let edit, inlineEdit === edit else { return }
            let afterRequest = afterLocationRequest
            afterLocationRequest = nil
            if let place {
                edit.location = ReminderLocation(place: place, proximity: proximity, radius: 200)
                afterRequest?()
            } else {
                presentReminderError(ReminderProblem.currentLocationUnavailable)
            }
            updateInlineControls()
        }
        updateInlineControls()
    }

    private func cancelInlineLocationRequest() {
        currentLocation.cancel()
        afterLocationRequest = nil
    }

    func inlineTagsMenu(for edit: InlineReminderEdit) -> UIMenu {
        let tags = ReminderDetails.tags(from: (edit.tags + all.flatMap {
            detailsStore.details(for: $0.calendarItemIdentifier).tags
        }).joined(separator: ",")).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let choices = tags.map { tag in
            let existing = edit.tags.firstIndex { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }
            return UIAction(title: tag, state: existing == nil ? .off : .on) { [weak self, weak edit] _ in
                guard let self, let edit, inlineEdit === edit else { return }
                if let existing { edit.tags.remove(at: existing) } else { edit.tags.append(tag) }
                updateInlineControls()
            }
        }
        let add = UIAction(title: String(localized: "New Tag"), image: UIImage(systemName: "plus")) { [weak self] _ in
            self?.openInlineTagEntry()
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: choices), add])
    }

    private func openInlineTagEntry() {
        guard let edit = inlineEdit else { return }
        isUsingInlineTool = true
        inlineEditor.setTagEntryVisible(true)
        table.performBatchUpdates(nil) { [weak self, weak edit] _ in
            guard let self else { return }
            isUsingInlineTool = false
            guard let edit, inlineEdit === edit else { return }
            inlineEditor.tagField.becomeFirstResponder()
            revealInlineEditor()
        }
    }

    private func commitInlineTag() {
        guard let edit = inlineEdit, !inlineEditor.tagField.isHidden else { return }
        edit.tags = ReminderDetails.tags(from: (edit.tags + [inlineEditor.tagField.text ?? ""]).joined(separator: ","))
        inlineEditor.setTagEntryVisible(false)
        updateInlineControls()
    }

    private func resizeInlineEditor() {
        table.performBatchUpdates(nil) { [weak self] _ in self?.revealInlineEditor() }
    }

    private func captureInlineText(_ source: ReminderTextCapture.Source) {
        guard let edit = inlineEdit, !isUsingInlineTool else { return }
        isUsingInlineTool = true
        view.endEditing(true)
        textCapture.capture(source) { [weak self, weak edit] result in
            guard let self else { return }
            if let edit, inlineEdit === edit {
                switch result {
                case .success(let text):
                    if let text {
                        let current = (inlineEditor.titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        inlineEditor.titleField.text = current.isEmpty ? text : current + " " + text
                        inlineTitleChanged()
                    }
                case .failure(let error):
                    presentReminderError(error)
                }
            }
            resumeInlineEditing()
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

    private var canAnimateRows: Bool {
        view.window != nil && !table.isEditing && !UIAccessibility.isReduceMotionEnabled
    }

    private func render(animated: Bool = true, draftOrderChanged: Bool = false,
                        revealEditor: Bool = false, collapseRemovedRows: Bool = false) {
        let calendar = Calendar.current
        let now = Date.now
        let endOfToday = calendar.dateInterval(of: .day, for: now)?.end ?? now
        let query = search.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let order = store.reminderOrder
        let matching = all.filter { reminder in
            let details = detailsStore.details(for: reminder.calendarItemIdentifier)
            let wasVisible = pendingCompletions[reminder.calendarItemIdentifier]?.scope == scope
            if reminder.calendarItemIdentifier == inlineEdit?.id { return true }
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
        let animateChanges = animated && canAnimateRows
        if draftOrderChanged {
            guard snapshot.sectionIdentifiers != previous.sectionIdentifiers
                || snapshot.sectionIdentifiers.contains(where: {
                    snapshot.itemIdentifiers(inSection: $0) != previous.itemIdentifiers(inSection: $0)
                }) else { return }
        } else {
            let existing = Set(previous.itemIdentifiers)
            let resizing = updateVisibleInlineRows(in: snapshot, animated: animateChanges)
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter {
                $0 != activeInlineID && existing.contains($0) && !resizing.contains($0)
            })
        }
        let movedEditor = activeInlineID.map { id in
            snapshot.indexOfItem(id) != nil && (previous.indexOfItem(id) != snapshot.indexOfItem(id)
                || previous.sectionIdentifier(containingItem: id) != snapshot.sectionIdentifier(containingItem: id))
        } ?? false
        if movedEditor && inlineEditor.titleField.isFirstResponder { wantsInlineFocus = true }
        let collapsing: [(UIView, CALayer)] = animateChanges && collapseRemovedRows ? table.visibleCells.compactMap { cell in
            guard let path = table.indexPath(for: cell), let id = dataSource.itemIdentifier(for: path),
                  id != inlineEdit?.id, snapshot.indexOfItem(id) == nil,
                  let mask = animateRowContents(cell.contentView, expanding: false) else { return nil }
            return (cell.contentView, mask)
        } : []
        let deferEmptyState = animateChanges && collapseRemovedRows && displayed.isEmpty
        dataSource.apply(snapshot, animatingDifferences: animateChanges) { [weak self] in
            for (contents, mask) in collapsing where contents.layer.mask === mask { contents.layer.mask = nil }
            guard let self else { return }
            if movedEditor || revealEditor { revealInlineEditor() }
            if deferEmptyState { updateEmptyState(query: query) }
        }
        if revealEditor {
            table.layoutIfNeeded()
            if let draftCell, let path = table.indexPath(for: draftCell),
               table.indexPathsForVisibleRows?.contains(path) == true { revealDraftIfNeeded() }
        }
        if draftOrderChanged { return }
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
        if !deferEmptyState { updateEmptyState(query: query) }
    }

    private func updateVisibleInlineRows(in snapshot: NSDiffableDataSourceSnapshot<GroupID, String>,
                                         animated: Bool) -> Set<String> {
        let changes: [(ReminderCell, String, ReminderInlineEditor?)] = table.visibleCells.compactMap { visible in
            guard let cell = visible as? ReminderCell, let path = table.indexPath(for: cell),
                  let id = dataSource.itemIdentifier(for: path), snapshot.indexOfItem(id) != nil else { return nil }
            let editor = id == inlineEdit?.id ? inlineEditor : nil
            guard cell.inlineEditor !== editor else { return nil }
            return (cell, id, editor)
        }
        guard !changes.isEmpty else { return [] }

        // Keep the cell and its current height as the starting point for the table's resize.
        let resize = {
            self.table.beginUpdates()
            for (cell, id, editor) in changes {
                if let reminder = self.rowsByID[id] { self.configureReminderCell(cell, reminder: reminder, id: id) }
                cell.setInlineEditor(editor, animated: animated)
            }
            self.table.endUpdates()
        }
        if animated { resize() }
        else { UIView.performWithoutAnimation(resize) }
        return Set(changes.map { $0.1 })
    }

    private func revealDraftIfNeeded() {
        guard wantsDraftReveal, let draftCell,
              animateRowContents(draftCell.contentView, expanding: true) != nil else { return }
        wantsDraftReveal = false
    }

    @discardableResult
    private func animateRowContents(_ contents: UIView, expanding: Bool) -> CALayer? {
        let bounds = contents.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let prior = contents.layer.mask as? CAShapeLayer
        let visiblePath = (prior?.presentation() ?? prior)?.path
        let mask = CAShapeLayer()
        let open = UIBezierPath(rect: bounds).cgPath
        let closed = UIBezierPath(rect: CGRect(x: 0, y: 0, width: bounds.width, height: 0.1)).cgPath
        mask.frame = bounds
        mask.path = expanding ? open : closed
        contents.layer.mask = mask

        let clip = CABasicAnimation(keyPath: "path")
        clip.fromValue = expanding ? closed : (visiblePath ?? open)
        clip.toValue = mask.path
        clip.duration = expanding ? 0.28 : ReminderCompletionPresentation.collapseDuration
        clip.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        if expanding {
            CATransaction.setCompletionBlock { [weak contents, weak mask] in
                if let mask, contents?.layer.mask === mask { contents?.layer.mask = nil }
            }
        }
        mask.add(clip, forKey: "reveal")
        CATransaction.commit()
        return mask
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
        guard let id = dataSource.itemIdentifier(for: indexPath), id != activeInlineID else { return nil }
        return rowsByID[id]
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
        let showsEmptyState = visible.isEmpty && inlineEdit == nil
        emptyState.isHidden = !showsEmptyState
        table.accessibilityElementsHidden = showsEmptyState
        guard showsEmptyState else { return }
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
        addButton.isHidden = !authorized || !canAdd || table.isEditing || search.isActive || inlineEdit != nil
        let bottomInset: CGFloat = addButton.isHidden ? 0 : 76
        table.contentInset.bottom = bottomInset
        table.verticalScrollIndicatorInsets.bottom = bottomInset
        if table.isEditing {
            updateSelectionMenu()
            return
        }
        let isEditingReminder = inlineEdit != nil
        let searchController = authorized && !isEditingReminder ? search : nil
        if navigationItem.searchController !== searchController { navigationItem.searchController = searchController }
        if let options = navigationItem.rightBarButtonItems?.last {
            inlineSaveButton.isEnabled = !inlineTitle.isEmpty && !isFinishingInline
            let items: [UIBarButtonItem] = isEditingReminder
                ? [inlineSaveButton, options]
                : (hasDraft ? [cancelDraftButton, options] : [options])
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
            if list.allowsContentModifications {
                options.append(csvImporter.action(existingListID: listID))
            }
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
        shareList(list, reminders: reminders)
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
        finishInlineEditing { [weak self] in self?.applySelectionMode(selecting) }
    }

    private func applySelectionMode(_ selecting: Bool, collapseRemovedRows: Bool = false) {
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
        render(collapseRemovedRows: collapseRemovedRows)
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
        let title = ids.count == 1 ? String(localized: "Delete reminder?") : String(localized: "Delete selected reminders?")
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                try store.deleteReminders(ids)
                let deleted = Set(ids)
                all.removeAll { deleted.contains($0.calendarItemIdentifier) }
                applySelectionMode(false, collapseRemovedRows: true)
            } catch {
                presentReminderError(error)
            }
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
        finishInlineEditing { [weak self] in self?.applyScope(scope) }
    }

    private func applyScope(_ scope: ReminderScope) {
        if table.isEditing { setSelecting(false) }
        self.scope = scope
        search.isActive = false
        search.searchBar.text = nil
        render(animated: false)
    }

    private func editList(_ list: EKCalendar?) {
        let editor = ReminderListEditorViewController(list: list) { [weak self] id in
            self?.select(.list(id))
            self?.reload()
        }
        present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func deleteList(_ list: EKCalendar) {
        confirmListDeletion(list) { [weak self] in
            self?.clearInlineEditor()
            self?.select(.all)
            self?.reload()
        }
    }

    private func completeInlineReminder() {
        guard let edit = inlineEdit, !inlineTitle.isEmpty, let activeInlineID,
              let path = dataSource.indexPath(for: activeInlineID) else { return }
        finishInlineEditing { [weak self] in
            guard let id = edit.persistedID else { return }
            self?.toggleCompletion(id, fallbackRow: path.row)
        }
    }

    private func toggleCompletion(_ id: String, fallbackRow: Int? = nil) {
        guard completionOperations.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { completionOperations.remove(id) }
            await applyCompletionTap(id, fallbackRow: fallbackRow)
        }
    }

    private func applyCompletionTap(_ id: String, fallbackRow: Int?) async {
        // Saving inline changes can move the reminder out of the current filter.
        guard let row = dataSource.indexPath(for: id)?.row ?? fallbackRow,
              let reminder = rowsByID[id] ?? all.first(where: { $0.calendarItemIdentifier == id }) else { return }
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
                                                       row: row, undo: undo, removal: removal)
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
        render(collapseRemovedRows: true)
        reload()
    }
}

extension RemindersViewController: UITableViewDelegate, UISearchResultsUpdating, UITextFieldDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        if searchController.searchBar.searchTextField.isFirstResponder, inlineEdit != nil {
            finishInlineEditing()
        } else {
            render(animated: false)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === inlineEditor.tagField {
            inlineEditor.titleField.becomeFirstResponder()
            commitInlineTag()
            resizeInlineEditor()
        } else {
            finishInlineEditing(startAnother: hasDraft && !inlineTitle.isEmpty)
        }
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard textField === inlineEditor.titleField || textField === inlineEditor.tagField,
              let edit = inlineEdit, !isUsingInlineTool else { return }
        // The title and tag fields share one editing session. UIKit finishes the old field first.
        DispatchQueue.main.async { [weak self, weak edit] in
            guard let self, let edit, inlineEdit === edit, !wantsInlineFocus, !isUsingInlineTool,
                  !inlineEditor.titleField.isFirstResponder, !inlineEditor.tagField.isFirstResponder else { return }
            finishInlineEditing()
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if inlineEditor.titleField.isFirstResponder || inlineEditor.tagField.isFirstResponder {
            finishInlineEditing()
        }
    }

    private func reminderCell(in tableView: UITableView, at indexPath: IndexPath, id: String) -> UITableViewCell? {
        guard let reminder = rowsByID[id] else { return nil }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "Reminder", for: indexPath) as? ReminderCell else {
            return UITableViewCell()
        }
        configureReminderCell(cell, reminder: reminder, id: id)
        cell.setInlineEditor(id == inlineEdit?.id ? inlineEditor : nil, animated: false)
        return cell
    }

    private func configureReminderCell(_ cell: ReminderCell, reminder: EKReminder, id: String) {
        let annotations = detailsStore.details(for: id)
        let due = ReminderDue(reminder.dueDateComponents)
        var details = [due?.label].compactMap { $0 }
        details += scheduleDetails(reminder, due: due, annotations: annotations)
        if reminder.priority > 0 {
            let priority = ReminderEditorViewController.priorityName(reminder.priority)
            details.append(String(localized: "\(priority) priority"))
        }
        if scope.listID == nil, let list = reminder.calendar { details.append(list.title) }
        for tag in annotations.tags { details.append("#" + tag) }
        if !annotations.steps.isEmpty {
            let done = annotations.steps.filter(\.isComplete).count
            let total = annotations.steps.count
            details.append(String(localized: "\(done)/\(total) subtasks"))
        }
        if let host = reminder.url?.host { details.append(host) }
        if let notes = reminder.notes?.split(whereSeparator: \.isNewline).first {
            details.append(notes.count > 120 ? String(notes.prefix(120)) + "…" : String(notes))
        }
        let canEdit = reminder.calendar.allowsContentModifications && !table.isEditing
        let edit: (() -> Void)? = canEdit ? { [weak self] in
            guard let self, let current = rowsByID[id] else { return }
            beginInlineEditing(current)
        } : nil
        cell.configure(title: reminder.title ?? "", location: ReminderLocation(reminder: reminder),
                       details: details, completed: pendingCompletions[id]?.completed ?? reminder.isCompleted,
                       canComplete: canEdit, flagged: annotations.isFlagged, edit: edit) {
            [weak self] in self?.toggleCompletion(id)
        }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if cell === draftCell { revealDraftIfNeeded() }
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        guard let id = dataSource.itemIdentifier(for: indexPath), id != activeInlineID else { return nil }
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
        beginInlineEditing(reminder)
    }

    private func toggleFlag(_ id: String) throws {
        var details = detailsStore.details(for: id)
        details.isFlagged.toggle()
        try detailsStore.save(details, id: id)
        ReminderChangeNotifications.committed(.edited)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard !tableView.isEditing, inlineEdit == nil, let reminder = item(at: indexPath) else { return nil }
        let id = reminder.calendarItemIdentifier
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self, let item = rowsByID[id] else { return nil }
            let flagged = detailsStore.details(for: id).isFlagged
            let flag = UIAction(title: flagged ? String(localized: "Unflag") : String(localized: "Flag"),
                                image: UIImage(systemName: flagged ? "flag.slash" : "flag")) { [weak self] _ in
                do { try self?.toggleFlag(id) } catch { self?.presentReminderError(error) }
            }
            let copy = UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = item.title
            }
            guard item.calendar.allowsContentModifications else { return UIMenu(children: [flag, copy]) }
            let details = UIAction(title: String(localized: "Details"), image: UIImage(systemName: "info.circle")) {
                [weak self] _ in
                let editor = ReminderEditorViewController(reminder: item, listID: item.calendar.calendarIdentifier,
                                                          focusNewTitle: false) { [weak self] in self?.reload() }
                self?.present(UINavigationController(rootViewController: editor), animated: true)
            }
            let delete = UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"),
                                  attributes: .destructive) { [weak self] _ in self?.confirmDeletion([id]) }
            let complete = UIAction(title: item.isCompleted ? String(localized: "Mark as Incomplete") : String(localized: "Mark as Completed"),
                                    image: UIImage(systemName: item.isCompleted ? "circle" : "checkmark.circle")) {
                [weak self] _ in self?.toggleCompletion(id)
            }
            let actions = UIMenu(options: .displayInline, preferredElementSize: .medium, children: [details, flag, delete])
            var children: [UIMenuElement] = [actions, complete]
            let destinations = store.lists.filter { $0.allowsContentModifications && $0.calendarIdentifier != item.calendar.calendarIdentifier }
            if !destinations.isEmpty {
                children.append(UIMenu(title: String(localized: "Move to List"), image: UIImage(systemName: "folder"),
                                       children: destinations.map { list in
                    UIAction(title: list.title) { [weak self] _ in
                        do { try self?.store.moveReminders([id], to: list.calendarIdentifier) }
                        catch { self?.presentReminderError(error) }
                    }
                }))
            }
            return UIMenu(children: children + [copy])
        }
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
                try toggleFlag(id)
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
                all.removeAll { $0.calendarItemIdentifier == id }
                reply(true)
                render(collapseRemovedRows: true)
            } catch {
                reply(false)
                presentReminderError(error)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}

extension UIViewController {
    func shareList(_ list: EKCalendar, reminders: [EKReminder]) {
        let rows = ReminderStore.shared.reminderOrder.sorted(reminders).compactMap { item -> String? in
            guard let title = item.title, !title.isEmpty else { return nil }
            return "• " + title
        }
        let body = ([list.title] + rows).joined(separator: "\n")
        let activity = UIActivityViewController(activityItems: [body], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.last
        present(activity, animated: true)
    }

    func confirmListDeletion(_ list: EKCalendar, didDelete: @escaping () -> Void = {}) {
        let name = list.title
        let alert = UIAlertController(title: String(localized: "Delete \(name)?"),
                                      message: String(localized: "This will delete the list and all its reminders."),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task {
                do {
                    try await ReminderStore.shared.deleteLists([list.calendarIdentifier])
                    didDelete()
                } catch {
                    self.presentReminderError(error)
                }
            }
        })
        present(alert, animated: true)
    }

}
