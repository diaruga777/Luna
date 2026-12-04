import CoreLocation
import EventKit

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
