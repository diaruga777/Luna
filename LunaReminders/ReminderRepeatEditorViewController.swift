import EventKit
import UIKit

final class ReminderRepeatEditorViewController: UIViewController {
    private let form = ReminderForm()
    private let interval = ReminderForm.field(placeholder: "1", id: "reminder-repeat-interval")
    private let frequencyButton = ReminderForm.MenuButton(String(localized: "Frequency"), id: "reminder-repeat-frequency")
    private let weekdaySection = UIStackView()
    private var weekdaySwitches: [EKWeekday: UISwitch] = [:]
    private let monthlySection = UIStackView()
    private let monthDays = ReminderForm.field(placeholder: "1, 15, -1", id: "reminder-repeat-month-days")
    private let limitControl = UISegmentedControl(items: [
        String(localized: "Never"), String(localized: "On Date"), String(localized: "After Count")
    ])
    private let endDate = UIDatePicker()
    private let occurrences = ReminderForm.field(placeholder: "10", id: "reminder-repeat-count")
    private let originalLimit: ReminderRepeatPattern.Limit
    private let dueDate: Date
    private let onSave: (ReminderRepeatPattern) -> Void
    private var frequency: EKRecurrenceFrequency

    init(pattern: ReminderRepeatPattern, dueDate: Date, onSave: @escaping (ReminderRepeatPattern) -> Void) {
        frequency = pattern.frequency
        originalLimit = pattern.limit
        self.dueDate = dueDate
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)

        interval.text = pattern.interval.formatted(.number.grouping(.never))
        if !pattern.monthDays.isEmpty {
            monthDays.text = pattern.monthDays.sorted().map { $0.formatted(.number.grouping(.never)) }.joined(separator: ", ")
        }
        configureWeekdays(selected: pattern.weekdays)
        endDate.date = dueDate
        switch pattern.limit {
        case .none:
            limitControl.selectedSegmentIndex = 0
        case .date(let date):
            limitControl.selectedSegmentIndex = 1
            endDate.date = date
        case .occurrences(let count):
            limitControl.selectedSegmentIndex = 2
            occurrences.text = count.formatted(.number.grouping(.never))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(pattern:dueDate:onSave:)") }

    override func loadView() { view = form }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Custom Repeat")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "save-reminder-repeat"

        interval.keyboardType = .numberPad
        form.add(String(localized: "Repeat Every"), interval, ReminderForm.selectorPanel(frequencyButton))
        form.add(row: weekdaySection)

        monthlySection.axis = .vertical
        monthlySection.spacing = 8
        let monthlyHeading = ReminderForm.label(String(localized: "Days of the Month"))
        monthlyHeading.accessibilityTraits.insert(.header)
        monthDays.keyboardType = .numbersAndPunctuation
        monthDays.accessibilityLabel = monthlyHeading.text
        monthDays.accessibilityHint = String(localized: "Separate days with commas. Use -1 for the last day.")
        monthlySection.addArrangedSubview(monthlyHeading)
        monthlySection.addArrangedSubview(monthDays)
        form.add(row: monthlySection)

        limitControl.accessibilityLabel = String(localized: "End Repeat")
        limitControl.accessibilityIdentifier = "reminder-repeat-limit"
        limitControl.addAction(UIAction { [weak self] _ in self?.updateVisibility() }, for: .valueChanged)
        endDate.datePickerMode = .date
        endDate.accessibilityLabel = String(localized: "End Date")
        occurrences.keyboardType = .numberPad
        occurrences.accessibilityLabel = String(localized: "Number of Occurrences")
        form.add(String(localized: "End Repeat"), limitControl, endDate, occurrences)
        updateFrequency()
        updateVisibility()
    }

    private func configureWeekdays(selected: Set<EKWeekday>) {
        weekdaySection.axis = .vertical
        let heading = ReminderForm.label(String(localized: "Days of the Week"))
        heading.accessibilityTraits.insert(.header)
        weekdaySection.addArrangedSubview(heading)
        let calendar = Calendar.current
        for offset in 0..<7 {
            let index = (calendar.firstWeekday - 1 + offset) % 7
            guard let day = EKWeekday(rawValue: index + 1) else { continue }
            let toggle = UISwitch()
            toggle.isOn = selected.contains(day)
            weekdaySwitches[day] = toggle
            let row = ReminderForm.toggle(calendar.weekdaySymbols[index], control: toggle,
                                          id: "repeat-weekday-\(day.rawValue)")
            weekdaySection.addArrangedSubview(row)
        }
        let hint = UILabel()
        hint.text = String(localized: "Leave the days off to repeat on the due date’s weekday.")
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = .secondaryLabel
        weekdaySection.addArrangedSubview(hint)
    }

    private func updateFrequency() {
        frequencyButton.value = Self.frequencyLabel(for: frequency)
        frequencyButton.menu = UIMenu(children: ReminderRepeatPattern.frequencies.map { value in
            UIAction(title: Self.frequencyLabel(for: value), state: value == frequency ? .on : .off) { [weak self] _ in
                self?.frequency = value
                self?.updateFrequency()
                self?.updateVisibility()
            }
        })
    }

    private static func frequencyLabel(for value: EKRecurrenceFrequency) -> String {
        switch value {
        case .daily: return String(localized: "Days")
        case .weekly: return String(localized: "Weeks")
        case .monthly: return String(localized: "Months")
        case .yearly: return String(localized: "Years")
        @unknown default: return String(localized: "Repeat")
        }
    }

    private func updateVisibility() {
        weekdaySection.isHidden = frequency != .weekly
        monthlySection.isHidden = frequency != .monthly
        endDate.isHidden = limitControl.selectedSegmentIndex != 1
        occurrences.isHidden = limitControl.selectedSegmentIndex != 2
    }

    private func save() {
        view.endEditing(true)
        do {
            guard let text = interval.text, let count = try? Int(text, format: .number) else {
                throw ReminderProblem.invalidRepeatInterval
            }
            let weekdays = frequency == .weekly ? Set(weekdaySwitches.filter { $0.value.isOn }.keys) : []
            let numberedDays = frequency == .monthly ? try parsedMonthDays() : []
            let pattern = ReminderRepeatPattern(frequency: frequency, interval: count, weekdays: weekdays,
                                                monthDays: numberedDays, limit: try selectedLimit())
            _ = try pattern.makeRule(dueDate: dueDate)
            onSave(pattern)
            navigationController?.popViewController(animated: true)
        } catch {
            presentReminderError(error)
        }
    }

    private func parsedMonthDays() throws -> Set<Int> {
        let text = (monthDays.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let days = try text.split(separator: ",", omittingEmptySubsequences: false).map { component in
            guard let day = try? Int(component.trimmingCharacters(in: .whitespaces), format: .number) else {
                throw ReminderProblem.invalidRepeatDays
            }
            return day
        }
        return Set(days)
    }

    private func selectedLimit() throws -> ReminderRepeatPattern.Limit {
        switch limitControl.selectedSegmentIndex {
        case 1:
            let calendar = Calendar.current
            if case .date(let existing) = originalLimit, calendar.isDate(existing, inSameDayAs: endDate.date) {
                return .date(existing)
            }
            guard let date = calendar.dateInterval(of: .day, for: endDate.date)?.end.addingTimeInterval(-1) else {
                throw ReminderProblem.invalidRepeatEnd
            }
            return .date(date)
        case 2:
            guard let text = occurrences.text, let count = try? Int(text, format: .number) else {
                throw ReminderProblem.invalidRepeatEnd
            }
            return .occurrences(count)
        default:
            return .none
        }
    }
}
