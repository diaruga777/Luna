import EventKit

@MainActor
final class ReminderStore {
    static let shared = ReminderStore()

    private let eventStore = EKEventStore()
    private let preferences = UserDefaults.standard
    private let defaultListKey = "reminders.defaultListID"
    private let reminderOrderKey = "reminders.order"
    private var accessRequest: Task<Bool, Error>?

    static var authorization: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }

    func requireAccess() async throws {
        switch Self.authorization {
        case .fullAccess:
            return
        case .notDetermined:
            if let accessRequest {
                guard try await accessRequest.value else { throw ReminderProblem.permission }
                return
            }
            let request = Task { try await eventStore.requestFullAccessToReminders() }
            accessRequest = request
            defer { accessRequest = nil }
            guard try await request.value else { throw ReminderProblem.permission }
        default:
            throw ReminderProblem.permission
        }
    }

    var lists: [EKCalendar] {
        eventStore.calendars(for: .reminder).sorted {
            let nameOrder = $0.title.localizedStandardCompare($1.title)
            if nameOrder == .orderedSame {
                return $0.source.title.localizedStandardCompare($1.source.title) == .orderedAscending
            }
            return nameOrder == .orderedAscending
        }
    }

    private var defaultList: EKCalendar? {
        if let id = preferences.string(forKey: defaultListKey),
           let list = lists.first(where: { $0.calendarIdentifier == id }) {
            return list
        }
        return eventStore.defaultCalendarForNewReminders()
    }

    var reminderOrder: ReminderOrder {
        preferences.string(forKey: reminderOrderKey).flatMap(ReminderOrder.init(rawValue:)) ?? .automatic
    }

    func list(id: String?) throws -> EKCalendar {
        if let id {
            guard let calendar = lists.first(where: { $0.calendarIdentifier == id }) else {
                throw ReminderProblem.missingList
            }
            return calendar
        }
        guard let defaultList else { throw ReminderProblem.noDefaultList }
        return defaultList
    }

    func list(named name: String?) throws -> EKCalendar {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return try list(id: nil) }
        let matches = lists.filter { $0.title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        guard matches.count <= 1 else { throw ReminderProblem.duplicateList }
        guard let match = matches.first else { throw ReminderProblem.missingList }
        return match
    }

    func incompleteReminders(in list: EKCalendar) async throws -> [EKReminder] {
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        return try await reminders(matching: predicate)
    }

    func completedReminders(since start: Date) async throws -> [EKReminder] {
        let predicate = eventStore.predicateForCompletedReminders(withCompletionDateStarting: start, ending: nil, calendars: nil)
        return try await reminders(matching: predicate)
    }

    private func reminders(matching predicate: NSPredicate) async throws -> [EKReminder] {
        return try await withCheckedThrowingContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                if let reminders { continuation.resume(returning: reminders) }
                else { continuation.resume(throwing: ReminderProblem.fetchFailed) }
            }
        }
    }
}
