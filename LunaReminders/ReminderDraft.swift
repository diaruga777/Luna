import CoreLocation
import EventKit
import MapKit

enum ReminderProblem: LocalizedError {
    case permission, noDefaultList, missingList, duplicateList, readOnly
    case emptyText, emptyListName, noAccount, invalidLink, placeNotFound
    case missingPlace, invalidRadius, repeatNeedsDate, missingReminder, fetchFailed
    case wallpaperFailed, photoFailed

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
        case .placeNotFound: return String(localized: "Couldn’t find that address. Try a full street address.")
        case .missingPlace: return String(localized: "Choose a location for the alert.")
        case .invalidRadius: return String(localized: "Enter a radius of zero or more metres.")
        case .repeatNeedsDate: return String(localized: "Add a due date to repeat this reminder.")
        case .missingReminder: return String(localized: "That reminder could not be found.")
        case .fetchFailed: return String(localized: "Couldn’t load your reminders. Try again.")
        case .photoFailed: return String(localized: "Couldn’t open that photo.")
        case .wallpaperFailed: return String(localized: "Couldn’t make the wallpaper.")
        }
    }
}

enum ReminderRepeat: String, CaseIterable {
    case never, daily, weekly, monthly, yearly

    var title: String {
        switch self {
        case .never: return String(localized: "Never")
        case .daily: return String(localized: "Daily")
        case .weekly: return String(localized: "Weekly")
        case .monthly: return String(localized: "Monthly")
        case .yearly: return String(localized: "Yearly")
        }
    }

    var rule: EKRecurrenceRule? {
        switch self {
        case .never: return nil
        case .daily: return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekly: return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        case .monthly: return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)
        case .yearly: return EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)
        }
    }

    init(_ frequency: EKRecurrenceFrequency?) {
        switch frequency {
        case .daily: self = .daily
        case .weekly: self = .weekly
        case .monthly: self = .monthly
        case .yearly: self = .yearly
        default: self = .never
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
        guard let components,
              let date = (components.calendar ?? .current).date(from: components) else { return nil }
        self.init(date: date, includesTime: components.hour != nil)
    }

    var components: DateComponents {
        let calendar = Calendar.current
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

struct ReminderPlace {
    let address: String
    let coordinate: CLLocationCoordinate2D

    static func resolve(_ address: String) async throws -> Self {
        guard let request = MKGeocodingRequest(addressString: address) else {
            throw ReminderProblem.placeNotFound
        }
        guard let item = try await request.mapItems.first else { throw ReminderProblem.placeNotFound }
        return Self(address: address, coordinate: item.location.coordinate)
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
    var priority = 0
}
