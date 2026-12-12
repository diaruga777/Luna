import EventKitUI
import UIKit

enum CalendarStyle: String, CaseIterable {
    case system = "System", colorful = "Colorful"

    static var current: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: "calendar.style") ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "calendar.style") }
    }

    @MainActor
    static func menu(changed: @escaping () -> Void = {}) -> UIMenu {
        UIMenu(title: String(localized: "Calendar Style"), image: UIImage(systemName: "calendar"),
               options: .singleSelection, children: allCases.map { style in
            UIAction(title: style.rawValue, state: style == current ? .on : .off) { _ in
                guard current != style else { return }
                current = style
                changed()
            }
        })
    }
}

// Both presentations share one selection, permission boundary, and EventKit session.
final class CalendarWorkspace: UINavigationController, EKEventEditViewDelegate, EKEventViewDelegate {
    let agenda = CalendarAgenda()
    var date = Date.now
    var extended = false
    private var refresh: Task<Void, Never>?
    private var allowed = false
    private var style = CalendarStyle.current

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = .systemRed
        navigationBar.tintColor = .label
        toolbar.tintColor = .label
        agenda.onError = { [weak self] error in
            if self?.presentedViewController == nil { self?.presentReminderError(error) }
        }
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification,
                     .EKEventStoreChanged, .NSCalendarDayChanged, ReminderChangeNotifications.didCommit] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        showCalendar()
    }

    @objc private nonisolated func changed() {
        Task { @MainActor [weak self] in
            self?.refresh?.cancel()
            self?.refresh = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                if allowed != (CalendarWallpaperStore.authorization == .fullAccess) || style != CalendarStyle.current {
                    showCalendar()
                } else if allowed {
                    reload()
                }
            }
        }
    }

    func showCalendar() {
        allowed = CalendarWallpaperStore.authorization == .fullAccess
        extended = false
        agenda.onChange = nil
        let root: UIViewController
        style = CalendarStyle.current
        let colorful = allowed && style == .colorful
        view.tintColor = colorful ? Colorful.accent : .systemRed
        setNavigationBarHidden(colorful, animated: false)
        if allowed {
            if colorful {
                setToolbarHidden(true, animated: false)
                root = ColorfulCalendarController(workspace: self)
            } else { root = SystemCalendarController(workspace: self) }
        } else {
            root = CalendarPermissionController()
            setToolbarHidden(true, animated: false)
        }
        setViewControllers([root], animated: false)
        reload()
    }

    func reload() { agenda.load(around: date, extended: extended, force: true) }

    func closeCalendar() { dismiss(animated: true) }

    func newEvent(on day: Date, at time: Date? = nil, allDay: Bool = false) {
        let calendar = Calendar.current
        let hour = min(23, calendar.component(.hour, from: .now) + 1)
        let midnight = calendar.startOfDay(for: day)
        let start = allDay ? midnight : time ?? calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? midnight
        let event = EKEvent(eventStore: agenda.store)
        event.calendar = agenda.store.defaultCalendarForNewEvents ?? agenda.calendars.first(where: \.allowsContentModifications)
        event.startDate = start
        event.endDate = calendar.advancing(start, by: 1, allDay ? .day : .hour)
        event.isAllDay = allDay
        edit(event)
    }

    func edit(_ event: EKEvent) {
        let editor = EKEventEditViewController()
        editor.eventStore = agenda.store
        editor.event = event
        editor.editViewDelegate = self
        editor.view.tintColor = view.tintColor
        present(editor, animated: true)
    }

    func open(_ item: AgendaEntry, from presenter: UIViewController? = nil) {
        let source = presenter ?? self
        if item.isReminder {
            do {
                let reminder = try ReminderStore.shared.reminder(id: item.id)
                let editor = ReminderEditorViewController(reminder: reminder, listID: nil) { [weak self] in self?.reload() }
                source.present(UINavigationController(rootViewController: editor), animated: true)
            } catch { source.presentReminderError(error) }
            return
        }
        guard let event = agenda.event(for: item) else {
            reload()
            let alert = UIAlertController(title: String(localized: "This event has changed."), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            source.present(alert, animated: true)
            return
        }
        let details = EKEventViewController()
        details.event = event
        details.allowsEditing = true
        details.allowsCalendarPreview = true
        details.delegate = self
        details.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak details] _ in
            details?.dismiss(animated: true)
        })
        source.present(UINavigationController(rootViewController: details), animated: true)
    }

    func toggle(_ item: AgendaEntry) {
        guard item.isReminder, item.writable else { return }
        do {
            try ReminderStore.shared.setCompletion(item.id, completed: !item.completed)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            reload()
        } catch { presentReminderError(error) }
    }

    func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
        controller.dismiss(animated: true)
        if action != .canceled { didEdit() }
    }

    func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) {
        controller.dismiss(animated: true)
        didEdit()
    }

    func didEdit() {
        ReminderChangeNotifications.checkForCalendarChanges()
        reload()
    }
}

private final class CalendarPermissionController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        update()
    }

    private func update() {
        let prompt = CalendarWallpaperStore.authorization == .notDetermined
        var content = UIContentUnavailableConfiguration.empty()
        content.image = UIImage(systemName: "calendar")
        content.text = String(localized: "Calendar Access")
        content.secondaryText = String(localized: "Allow full access to see and edit events from your calendars.")
        content.button = .prominentGlass()
        content.button.title = prompt ? String(localized: "Allow Access") : String(localized: "Open Settings")
        content.buttonProperties.primaryAction = UIAction { [weak self] _ in
            if prompt {
                Task {
                    do {
                        try await CalendarWallpaperStore.shared.requestAccess()
                        (self?.navigationController as? CalendarWorkspace)?.showCalendar()
                    } catch { self?.update() }
                }
            } else if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        contentUnavailableConfiguration = content
    }
}
