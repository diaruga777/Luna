import EventKit
import UIKit

final class ReminderEditorViewController: UIViewController {
    private let store = ReminderStore.shared
    private let id: String?
    private let didSave: () -> Void

    private let form = ReminderForm()
    private let text = ReminderForm.field(placeholder: String(localized: "What do you need to do?"), id: "reminder-text")
    private let notes = UITextView()
    private let link = ReminderForm.field(placeholder: "https://", id: "reminder-link")
    private let listButton = ReminderForm.menuButton(id: "reminder-list")
    private let schedule = UISegmentedControl(items: [
        String(localized: "None"), String(localized: "Date"), String(localized: "Date & Time")
    ])
    private let datePicker = UIDatePicker()
    private let repeatButton = ReminderForm.menuButton(id: "reminder-repeat")
    private let placeSwitch = UISwitch()
    private let address = ReminderForm.field(placeholder: String(localized: "Street address"), id: "reminder-address")
    private let proximityButton = ReminderForm.menuButton(id: "reminder-proximity")
    private let radiusButton = ReminderForm.menuButton(id: "reminder-radius")
    private let priorityButton = ReminderForm.menuButton(id: "reminder-priority")
    private let flagSwitch = UISwitch()

    private let initialDue: ReminderDue?
    private let initialRepeat: ReminderRepeat
    private let initialLocation: ReminderLocation?
    private var listID: String?
    private var repeatChoice: ReminderRepeat
    private var proximity: ReminderProximity
    private var radius: Int
    private var priority: Int
    private var saveTask: Task<Void, Never>?

    init(reminder: EKReminder? = nil, listID: String?, didSave: @escaping () -> Void) {
        id = reminder?.calendarItemIdentifier
        initialDue = ReminderDue(reminder?.dueDateComponents)
        initialRepeat = ReminderRepeat(reminder?.recurrenceRules?.first?.frequency)
        initialLocation = reminder?.alarms?.first(where: { $0.structuredLocation?.geoLocation != nil })
            .flatMap { alarm in
                guard let location = alarm.structuredLocation, let point = location.geoLocation else { return nil }
                return ReminderLocation(place: ReminderPlace(address: location.title ?? "", coordinate: point.coordinate),
                                        proximity: alarm.proximity == .leave ? .leaving : .arriving,
                                        radius: location.radius)
            }
        self.listID = reminder?.calendar?.calendarIdentifier ?? listID
        repeatChoice = initialRepeat
        proximity = initialLocation?.proximity ?? .arriving
        radius = initialLocation.map { Int($0.radius) } ?? 200
        priority = reminder?.priority ?? 0
        self.didSave = didSave
        super.init(nibName: nil, bundle: nil)
        text.text = reminder?.title
        notes.text = reminder?.notes
        link.text = reminder?.url?.absoluteString
        flagSwitch.isOn = id.map(store.isFlagged) ?? false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(reminder:listID:didSave:)") }

    override func loadView() { view = form }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = id == nil ? String(localized: "New Reminder") : String(localized: "Edit Reminder")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.saveTask?.cancel()
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "save-reminder"

        notes.font = .preferredFont(forTextStyle: .body)
        notes.adjustsFontForContentSizeCategory = true
        notes.backgroundColor = RemindersStyle.surface
        notes.layer.cornerRadius = 10
        notes.accessibilityLabel = String(localized: "Notes")
        notes.accessibilityIdentifier = "reminder-notes"
        notes.heightAnchor.constraint(equalToConstant: 82).isActive = true
        link.keyboardType = .URL
        link.autocapitalizationType = .none
        link.autocorrectionType = .no
        form.add(String(localized: "Reminder"), text)
        form.add(String(localized: "Notes"), notes)
        form.add(String(localized: "Link"), link)
        form.add(String(localized: "List"), listButton)
        form.add(String(localized: "Priority"), priorityButton)
        form.add(row: ReminderForm.toggle(String(localized: "Flag"), control: flagSwitch, id: "reminder-flag"))

        schedule.selectedSegmentIndex = initialDue.map { $0.includesTime ? 2 : 1 } ?? 0
        schedule.accessibilityLabel = String(localized: "Schedule")
        schedule.accessibilityIdentifier = "reminder-schedule"
        schedule.addAction(UIAction { [weak self] _ in self?.updateVisibility() }, for: .valueChanged)
        datePicker.date = initialDue?.date ?? Date.now.addingTimeInterval(3600)
        datePicker.accessibilityIdentifier = "reminder-due"
        form.add(String(localized: "When"), schedule, datePicker, repeatButton)

        placeSwitch.isOn = initialLocation != nil
        placeSwitch.addAction(UIAction { [weak self] _ in self?.updateVisibility() }, for: .valueChanged)
        address.text = initialLocation?.place.address
        form.add(row: ReminderForm.toggle(String(localized: "Location Alert"), control: placeSwitch, id: "reminder-location"))
        form.add(row: address)
        form.add(row: proximityButton)
        form.add(row: radiusButton)

        updateVisibility()
        updateMenus()
    }

    private func updateVisibility() {
        let hasDate = schedule.selectedSegmentIndex > 0
        datePicker.isHidden = !hasDate
        if hasDate { datePicker.datePickerMode = schedule.selectedSegmentIndex == 2 ? .dateAndTime : .date }
        repeatButton.isHidden = !hasDate
        address.isHidden = !placeSwitch.isOn
        proximityButton.isHidden = !placeSwitch.isOn
        radiusButton.isHidden = !placeSwitch.isOn
    }

    private func updateMenus() {
        let calendars = store.lists.filter(\.allowsContentModifications)
        let selectedName = (try? store.list(id: listID))?.title ?? String(localized: "Default List")
        listButton.configuration?.title = selectedName
        listButton.menu = UIMenu(children: calendars.map { calendar in
            let identifier = calendar.calendarIdentifier
            return UIAction(title: calendar.title, subtitle: calendar.source.title,
                            state: identifier == (listID ?? store.defaultList?.calendarIdentifier) ? .on : .off) {
                [weak self] _ in
                self?.listID = identifier
                self?.updateMenus()
            }
        })
        priorityButton.configuration?.title = Self.priorityName(priority)
        priorityButton.menu = UIMenu(children: [0, 9, 5, 1].map { value in
            UIAction(title: Self.priorityName(value), state: Self.priorityName(value) == Self.priorityName(priority) ? .on : .off) {
                [weak self] _ in
                self?.priority = value
                self?.updateMenus()
            }
        })
        let repeatTitle = repeatChoice.title
        repeatButton.configuration?.title = String(localized: "Repeat: \(repeatTitle)")
        repeatButton.menu = UIMenu(children: ReminderRepeat.allCases.map { option in
            UIAction(title: option.title, state: option == repeatChoice ? .on : .off) { [weak self] _ in
                self?.repeatChoice = option
                self?.updateMenus()
            }
        })
        proximityButton.configuration?.title = proximity.title
        proximityButton.menu = UIMenu(children: ReminderProximity.allCases.map { option in
            UIAction(title: option.title, state: option == proximity ? .on : .off) { [weak self] _ in
                self?.proximity = option
                self?.updateMenus()
            }
        })
        radiusButton.configuration?.title = String(localized: "\(radius) m")
        radiusButton.menu = UIMenu(children: [100, 200, 500, 1000].map { value in
            UIAction(title: String(localized: "\(value) m"), state: value == radius ? .on : .off) { [weak self] _ in
                self?.radius = value
                self?.updateMenus()
            }
        })
    }

    private static func priorityName(_ value: Int) -> String {
        switch value {
        case 1...4: return String(localized: "High")
        case 5: return String(localized: "Medium")
        case 6...9: return String(localized: "Low")
        default: return String(localized: "None")
        }
    }

    private func save() {
        guard saveTask == nil else { return }
        view.endEditing(true)
        isModalInPresentation = true
        navigationItem.rightBarButtonItem?.isEnabled = false

        let date = datePicker.date
        let due = schedule.selectedSegmentIndex == 0 ? nil
            : ReminderDue(date: schedule.selectedSegmentIndex == 2 ? date : Calendar.current.startOfDay(for: date),
                          includesTime: schedule.selectedSegmentIndex == 2)
        let repeatValue: ReminderRepeat? = due == nil ? (initialRepeat == .never ? nil : .never)
            : (repeatChoice == initialRepeat ? nil : repeatChoice)
        let addressText = (address.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let linkText = (link.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let useLocation = placeSwitch.isOn
        let locationChanged = useLocation != (initialLocation != nil)
            || (useLocation && (addressText != initialLocation?.place.address || proximity != initialLocation?.proximity
                                || radius != initialLocation.map { Int($0.radius) }))
        let text = self.text.text ?? ""
        let notes = self.notes.text ?? ""
        let flagged = flagSwitch.isOn

        saveTask = Task { [weak self] in
            guard let self else { return }
            defer {
                saveTask = nil
                isModalInPresentation = false
                navigationItem.rightBarButtonItem?.isEnabled = true
            }
            do {
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReminderProblem.emptyText }
                var draft = ReminderDraft(title: text, notes: notes, listID: listID, due: due,
                                          repeatChoice: repeatValue, priority: priority)
                if !linkText.isEmpty {
                    if let existing = id.flatMap({ try? self.store.reminder(id: $0).url }), existing.absoluteString == linkText {
                        draft.link = existing
                    } else {
                        guard let url = URL(string: linkText), let scheme = url.scheme?.lowercased(),
                              ["https", "http"].contains(scheme), url.host != nil else { throw ReminderProblem.invalidLink }
                        draft.link = url
                    }
                }
                if useLocation, locationChanged {
                    guard !addressText.isEmpty else { throw ReminderProblem.missingPlace }
                    let place: ReminderPlace
                    if let existing = initialLocation?.place, existing.address == addressText {
                        place = existing
                    } else {
                        place = try await ReminderPlace.resolve(addressText)
                    }
                    draft.location = ReminderLocation(place: place, proximity: proximity, radius: Double(radius))
                }
                try Task.checkCancellation()
                let reminder = try store.save(draft, editing: id, updateDue: initialDue != due, updateLocation: locationChanged)
                store.setFlagged(flagged, id: reminder.calendarItemIdentifier)
                didSave()
                dismiss(animated: true)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                presentReminderError(error)
            }
        }
    }
}
