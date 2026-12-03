import EventKit

enum ReminderRepeat: Equatable {
    case never
    case pattern(ReminderRepeatPattern)
    case existing

    static let daily = pattern(.init(frequency: .daily))
    static let weekly = pattern(.init(frequency: .weekly))
    static let biweekly = pattern(.init(frequency: .weekly, interval: 2))
    static let weekdays = pattern(.init(frequency: .weekly, weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday]))
    static let weekends = pattern(.init(frequency: .weekly, weekdays: [.saturday, .sunday]))
    static let monthly = pattern(.init(frequency: .monthly))
    static let yearly = pattern(.init(frequency: .yearly))

    static let presets: [Self] = [.never, .daily, .weekdays, .weekends, .weekly, .biweekly, .monthly, .yearly]

    init(rules: [EKRecurrenceRule]?) {
        guard let rules, let first = rules.first else {
            self = .never
            return
        }
        guard rules.count == 1, let pattern = ReminderRepeatPattern(rule: first) else {
            // Keep the original EventKit rules unless the user picks a replacement.
            self = .existing
            return
        }
        self = .pattern(pattern)
    }

    var editablePattern: ReminderRepeatPattern? {
        if case let .pattern(value) = self { return value }
        return nil
    }

    var title: String {
        switch self {
        case .never: return String(localized: "Never")
        case .daily: return String(localized: "Daily")
        case .weekdays: return String(localized: "Weekdays")
        case .weekends: return String(localized: "Weekends")
        case .weekly: return String(localized: "Weekly")
        case .biweekly: return String(localized: "Every 2 Weeks")
        case .monthly: return String(localized: "Monthly")
        case .yearly: return String(localized: "Yearly")
        case .pattern, .existing: return String(localized: "Custom")
        }
    }
}

struct ReminderRepeatPattern: Equatable {
    enum Limit: Equatable {
        case none
        case date(Date)
        case occurrences(Int)
    }

    static let frequencies: [EKRecurrenceFrequency] = [.daily, .weekly, .monthly, .yearly]

    var frequency: EKRecurrenceFrequency
    var interval = 1
    var weekdays: Set<EKWeekday> = []
    var monthDays: Set<Int> = []
    var limit: Limit = .none

    func makeRule(dueDate: Date) throws -> EKRecurrenceRule {
        guard (1...Int(Int32.max)).contains(interval) else { throw ReminderProblem.invalidRepeatInterval }
        guard monthDays.allSatisfy({ (-31 ... 31).contains($0) && $0 != 0 }) else {
            throw ReminderProblem.invalidRepeatDays
        }
        let end: EKRecurrenceEnd?
        switch limit {
        case .none: end = nil
        case .date(let date):
            guard date >= dueDate else { throw ReminderProblem.invalidRepeatEnd }
            end = EKRecurrenceEnd(end: date)
        case .occurrences(let count):
            guard (1...Int(Int32.max)).contains(count) else { throw ReminderProblem.invalidRepeatEnd }
            end = EKRecurrenceEnd(occurrenceCount: count)
        }
        let days = weekdays.sorted { $0.rawValue < $1.rawValue }.map { EKRecurrenceDayOfWeek($0) }
        let numberedDays = monthDays.sorted().map { NSNumber(value: $0) }
        return EKRecurrenceRule(recurrenceWith: frequency, interval: interval,
                                daysOfTheWeek: days.isEmpty ? nil : days,
                                daysOfTheMonth: numberedDays.isEmpty ? nil : numberedDays,
                                monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil,
                                setPositions: nil, end: end)
    }
}

extension ReminderRepeatPattern {
    init?(rule: EKRecurrenceRule) {
        let days = rule.daysOfTheWeek ?? []
        let numberedDays = rule.daysOfTheMonth ?? []
        guard Self.frequencies.contains(rule.frequency),
              rule.firstDayOfTheWeek == 0 || rule.firstDayOfTheWeek == EKWeekday.monday.rawValue,
              rule.monthsOfTheYear?.isEmpty != false, rule.weeksOfTheYear?.isEmpty != false,
              rule.daysOfTheYear?.isEmpty != false, rule.setPositions?.isEmpty != false,
              days.isEmpty || (rule.frequency == .weekly && days.allSatisfy { $0.weekNumber == 0 }),
              numberedDays.isEmpty || rule.frequency == .monthly else {
            return nil
        }
        frequency = rule.frequency
        interval = rule.interval
        weekdays = Set(days.map(\.dayOfTheWeek))
        monthDays = Set(numberedDays.map(\.intValue))
        if let end = rule.recurrenceEnd {
            if let date = end.endDate { limit = .date(date) }
            else if end.occurrenceCount > 0 { limit = .occurrences(end.occurrenceCount) }
        }
    }
}
