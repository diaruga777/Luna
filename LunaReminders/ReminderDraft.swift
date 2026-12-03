import CoreLocation
import EventKit

enum ReminderProblem: LocalizedError {
    case permission, noDefaultList, missingList, duplicateList, readOnly
    case emptyText, emptyListName, noAccount, invalidLink, placeNotFound
    case missingPlace, invalidRadius, repeatNeedsDate, missingReminder, fetchFailed
    case wallpaperFailed, photoFailed, earlyAlertNeedsTime, invalidEarlyAlert
    case invalidRepeatInterval, invalidRepeatDays, invalidRepeatEnd

    var errorDescription: String? {
        switch self {
        case .permission: return String(localized: "Allow Reminders access in Settings to use your lists.")
        case .noDefaultList: return String(localized: "Set a default list in Settings, or choose a list.")
        case .missingList: return String(localized: "That reminder list could not be found.")
        case .duplicateList: return String(localized: "More than one list has that name. Choose a specific list.")
        case .readOnly: return String(localized: "This reminder list is read-only.")
        case .emptyText: return String(localized: "Enter some reminder text.")
        case .emptyListName: return String(localized: "Enter a list name.")
        case .noAccount: return String(localized: "There’s no account available for new reminder lists.")
        case .invalidLink: return String(localized: "Enter a link that starts with https:// or http://.")
        case .placeNotFound: return String(localized: "Choose a valid location on the map.")
        case .missingPlace: return String(localized: "Choose a location for the alert.")
        case .invalidRadius: return String(localized: "Enter a radius of zero or more metres.")
        case .repeatNeedsDate: return String(localized: "Add a due date to repeat this reminder.")
        case .invalidRepeatInterval: return String(localized: "Enter a positive number between repeats.")
        case .invalidRepeatDays: return String(localized: "Enter days from 1 to 31, separated by commas. Use -1 for the last day.")
        case .invalidRepeatEnd: return String(localized: "Choose an end date on or after the due date, or enter a positive number of occurrences.")
        case .earlyAlertNeedsTime: return String(localized: "Set a date and time for an early alert.")
        case .invalidEarlyAlert: return String(localized: "Choose a valid number of minutes before the due time.")
        case .missingReminder: return String(localized: "That reminder could not be found.")
        case .fetchFailed: return String(localized: "Couldn’t load your reminders. Try again.")
        case .photoFailed: return String(localized: "Couldn’t open that photo.")
        case .wallpaperFailed: return String(localized: "Couldn’t make the wallpaper.")
        }
    }
}

enum ReminderProximity: String, CaseIterable {
    case arriving, leaving

    var title: String {
        switch self {
        case .arriving: return String(localized: "Arriving")
        case .leaving: return String(localized: "Leaving")
        }
    }

    var eventKitValue: EKAlarmProximity { self == .arriving ? .enter : .leave }
}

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

enum ReminderEarlyAlert: Equatable {
    case off
    case minutesBefore(Int)

    init(reminder: EKReminder?) {
        self = .off
        guard let reminder, let due = ReminderDue(reminder.dueDateComponents),
              let offset = Self.existingOffsets(in: reminder, due: due).max(),
              let minutes = Int(exactly: (-offset / 60).rounded(.up)) else { return }
        self = .minutesBefore(minutes)
    }

    static func existingOffsets(in reminder: EKReminder, due: ReminderDue) -> [TimeInterval] {
        guard due.includesTime else { return [] }
        return reminder.alarms?.compactMap { alarm in
            guard alarm.structuredLocation == nil else { return nil }
            let offset = alarm.absoluteDate?.timeIntervalSince(due.date) ?? alarm.relativeOffset
            return offset.isFinite && offset < 0 ? offset : nil
        } ?? []
    }
}

struct ReminderPlace: Equatable {
    let address: String
    let coordinate: CLLocationCoordinate2D

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.address == rhs.address && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
    }
}

struct ReminderLocation {
    let place: ReminderPlace
    var proximity: ReminderProximity
    var radius: Double

    func alarm() throws -> EKAlarm {
        guard CLLocationCoordinate2DIsValid(place.coordinate) else { throw ReminderProblem.placeNotFound }
        guard radius.isFinite, radius >= 0 else { throw ReminderProblem.invalidRadius }
        let structured = EKStructuredLocation(title: place.address)
        structured.geoLocation = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
        structured.radius = radius
        let alarm = EKAlarm()
        alarm.structuredLocation = structured
        alarm.proximity = proximity.eventKitValue
        return alarm
    }
}

struct ReminderDraft {
    var title = ""
    var notes = ""
    var link: URL?
    var listID: String?
    var due: ReminderDue?
    var location: ReminderLocation?
    var repeatChoice: ReminderRepeat?
    var earlyAlert: ReminderEarlyAlert?
    var priority = 0
}
