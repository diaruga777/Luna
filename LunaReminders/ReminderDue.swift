import Foundation

struct ReminderDue: Equatable {
    var date: Date
    var includesTime: Bool

    init(date: Date, includesTime: Bool) {
        self.date = date
        self.includesTime = includesTime
    }

    init?(_ components: DateComponents?) {
        guard let components else { return nil }
        var calendar = components.calendar ?? Self.eventCalendar
        // A missing EventKit time zone means the date follows the device's local time.
        calendar.timeZone = components.timeZone ?? .current
        guard let date = calendar.date(from: components) else { return nil }
        self.init(date: date, includesTime: components.hour != nil)
    }

    private static var eventCalendar: Calendar {
        // EventKit expects Gregorian components even when the date picker uses another calendar.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    var components: DateComponents {
        let calendar = Self.eventCalendar
        let units: Set<Calendar.Component> = includesTime
            ? [.year, .month, .day, .hour, .minute, .second] : [.year, .month, .day]
        var result = calendar.dateComponents(units, from: date)
        result.calendar = calendar
        if includesTime { result.timeZone = calendar.timeZone }
        return result
    }

    var label: String {
        if includesTime { return date.formatted(date: .abbreviated, time: .shortened) }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
