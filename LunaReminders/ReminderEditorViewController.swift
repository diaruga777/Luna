import EventKit
import UIKit

final class ReminderEditorViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let store = ReminderStore.shared
    private var id: String?
    private var detailsID: String?
    private var details: ReminderDetails
    private var newPhotos: [UUID: Data] = [:]
    private let didSave: () -> Void
    var didClose: (() -> Void)?

    private let form = ReminderForm()
    private let text = ReminderForm.field(placeholder: String(localized: "Reminder title"), id: "reminder-text", inset: true)
    private let notes = UITextView()
    private let link = ReminderForm.field(placeholder: "https://", id: "reminder-link", inset: true)
    private let listButton = ReminderForm.menuButton(id: "reminder-list")
    private let sectionButton = ReminderForm.menuButton(id: "reminder-section")
    private let dateSwitch = UISwitch()
    private let timeSwitch = UISwitch()
    private let datePicker = UIDatePicker()
    private let repeatButton = ReminderForm.menuButton(id: "reminder-repeat")
    private let earlyAlertButton = ReminderForm.menuButton(id: "reminder-early-alert")
    private let placeSwitch = UISwitch()
    private let placeButton = UIButton(configuration: .tinted())
    private let proximityButton = ReminderForm.menuButton(id: "reminder-proximity")
    private let radiusButton = ReminderForm.menuButton(id: "reminder-radius")
    private let priorityButton = ReminderForm.menuButton(id: "reminder-priority")
    private let flagSwitch = UISwitch()
    private let urgentSwitch = UISwitch()
    private var isSaving = false
    private var focusedTitle = false
    private let focusNewTitle: Bool
    let isQuickComposer: Bool
    private var quickSchedulePanel: UIView?
    private var quickLocationPanel: UIView?
    private var quickScheduleButton: UIButton?
    private var quickLocationButton: UIButton?
    private var quickFlagButton: UIButton?

    private var savedDue: ReminderDue?
    private let initialDue: ReminderDue?
    private let initialLocation: ReminderLocation?
    private var savedRepeat: ReminderRepeat
    private var savedEarlyAlert: ReminderEarlyAlert
    private var earlyAlert: ReminderEarlyAlert
    private var savedLocation: ReminderLocation?
    private var selectedPlace: ReminderPlace?
    private var listID: String?
    private var repeatChoice: ReminderRepeat
    private var proximity: ReminderProximity
    private var radius: Int
    private var priority: Int

    init(reminder: EKReminder? = nil, listID: String?, suggestedDue: ReminderDue? = nil,
         initialText: String? = nil, focusNewTitle: Bool = true, quick: Bool = false,
         inlineChanges: InlineReminderEdit? = nil, didSave: @escaping () -> Void) {
        id = reminder?.calendarItemIdentifier
        detailsID = id
        details = ReminderDetailsStore.shared.details(for: id)
        savedDue = ReminderDue(reminder?.dueDateComponents) ?? suggestedDue
        savedRepeat = ReminderRepeat(rules: reminder?.recurrenceRules)
        savedEarlyAlert = ReminderEarlyAlert(reminder: reminder)
        earlyAlert = savedEarlyAlert
        savedLocation = ReminderLocation(reminder: reminder)
        if let inlineChanges {
            initialDue = reminder == nil || inlineChanges.due != inlineChanges.originalDue ? inlineChanges.due : savedDue
            initialLocation = inlineChanges.location != inlineChanges.originalLocation ? inlineChanges.location : savedLocation
            if inlineChanges.isFlagged != inlineChanges.originalDetails.isFlagged { details.isFlagged = inlineChanges.isFlagged }
            if inlineChanges.tags != inlineChanges.originalDetails.tags { details.tags = inlineChanges.tags }
        } else {
            initialDue = savedDue
            initialLocation = savedLocation
        }
        self.listID = reminder?.calendar?.calendarIdentifier ?? listID
        repeatChoice = savedRepeat
        selectedPlace = initialLocation?.place
        proximity = initialLocation?.proximity ?? .arriving
        radius = initialLocation.flatMap { Int(exactly: $0.radius.rounded()) } ?? 200
        priority = reminder?.priority ?? 0
        self.didSave = didSave
        self.focusNewTitle = focusNewTitle
        isQuickComposer = quick
        super.init(nibName: nil, bundle: nil)
        text.text = initialText ?? reminder?.title
        notes.text = reminder?.notes
        link.text = reminder?.url?.absoluteString
        flagSwitch.isOn = details.isFlagged
        urgentSwitch.isOn = details.alarmID != nil && (inlineChanges == nil || initialDue == savedDue
            || (initialDue?.includesTime == true && (initialDue?.date ?? .distantPast) > .now))
        urgentSwitch.isEnabled = reminder?.isCompleted != true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(reminder:listID:didSave:)") }

    override func loadView() { view = form }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        didClose?()
    }

    private func close() {
        let didClose = didClose
        dismiss(animated: true, completion: didClose)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = isQuickComposer ? String(localized: "Quick Reminder")
            : id == nil ? String(localized: "New Reminder") : String(localized: "Edit Reminder")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.close()
        })
        let saveAction = UIAction { [weak self] _ in self?.save() }
        navigationItem.rightBarButtonItem = isQuickComposer
            ? UIBarButtonItem(title: String(localized: "Add"), style: .prominent, target: nil, action: nil)
            : UIBarButtonItem(systemItem: .save, primaryAction: saveAction)
        if isQuickComposer { navigationItem.rightBarButtonItem?.primaryAction = saveAction }
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "save-reminder"
        text.addAction(UIAction { [weak self] _ in self?.updateSaveAvailability() }, for: .editingChanged)
        updateSaveAvailability()

        notes.font = .preferredFont(forTextStyle: .body)
        notes.adjustsFontForContentSizeCategory = true
        notes.backgroundColor = RemindersStyle.surface
        notes.layer.cornerRadius = 10
        notes.accessibilityLabel = String(localized: "Notes")
        notes.accessibilityIdentifier = "reminder-notes"
        notes.heightAnchor.constraint(greaterThanOrEqualToConstant: isQuickComposer ? 48 : 72).isActive = true
        notes.isScrollEnabled = false
        let notesLabel = UILabel()
        notesLabel.text = String(localized: "Notes")
        notesLabel.font = .preferredFont(forTextStyle: .subheadline)
        notesLabel.adjustsFontForContentSizeCategory = true
        notesLabel.textColor = .secondaryLabel
        notesLabel.isAccessibilityElement = false
        link.keyboardType = .URL
        link.autocapitalizationType = .none
        link.autocorrectionType = .no
        text.accessibilityLabel = String(localized: "Title")

        dateSwitch.isOn = initialDue != nil
        timeSwitch.isOn = initialDue?.includesTime == true
        dateSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if !dateSwitch.isOn { timeSwitch.setOn(false, animated: !UIAccessibility.isReduceMotionEnabled) }
            updateVisibility(animated: true)
        }, for: .valueChanged)
        timeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if timeSwitch.isOn { dateSwitch.setOn(true, animated: !UIAccessibility.isReduceMotionEnabled) }
            updateVisibility(animated: true)
        }, for: .valueChanged)
        urgentSwitch.addAction(UIAction { [weak self] _ in
            guard let self, urgentSwitch.isOn else { return }
            dateSwitch.setOn(true, animated: !UIAccessibility.isReduceMotionEnabled)
            timeSwitch.setOn(true, animated: !UIAccessibility.isReduceMotionEnabled)
            updateVisibility(animated: true)
        }, for: .valueChanged)
        datePicker.date = initialDue?.date ?? Date.now.addingTimeInterval(3600)
        datePicker.preferredDatePickerStyle = .compact
        datePicker.accessibilityIdentifier = "reminder-due"
        if isQuickComposer {
            datePicker.addAction(UIAction { [weak self] _ in self?.updateQuickControls() }, for: .valueChanged)
        }
        let dateControls = ReminderForm.panel([
            ReminderForm.toggle(String(localized: "Date"), control: dateSwitch, id: "reminder-date"),
            ReminderForm.toggle(String(localized: "Time"), control: timeSwitch, id: "reminder-time"),
            datePicker, repeatButton, earlyAlertButton,
            ReminderForm.toggle(String(localized: "Urgent Alarm"), control: urgentSwitch, id: "reminder-urgent")
        ])
        placeSwitch.isOn = initialLocation != nil
        placeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if isQuickComposer, placeSwitch.isOn, selectedPlace == nil {
                placeSwitch.isOn = false
                showPlacePicker()
            }
            updateVisibility(animated: true)
        }, for: .valueChanged)
        placeButton.configuration?.image = UIImage(systemName: "mappin.and.ellipse")
        placeButton.configuration?.imagePadding = 10
        placeButton.contentHorizontalAlignment = .leading
        placeButton.accessibilityIdentifier = "reminder-place"
        let placeHeight = placeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        placeHeight.priority = .defaultHigh
        placeHeight.isActive = true
        placeButton.addAction(UIAction { [weak self] _ in self?.showPlacePicker() }, for: .touchUpInside)
        updatePlaceButton()
        let location = ReminderForm.toggle(String(localized: "Location Alert"), control: placeSwitch, id: "reminder-location")
        let locationControls = [location, placeButton, proximityButton, radiusButton]
        if isQuickComposer {
            buildQuickComposer(notesLabel: notesLabel, schedule: dateControls, locationControls: locationControls)
        } else {
            form.add(row: ReminderForm.panel([text, notesLabel, notes]))
            form.add(String(localized: "Schedule"), dateControls)
            form.add(String(localized: "List"), ReminderForm.panel([listButton, sectionButton]))
            buildFullOptions(locationControls)
        }

        updateVisibility()
        updateMenus()
    }

    private func buildFullOptions(_ locationControls: [UIView]) {
        var detailsConfig = UIButton.Configuration.tinted()
        detailsConfig.title = String(localized: "Tags, Subtasks & Photos")
        detailsConfig.image = UIImage(systemName: "chevron.right")
        detailsConfig.imagePlacement = .trailing
        detailsConfig.imagePadding = 10
        let detailsButton = UIButton(configuration: detailsConfig, primaryAction: UIAction { [weak self] _ in
            self?.showDetails()
        })
        detailsButton.contentHorizontalAlignment = .leading
        detailsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        link.accessibilityLabel = String(localized: "Link")
        form.add(String(localized: "Options"), ReminderForm.panel([
            detailsButton, ReminderForm.toggle(String(localized: "Flag"), control: flagSwitch, id: "reminder-flag"),
            priorityButton, link
        ] + locationControls))
    }

    private func buildQuickComposer(notesLabel: UILabel, schedule: UIView, locationControls: [UIView]) {
        let scheduleButton = quickControl("Schedule", symbol: "calendar.badge.clock", id: "quick-reminder-schedule") { [weak self] in
            guard let self, let panel = quickSchedulePanel else { return }
            if panel.isHidden, !dateSwitch.isOn {
                dateSwitch.isOn = true
                timeSwitch.isOn = true
            }
            panel.isHidden.toggle()
            updateVisibility(animated: true)
        }
        let locationButton = quickControl("Location", symbol: "location", id: "quick-reminder-location") { [weak self] in
            guard let self, let panel = quickLocationPanel else { return }
            if selectedPlace == nil {
                showPlacePicker()
            } else {
                panel.isHidden.toggle()
                updateVisibility(animated: true)
            }
        }
        let flagButton = quickControl("Flag", symbol: "flag", id: "quick-reminder-flag") { [weak self] in
            guard let self else { return }
            flagSwitch.isOn.toggle()
            updateQuickControls()
        }
        quickScheduleButton = scheduleButton
        quickLocationButton = locationButton
        quickFlagButton = flagButton

        let tools = UIStackView(arrangedSubviews: [scheduleButton, locationButton, flagButton])
        tools.distribution = .fillEqually
        tools.spacing = 8
        let location = ReminderForm.panel(locationControls)
        quickSchedulePanel = schedule
        quickLocationPanel = location
        schedule.isHidden = initialDue == nil
        location.isHidden = initialLocation == nil
        form.add(row: ReminderForm.panel([listButton, sectionButton, text, notesLabel, notes, tools], spacing: 6))
        form.add(row: schedule)
        form.add(row: location)
    }

    private func quickControl(_ label: LocalizedStringResource, symbol: String, id: String,
                              action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = UIImage(systemName: symbol)
        configuration.cornerStyle = .medium
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = String(localized: label)
        button.accessibilityIdentifier = id
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func updateQuickControls() {
        quickScheduleButton?.configuration?.image = UIImage(systemName: dateSwitch.isOn ? "calendar.badge.checkmark" : "calendar.badge.clock")
        quickLocationButton?.configuration?.image = UIImage(systemName: placeSwitch.isOn ? "location.fill" : "location")
        quickFlagButton?.configuration?.image = UIImage(systemName: flagSwitch.isOn ? "flag.fill" : "flag")
        quickScheduleButton?.accessibilityValue = dateSwitch.isOn ? datePicker.date.formatted(
            date: .abbreviated, time: timeSwitch.isOn ? .shortened : .omitted
        ) : nil
        quickLocationButton?.accessibilityValue = placeSwitch.isOn ? selectedPlace?.address : nil
        quickFlagButton?.accessibilityValue = flagSwitch.isOn ? String(localized: "On") : String(localized: "Off")
    }

    private func updatePlaceButton() {
        placeButton.configuration?.title = selectedPlace?.address ?? String(localized: "Choose Location")
    }

    private func showPlacePicker() {
        let picker = ReminderLocationPickerViewController(place: selectedPlace, radius: Double(radius)) { [weak self] place in
            guard let self else { return }
            selectedPlace = place
            updatePlaceButton()
            if isQuickComposer {
                placeSwitch.isOn = true
                quickLocationPanel?.isHidden = false
                updateVisibility()
            }
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func updateVisibility(animated: Bool = false) {
        let mode: UIDatePicker.Mode = timeSwitch.isOn ? .dateAndTime : .date
        if datePicker.datePickerMode != mode { datePicker.datePickerMode = mode }
        if !timeSwitch.isOn && urgentSwitch.isOn && urgentSwitch.isEnabled {
            urgentSwitch.setOn(false, animated: animated && !UIAccessibility.isReduceMotionEnabled)
        }
        updateQuickControls()
        form.updateLayout(animated: animated) {
            self.datePicker.isHidden = !self.dateSwitch.isOn
            self.repeatButton.isHidden = !self.dateSwitch.isOn
            self.earlyAlertButton.isHidden = !self.timeSwitch.isOn
            self.placeButton.isHidden = !self.placeSwitch.isOn
            self.proximityButton.isHidden = !self.placeSwitch.isOn
            self.radiusButton.isHidden = !self.placeSwitch.isOn
        }
    }

    private func updateSaveAvailability() {
        navigationItem.rightBarButtonItem?.isEnabled = !isSaving
            && !(text.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        focusTitleIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focusTitleIfNeeded()
    }

    private func focusTitleIfNeeded() {
        if id == nil, focusNewTitle, !focusedTitle {
            focusedTitle = text.becomeFirstResponder()
        }
    }

    private func updateSectionMenu() {
        let sections = (try? store.list(id: listID)).map { ReminderSections.items(in: $0.calendarIdentifier) } ?? []
        sectionButton.isHidden = sections.isEmpty
        let current = sections.first { $0.id == details.sectionID }
        let none = String(localized: "No Section")
        sectionButton.configuration?.title = current?.name ?? none
        sectionButton.accessibilityLabel = String(localized: "Section")
        sectionButton.accessibilityValue = current?.name ?? none
        let clear = UIAction(title: none, state: current == nil ? .on : .off) { [weak self] _ in
            self?.details.sectionID = nil
            self?.updateSectionMenu()
        }
        sectionButton.menu = UIMenu(children: [clear] + sections.map { section in
            UIAction(title: section.name, state: current?.id == section.id ? .on : .off) { [weak self] _ in
                self?.details.sectionID = section.id
                self?.updateSectionMenu()
            }
        })
    }

    private func updateMenus() {
        updateEarlyAlertMenu()
        let calendars = store.lists.filter(\.allowsContentModifications)
        let selectedName = (try? store.list(id: listID))?.title ?? String(localized: "Default List")
        listButton.configuration?.title = selectedName
        listButton.menu = UIMenu(children: calendars.map { calendar in
            let identifier = calendar.calendarIdentifier
            let icon = ReminderListProfiles.profile(for: identifier).iconImage
            return UIAction(title: calendar.title, subtitle: calendar.source.title, image: icon,
                            state: identifier == (listID ?? store.defaultList?.calendarIdentifier) ? .on : .off) {
                [weak self] _ in
                guard let self else { return }
                if listID != identifier { details.sectionID = nil }
                listID = identifier
                updateMenus()
            }
        })
        updateSectionMenu()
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
        let repeatActions = ReminderRepeat.presets.map { option in
            UIAction(title: option.title, state: option == repeatChoice ? .on : .off) { [weak self] _ in
                self?.repeatChoice = option
                self?.updateMenus()
            }
        }
        let customRepeat = UIAction(title: String(localized: "Custom Repeat…"),
                                    state: ReminderRepeat.presets.contains(repeatChoice) ? .off : .on) { [weak self] _ in
            self?.showRepeatEditor()
        }
        repeatButton.menu = UIMenu(children: repeatActions + [customRepeat])
        proximityButton.configuration?.title = proximity.title
        proximityButton.menu = UIMenu(children: ReminderProximity.allCases.map { option in
            UIAction(title: option.title, state: option == proximity ? .on : .off) { [weak self] _ in
                self?.proximity = option
                self?.updateMenus()
            }
        })
        radiusButton.configuration?.title = Self.radiusName(radius)
        let presets = [0, 100, 200, 500, 1000].map { value in
            UIAction(title: Self.radiusName(value), state: value == radius ? .on : .off) { [weak self] _ in
                self?.radius = value
                self?.updateMenus()
            }
        }
        let custom = UIAction(title: String(localized: "Custom Radius…")) { [weak self] _ in self?.editRadius() }
        radiusButton.menu = UIMenu(children: presets + [custom])
    }

    private func showRepeatEditor() {
        let pattern = repeatChoice.editablePattern ?? ReminderRepeatPattern(frequency: .weekly)
        let editor = ReminderRepeatEditorViewController(pattern: pattern, dueDate: datePicker.date) { [weak self] updated in
            self?.repeatChoice = .pattern(updated)
            self?.updateMenus()
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    private func updateEarlyAlertMenu() {
        let choices: [ReminderEarlyAlert] = [.off] + [5, 15, 30, 60, 120, 1440, 2880, 10080].map(ReminderEarlyAlert.minutesBefore)
        earlyAlertButton.configuration?.title = String(localized: "Early Alert")
        let selection = Self.earlyAlertLabel(earlyAlert)
        earlyAlertButton.configuration?.subtitle = selection
        earlyAlertButton.accessibilityLabel = String(localized: "Early Alert")
        earlyAlertButton.accessibilityValue = selection
        let actions = choices.map { choice in
            UIAction(title: Self.earlyAlertLabel(choice), state: earlyAlert == choice ? .on : .off) { [weak self] _ in
                self?.earlyAlert = choice
                self?.updateEarlyAlertMenu()
            }
        }
        let custom = UIAction(title: String(localized: "Custom…")) { [weak self] _ in self?.editEarlyAlert() }
        earlyAlertButton.menu = UIMenu(children: actions + [custom])
    }

    private static func earlyAlertLabel(_ choice: ReminderEarlyAlert) -> String {
        guard case let .minutesBefore(minutes) = choice else { return String(localized: "None") }
        let duration = Duration.seconds(Double(minutes) * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))
        return String(localized: "\(duration) before")
    }

    private func editEarlyAlert() {
        let alert = UIAlertController(title: String(localized: "Minutes Before Due Time"), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .numberPad
            if case let .minutesBefore(minutes) = self.earlyAlert {
                field.text = minutes.formatted(.number.grouping(.never))
            }
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            guard let minutes = try? Int(text, format: .number), minutes > 0,
                  datePicker.date.addingTimeInterval(-Double(minutes) * 60) >= .distantPast else {
                presentReminderError(ReminderProblem.invalidEarlyAlert)
                return
            }
            earlyAlert = .minutesBefore(minutes)
            updateEarlyAlertMenu()
        })
        present(alert, animated: true)
    }

    private static func radiusName(_ value: Int) -> String {
        value == 0 ? String(localized: "Automatic Radius") : String(localized: "\(value) m")
    }

    private func editRadius() {
        let alert = UIAlertController(title: String(localized: "Radius in Metres"), message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.keyboardType = .numberPad
            $0.text = self.radius.formatted(.number.grouping(.never))
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            if let value = try? Int(text, format: .number), value >= 0 {
                radius = value
                updateMenus()
            }
        })
        present(alert, animated: true)
    }

    private static func priorityName(_ value: Int) -> String {
        switch value {
        case 1...4: return String(localized: "High")
        case 5: return String(localized: "Medium")
        case 6...9: return String(localized: "Low")
        default: return String(localized: "None")
        }
    }

    private func showDetails() {
        let controller = ReminderDetailsViewController(details: details, newPhotos: newPhotos) { [weak self] details, photos in
            self?.details = details
            self?.newPhotos = photos
        }
        navigationController?.pushViewController(controller, animated: true)
    }

    private func save() {
        guard !isSaving else { return }
        view.endEditing(true)
        isSaving = true
        view.isUserInteractionEnabled = false
        navigationController?.isModalInPresentation = true
        navigationItem.leftBarButtonItem?.isEnabled = false
        navigationItem.rightBarButtonItem?.isEnabled = false
        Task {
            await saveChanges()
            isSaving = false
            view.isUserInteractionEnabled = true
            navigationController?.isModalInPresentation = false
            navigationItem.leftBarButtonItem?.isEnabled = true
            updateSaveAvailability()
        }
    }

    private func saveChanges() async {

        let date = datePicker.date
        let due = dateSwitch.isOn
            ? ReminderDue(date: timeSwitch.isOn ? date : Calendar.current.startOfDay(for: date),
                          includesTime: timeSwitch.isOn) : nil
        let repeatValue: ReminderRepeat? = due == nil ? (savedRepeat == .never ? nil : .never)
            : (repeatChoice == savedRepeat ? nil : repeatChoice)
        let effectiveEarlyAlert = due?.includesTime == true ? earlyAlert : .off
        let earlyAlertChange = effectiveEarlyAlert == savedEarlyAlert ? nil : effectiveEarlyAlert
        let linkText = (link.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let useLocation = placeSwitch.isOn
        let locationChanged = useLocation != (savedLocation != nil)
            || (useLocation && (selectedPlace != savedLocation?.place || proximity != savedLocation?.proximity
                                || radius != savedLocation.flatMap { Int(exactly: $0.radius.rounded()) }))
        let text = self.text.text ?? ""
        let notes = self.notes.text ?? ""
        details.isFlagged = flagSwitch.isOn

        do {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReminderProblem.emptyReminderTitle }
            var draft = ReminderDraft(title: text, notes: notes, listID: listID, due: due,
                                      repeatChoice: repeatValue, earlyAlert: earlyAlertChange, priority: priority)
            if !linkText.isEmpty {
                if let existing = id.flatMap({ try? store.reminder(id: $0).url }), existing.absoluteString == linkText {
                    draft.link = existing
                } else {
                    guard let url = URL(string: linkText), let scheme = url.scheme?.lowercased(),
                          ["https", "http"].contains(scheme), url.host != nil else { throw ReminderProblem.invalidLink }
                    draft.link = url
                }
            }
            if useLocation {
                guard let selectedPlace else { throw ReminderProblem.missingPlace }
                if locationChanged {
                    draft.location = ReminderLocation(place: selectedPlace, proximity: proximity, radius: Double(radius))
                }
            }
            let existing = id.flatMap { try? store.reminder(id: $0) }
            let alarm = details.alarmID
            var replacement: UUID?
            if urgentSwitch.isOn, urgentSwitch.isEnabled, alarm == nil || due != savedDue || existing?.title != text {
                replacement = try await ReminderAlarms.schedule(title: text, due: due)
            }
            var savedAlarm = false
            defer { if !savedAlarm { ReminderAlarms.cancel(replacement) } }
            var updatedDetails = details
            updatedDetails.alarmID = urgentSwitch.isOn ? (replacement ?? alarm) : nil

            let operation: ReminderChangeNotifications.Operation = id == nil ? .created : .edited
            let reminder = try store.save(draft, editing: id, updateDue: id == nil || savedDue != due,
                                          updateLocation: locationChanged, notify: false)
            defer { ReminderChangeNotifications.committed(operation) }
            // A retry edits the EventKit reminder already saved, even if saving local details fails.
            id = reminder.calendarItemIdentifier
            savedDue = due
            if let repeatValue { savedRepeat = repeatValue }
            savedEarlyAlert = effectiveEarlyAlert
            if locationChanged { savedLocation = draft.location }
            try ReminderDetailsStore.shared.save(updatedDetails, id: reminder.calendarItemIdentifier,
                                                 replacing: detailsID, newPhotos: newPhotos)
            savedAlarm = true
            if alarm != updatedDetails.alarmID { ReminderAlarms.cancel(alarm) }
            didSave()
            close()
        } catch {
            presentReminderError(error)
        }
    }
}
