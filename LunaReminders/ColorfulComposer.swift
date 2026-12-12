import EventKit
import UIKit

extension CalendarWorkspace {
    func newColorfulTask(start: Date, includesTime: Bool, title: String? = nil) {
        Task { [weak self] in
            do {
                try await ReminderStore.shared.requireAccess()
                let editor = ReminderEditorViewController(listID: ReminderStore.shared.defaultList?.calendarIdentifier,
                                                         suggestedDue: ReminderDue(date: start, includesTime: includesTime),
                                                         initialText: title) { [weak self] in self?.reload() }
                self?.present(UINavigationController(rootViewController: editor), animated: true)
            } catch { self?.presentReminderError(error) }
        }
    }
}

final class ColorfulComposer: ColorfulForm {
    private weak var workspace: CalendarWorkspace?
    private var kind: ColorfulCreation
    private var selected: EKCalendar?
    private let calendar = Calendar.current
    private let name = UITextField()
    private let allDay = UISwitch()
    private let start = UIDatePicker()
    private let end = UIDatePicker()
    private let place = UITextField()
    private let link = UITextField()
    private let notes = UITextField()
    private let types = UIScrollView()
    private let sources = UIScrollView()
    private let source = UIButton(type: .system)
    private let recurrence = UIButton(type: .system)
    private let reminder = UIButton(type: .system)
    private var rule = ReminderRepeat.never
    private var alarm: Int?
    private var first = true

    init(workspace: CalendarWorkspace, kind: ColorfulCreation, start: Date, allDay: Bool) {
        self.workspace = workspace
        self.kind = kind
        self.selected = workspace.agenda.store.defaultCalendarForNewEvents ?? workspace.agenda.calendars.first(where: \.allowsContentModifications)
        super.init(nibName: nil, bundle: nil)
        self.start.date = start
        self.end.date = allDay ? start : calendar.advancing(start, by: 1, .hour)
        self.allDay.isOn = allDay || kind == .birthday || kind == .away
        if self.allDay.isOn { self.end.date = start }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colorful.paper
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.save() })
        navigationItem.rightBarButtonItem?.style = .prominent
        navigationItem.rightBarButtonItem?.tintColor = Colorful.accent
        name.placeholder = String(localized: "Add title")
        name.font = .systemFont(ofSize: 24)
        name.autocapitalizationType = .sentences
        row(nil, name, height: 56)
        row(nil, types, height: 59, trailing: 0)
        line()
        let toggle = UIStackView(arrangedSubviews: [label(String(localized: "All-day"), size: 16), allDay])
        toggle.alignment = .center
        row("clock", toggle, height: 60)
        allDay.addAction(UIAction { [weak self] _ in self?.updateTimes() }, for: .valueChanged)
        for picker in [start, end] {
            picker.preferredDatePickerStyle = .compact
            picker.contentHorizontalAlignment = .right
            picker.accessibilityLabel = picker === start ? String(localized: "Starts") : String(localized: "Ends")
            let stack = UIStackView(arrangedSubviews: [label(picker.accessibilityLabel!, size: 15), picker])
            row(nil, stack)
            picker.addAction(UIAction { [weak self] _ in self?.updateTimes() }, for: .valueChanged)
        }
        for control in [source, recurrence, reminder] {
            control.contentHorizontalAlignment = .left
            control.tintColor = Colorful.ink
            control.showsMenuAsPrimaryAction = true
        }
        row("repeat", recurrence)
        line()
        row("person.crop.circle.fill", source, color: Colorful.accent)
        row(nil, sources, height: 56, trailing: 0)
        line()
        let guests = Colorful.button(String(localized: "Guests and more options")) { [weak self] in self?.save(advanced: true) }
        guests.contentHorizontalAlignment = .left
        guests.tintColor = Colorful.muted
        row("person.2", guests, height: 60)
        line()
        link.placeholder = String(localized: "Add video link or URL")
        link.keyboardType = .URL
        link.autocorrectionType = .no
        link.autocapitalizationType = .none
        row("video", link, height: 60)
        line()
        place.placeholder = String(localized: "Add location")
        row("mappin.and.ellipse", place, height: 60)
        line()
        row("bell", reminder, height: 60)
        line()
        notes.placeholder = String(localized: "Add notes")
        row("text.alignleft", notes, height: 60)
        select(kind)
        calendars()
        notification()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard first else { return }
        first = false
        name.becomeFirstResponder()
    }

    private func select(_ choice: ColorfulCreation) {
        if choice == .task {
            guard let workspace else { return }
            dismiss(animated: true) { workspace.newColorfulTask(start: self.start.date, includesTime: !self.allDay.isOn, title: self.name.text) }
            return
        }
        if kind == .birthday && choice != .birthday { rule = .never }
        kind = choice
        if choice == .birthday { rule = .yearly; allDay.isOn = true }
        if choice == .away { allDay.isOn = true }
        name.placeholder = choice == .away ? choice.rawValue : String(localized: "Add title")
        types.subviews.forEach { $0.removeFromSuperview() }
        types.showsHorizontalScrollIndicator = false
        var x: CGFloat = 0
        for type in ColorfulCreation.allCases {
            let button = Colorful.chip(type.rawValue, selected: type == choice) { [weak self] in self?.select(type) }
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
            button.frame = CGRect(x: x, y: 5, width: button.intrinsicContentSize.width + 28, height: 33)
            types.addSubview(button)
            x = button.frame.maxX + 9
        }
        types.contentSize = CGSize(width: x, height: 42)
        updateTimes()
        updateRule()
    }

    private func updateTimes() {
        let mode: UIDatePicker.Mode = allDay.isOn ? .date : .dateAndTime
        for picker in [start, end] where picker.datePickerMode != mode { picker.datePickerMode = mode }
        if allDay.isOn {
            if !calendar.isDate(start.date, inSameDayAs: end.date) && end.date < start.date { end.date = start.date }
        } else if end.date <= start.date { end.date = calendar.advancing(start.date, by: 1, .hour) }
    }

    private func updateRule() {
        recurrence.setTitle(rule == .never ? String(localized: "Does not repeat") : rule.title, for: .normal)
        recurrence.menu = UIMenu(children: ReminderRepeat.presets.map { preset in
            UIAction(title: preset.title, state: preset == rule ? .on : .off) { [weak self] _ in
                self?.rule = preset
                self?.updateRule()
            }
        })
    }

    private func notification() {
        let presets: [(Int?, String)] = [(nil, "Add notification"), (0, "At time of event"), (5, "5 minutes before"),
                                         (10, "10 minutes before"), (30, "30 minutes before"), (60, "1 hour before"), (1440, "1 day before")]
        reminder.setTitle(presets.first { $0.0 == alarm }?.1, for: .normal)
        reminder.menu = UIMenu(children: presets.map { value, text in
            UIAction(title: value == nil ? String(localized: "None") : text, state: value == alarm ? .on : .off) { [weak self] _ in
                self?.alarm = value
                self?.notification()
            }
        })
    }

    private func calendars() {
        let writable = workspace?.agenda.calendars.filter(\.allowsContentModifications) ?? []
        source.setTitle(selected?.source.title ?? String(localized: "No writable calendars"), for: .normal)
        source.menu = UIMenu(children: writable.map { item in
            UIAction(title: item.title, subtitle: item.source.title, state: item == selected ? .on : .off) { [weak self] _ in
                self?.selected = item
                self?.calendars()
            }
        })
        sources.subviews.forEach { $0.removeFromSuperview() }
        sources.showsHorizontalScrollIndicator = false
        var x: CGFloat = 0
        for item in writable where item.source.sourceIdentifier == selected?.source.sourceIdentifier {
            let button = Colorful.chip(item.title, selected: item == selected, color: item.cgColor.map(UIColor.init(cgColor:))) { [weak self] in
                self?.selected = item
                self?.calendars()
            }
            button.frame = CGRect(x: x, y: 4, width: button.intrinsicContentSize.width + 24, height: 34)
            sources.addSubview(button)
            x = button.frame.maxX + 9
        }
        sources.contentSize = CGSize(width: x, height: 42)
    }

    private func save(advanced: Bool = false) {
        guard let workspace else { return }
        guard let selected else {
            let alert = UIAlertController(title: String(localized: "No writable calendars"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            present(alert, animated: true)
            return
        }
        let event = EKEvent(eventStore: workspace.agenda.store)
        event.calendar = selected
        let text = name.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        event.title = text.isEmpty ? kind.rawValue : text
        event.isAllDay = allDay.isOn
        event.startDate = allDay.isOn ? calendar.startOfDay(for: start.date) : start.date
        event.endDate = allDay.isOn ? calendar.advancing(calendar.startOfDay(for: end.date), by: 1) : end.date
        event.location = place.text
        event.notes = notes.text
        if let value = link.text, !value.isEmpty {
            guard let url = URL(string: value), url.scheme != nil else {
                let alert = UIAlertController(title: String(localized: "Enter a full URL"), message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in self?.link.becomeFirstResponder() })
                present(alert, animated: true)
                return
            }
            event.url = url
        }
        if let alarm { event.addAlarm(EKAlarm(relativeOffset: -Double(alarm * 60))) }
        let availability = selected.supportedEventAvailabilities
        if kind == .away { event.availability = availability.contains(.unavailable) ? .unavailable : .busy }
        if kind == .birthday && availability.contains(.free) { event.availability = .free }
        do {
            if let pattern = rule.editablePattern { event.addRecurrenceRule(try pattern.makeRule(dueDate: event.startDate)) }
            if advanced {
                dismiss(animated: true) { workspace.edit(event) }
            } else {
                try workspace.agenda.store.save(event, span: .thisEvent, commit: true)
                workspace.didEdit()
                dismiss(animated: true)
            }
        } catch { presentReminderError(error) }
    }
}
