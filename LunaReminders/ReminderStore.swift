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

    var defaultList: EKCalendar? {
        if let id = preferences.string(forKey: defaultListKey),
           let list = lists.first(where: { $0.calendarIdentifier == id && $0.allowsContentModifications }) {
            return list
        }
        return eventStore.defaultCalendarForNewReminders()
    }

    func setDefaultList(_ id: String?) {
        preferences.set(id, forKey: defaultListKey)
    }

    var reminderOrder: ReminderOrder {
        get { preferences.string(forKey: reminderOrderKey).flatMap(ReminderOrder.init(rawValue:)) ?? .automatic }
        set { preferences.set(newValue.rawValue, forKey: reminderOrderKey) }
    }

    var hasCustomDefault: Bool { preferences.string(forKey: defaultListKey) != nil }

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

    func reminders(in list: EKCalendar? = nil) async throws -> [EKReminder] {
        let predicate = eventStore.predicateForReminders(in: list.map { [$0] })
        return try await withCheckedThrowingContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                if let reminders { continuation.resume(returning: reminders) }
                else { continuation.resume(throwing: ReminderProblem.fetchFailed) }
            }
        }
    }

    func reminder(id: String) throws -> EKReminder {
        guard let reminder = eventStore.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderProblem.missingReminder
        }
        return reminder
    }

    @discardableResult
    func save(_ draft: ReminderDraft, editing id: String? = nil,
              updateDue: Bool = true, updateLocation: Bool = true) throws -> EKReminder {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ReminderProblem.emptyText }
        let calendar = try list(id: draft.listID)
        guard calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
        let reminder = try id.map { try self.reminder(id: $0) } ?? EKReminder(eventStore: eventStore)
        if id != nil, !reminder.calendar.allowsContentModifications { throw ReminderProblem.readOnly }

        let previousDue = ReminderDue(reminder.dueDateComponents)
        let due = updateDue ? draft.due : previousDue
        let repeatUpdate = draft.repeatChoice == .existing ? nil : draft.repeatChoice
        let repeats = repeatUpdate.map { $0 != .never } ?? reminder.hasRecurrenceRules
        guard !repeats || due != nil else { throw ReminderProblem.repeatNeedsDate }
        let recurrence = try due.flatMap { try repeatUpdate?.editablePattern?.makeRule(dueDate: $0.date) }
        let rebuildTimeAlarms = updateDue || (due?.includesTime == true && repeatUpdate != nil) || draft.earlyAlert != nil
        let earlyOffsets = rebuildTimeAlarms
            ? try advanceOffsets(draft.earlyAlert, due: due, previousDue: previousDue, in: reminder)
            : []
        let locationAlarm = updateLocation ? try draft.location?.alarm() : nil

        reminder.title = title
        reminder.notes = draft.notes.isEmpty ? nil : draft.notes
        reminder.url = draft.link
        reminder.calendar = calendar
        reminder.priority = draft.priority
        if updateDue { reminder.dueDateComponents = due?.components }
        if rebuildTimeAlarms {
            applyTimeAlarms(due: due, repeats: repeats, earlyOffsets: earlyOffsets, to: reminder)
        }
        if updateLocation {
            reminder.alarms?.filter { $0.structuredLocation != nil }.forEach { reminder.removeAlarm($0) }
            if let locationAlarm { reminder.addAlarm(locationAlarm) }
        }
        if repeatUpdate != nil {
            reminder.recurrenceRules = recurrence.map { [$0] }
        }
        try eventStore.save(reminder, commit: true)
        return reminder
    }

    private func advanceOffsets(_ choice: ReminderEarlyAlert?, due: ReminderDue?,
                                previousDue: ReminderDue?, in reminder: EKReminder) throws -> [TimeInterval] {
        switch choice {
        case .minutesBefore(let minutes):
            guard let due, due.includesTime else { throw ReminderProblem.earlyAlertNeedsTime }
            let offset = -Double(minutes) * 60
            guard minutes > 0, due.date.addingTimeInterval(offset) >= .distantPast else {
                throw ReminderProblem.invalidEarlyAlert
            }
            return [offset]
        case .off:
            return []
        case nil:
            guard let previousDue else { return [] }
            return ReminderEarlyAlert.existingOffsets(in: reminder, due: previousDue)
        }
    }

    private func applyTimeAlarms(due: ReminderDue?, repeats: Bool, earlyOffsets: [TimeInterval], to reminder: EKReminder) {
        reminder.alarms?.filter { $0.structuredLocation == nil }.forEach { reminder.removeAlarm($0) }
        guard let due, due.includesTime else { return }
        for offset in [0] + earlyOffsets {
            let alarm = repeats ? EKAlarm(relativeOffset: offset) : EKAlarm(absoluteDate: due.date.addingTimeInterval(offset))
            reminder.addAlarm(alarm)
        }
    }

    func toggleCompletion(_ id: String) throws {
        let reminder = try reminder(id: id)
        guard reminder.calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
        reminder.isCompleted.toggle()
        try eventStore.save(reminder, commit: true)
    }

    func deleteReminder(_ id: String) throws {
        let reminder = try reminder(id: id)
        guard reminder.calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
        try eventStore.remove(reminder, commit: true)
        try? ReminderDetailsStore.shared.remove(ids: [id])
    }

    @discardableResult
    func saveList(name: String, color: CGColor, editing id: String? = nil) throws -> EKCalendar {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptyListName }
        let calendar: EKCalendar
        if let id {
            calendar = try list(id: id)
            guard !calendar.isImmutable else { throw ReminderProblem.readOnly }
        } else {
            calendar = EKCalendar(for: .reminder, eventStore: eventStore)
            guard let source = defaultList?.source ?? lists.first(where: \.allowsContentModifications)?.source
                ?? eventStore.sources.first(where: { $0.sourceType == .local }) else {
                throw ReminderProblem.noAccount
            }
            calendar.source = source
        }
        calendar.title = name
        calendar.cgColor = color
        try eventStore.saveCalendar(calendar, commit: true)
        return calendar
    }

    func deleteList(_ id: String, knownReminderIDs: [String]) throws {
        let calendar = try list(id: id)
        guard !calendar.isImmutable else { throw ReminderProblem.readOnly }
        try eventStore.removeCalendar(calendar, commit: true)
        try? ReminderDetailsStore.shared.remove(ids: knownReminderIDs)
        if preferences.string(forKey: defaultListKey) == id { setDefaultList(nil) }
    }
}
