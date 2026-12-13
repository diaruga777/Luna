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
    let coordinate: CLLocationCoordinate2D?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.address == rhs.address && lhs.coordinate?.latitude == rhs.coordinate?.latitude
            && lhs.coordinate?.longitude == rhs.coordinate?.longitude
    }
}

struct ReminderLocation: Equatable {
    init(place: ReminderPlace, proximity: ReminderProximity, radius: Double) {
        self.place = place
        self.proximity = proximity
        self.radius = radius
    }

    init?(reminder: EKReminder?) {
        guard let alarm = reminder?.alarms?.first(where: { $0.structuredLocation != nil }),
              let location = alarm.structuredLocation else { return nil }
        let name = location.title ?? String(localized: "Selected Location")
        self.init(place: ReminderPlace(address: name, coordinate: location.geoLocation?.coordinate),
                  proximity: alarm.proximity == .leave ? .leaving : .arriving, radius: location.radius)
    }

    let place: ReminderPlace
    var proximity: ReminderProximity
    var radius: Double

    var label: String {
        String(localized: "\(proximity.title): \(place.address)")
    }

    func alarm() throws -> EKAlarm {
        guard let coordinate = place.coordinate, CLLocationCoordinate2DIsValid(coordinate) else { throw ReminderProblem.placeNotFound }
        guard radius.isFinite, radius >= 0 else { throw ReminderProblem.invalidRadius }
        let structured = EKStructuredLocation(title: place.address)
        structured.geoLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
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

@MainActor
final class InlineReminderEdit {
    let reminder: EKReminder
    let id: String?
    var preview: EKReminder? { id == nil ? reminder : nil }
    let originalDue: ReminderDue?
    let originalLocation: ReminderLocation?
    let originalDetails: ReminderDetails
    var due: ReminderDue? {
        didSet { preview?.dueDateComponents = due?.components }
    }
    var location: ReminderLocation?
    var isFlagged: Bool
    var tags: [String]
    private var savedID: String?
    var persistedID: String? { savedID ?? id }

    init(reminder: EKReminder, isNew: Bool, details: ReminderDetails) {
        self.reminder = reminder
        id = isNew ? nil : reminder.calendarItemIdentifier
        originalDue = ReminderDue(reminder.dueDateComponents)
        originalLocation = ReminderLocation(reminder: reminder)
        originalDetails = details
        due = originalDue
        location = originalLocation
        isFlagged = details.isFlagged
        tags = details.tags
    }

    func alarmReplacement(for title: String, store: ReminderStore) throws -> ReminderDue? {
        guard let id, ReminderDetailsStore.shared.details(for: id).alarmID != nil else { return nil }
        let current = try store.reminder(id: id)
        let currentDue = ReminderDue(current.dueDateComponents)
        let finalDue = due != originalDue ? due : currentDue
        guard !current.isCompleted, title != current.title || finalDue != currentDue,
              let finalDue, finalDue.includesTime, finalDue.date > .now else { return nil }
        return finalDue
    }

    func save(title: String, replacementAlarm: UUID?, store: ReminderStore,
              detailsStore: ReminderDetailsStore) throws -> EKReminder {
        let currentID = persistedID
        let current = try currentID.map { try store.reminder(id: $0) }
        let currentDue = ReminderDue(current?.dueDateComponents)
        let updateDue = current == nil || due != originalDue
        let finalDue = updateDue ? due : currentDue
        let updateLocation = current == nil || location != originalLocation
        var details = detailsStore.details(for: currentID)
        let previousDetails = details
        let oldAlarm = details.alarmID
        if let replacementAlarm {
            details.alarmID = replacementAlarm
        } else if updateDue && (finalDue?.includesTime != true || (finalDue?.date ?? .distantPast) <= .now) {
            details.alarmID = nil
        }
        if isFlagged != originalDetails.isFlagged { details.isFlagged = isFlagged }
        if tags != originalDetails.tags { details.tags = tags }
        let draft = ReminderDraft(title: title, notes: current?.notes ?? "", link: current?.url,
                                  listID: (current ?? reminder).calendar.calendarIdentifier, due: finalDue,
                                  location: location,
                                  repeatChoice: finalDue == nil && current?.hasRecurrenceRules == true ? .never : nil,
                                  priority: current?.priority ?? 0)
        let saved: EKReminder
        let changedReminder: Bool
        if let current, current.title == title, !updateDue, !updateLocation {
            saved = current
            changedReminder = false
        } else {
            saved = try store.save(draft, editing: currentID, updateDue: updateDue,
                                   updateLocation: updateLocation, notify: false)
            savedID = saved.calendarItemIdentifier
            changedReminder = true
        }
        try detailsStore.save(details, id: saved.calendarItemIdentifier, replacing: currentID)
        if oldAlarm != details.alarmID { ReminderAlarms.cancel(oldAlarm) }
        if changedReminder || details != previousDetails {
            ReminderChangeNotifications.committed(currentID == nil ? .created : .edited)
        }
        return saved
    }
}
