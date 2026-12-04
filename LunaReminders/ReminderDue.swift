import Foundation

struct ReminderDue: Equatable {
    let date: Date
    let includesTime: Bool

    init?(_ components: DateComponents?) {
        guard let components else { return nil }
        var calendar = components.calendar ?? Self.eventCalendar
        // A missing EventKit time zone means the date follows the device's local time.
        calendar.timeZone = components.timeZone ?? .current
        guard let date = calendar.date(from: components) else { return nil }
        self.date = date
        includesTime = components.hour != nil
    }

    private static var eventCalendar: Calendar {
        // EventKit expects Gregorian components even when the date picker uses another calendar.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    var label: String {
        if includesTime { return date.formatted(date: .abbreviated, time: .shortened) }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
