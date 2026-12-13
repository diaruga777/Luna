import EventKit

@MainActor
final class ReminderStore {
    static let shared = ReminderStore()

    private let eventStore = EKEventStore()
    private let preferences = UserDefaults.standard
    private let defaultListKey = ReminderWidgetInfo.defaultListKey
    private let reminderOrderKey = ReminderWidgetInfo.orderKey
    private var accessRequest: Task<Bool, Error>?

    static var authorization: EKAuthorizationStatus { ReminderEventKit.authorization }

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
        let lists = eventStore.calendars(for: .reminder)
        guard let ids = preferences.stringArray(forKey: "reminders.listOrder") else { return lists }
        let byID = Dictionary(uniqueKeysWithValues: lists.map { ($0.calendarIdentifier, $0) })
        let known = Set(ids)
        return ids.compactMap { byID[$0] } + lists.filter { !known.contains($0.calendarIdentifier) }
    }

    func setListOrder(_ ids: [String]) {
        preferences.set(ids, forKey: "reminders.listOrder")
        ReminderChangeNotifications.committed(.sortOrderChanged)
    }

    var defaultList: EKCalendar? {
        if let id = preferences.string(forKey: defaultListKey),
           let list = lists.first(where: { $0.calendarIdentifier == id && $0.allowsContentModifications }) {
            return list
        }
        return eventStore.defaultCalendarForNewReminders()
    }

    func setDefaultList(_ id: String?) {
        guard preferences.string(forKey: defaultListKey) != id else { return }
        preferences.set(id, forKey: defaultListKey)
        ReminderChangeNotifications.committed(.defaultListChanged)
    }

    var reminderOrder: ReminderOrder {
        get { preferences.string(forKey: reminderOrderKey).flatMap(ReminderOrder.init(rawValue:)) ?? .automatic }
        set {
            guard newValue != reminderOrder else { return }
            preferences.set(newValue.rawValue, forKey: reminderOrderKey)
            ReminderChangeNotifications.committed(.sortOrderChanged)
        }
    }

    func publishWidgetPreferences() {
        guard let shared = ReminderWidgetInfo.preferences else { return }
        for key in [defaultListKey, reminderOrderKey] {
            let value = preferences.string(forKey: key)
            if value != shared.string(forKey: key) { shared.set(value, forKey: key) }
        }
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

    func reminders(in list: EKCalendar? = nil) async throws -> [EKReminder] {
        let predicate = eventStore.predicateForReminders(in: list.map { [$0] })
        return try await reminders(matching: predicate)
    }

    func incompleteReminders(in list: EKCalendar) async throws -> [EKReminder] {
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        return try await reminders(matching: predicate)
    }

    private func reminders(matching predicate: NSPredicate) async throws -> [EKReminder] {
        guard let reminders = await ReminderEventKit.fetch(predicate, from: eventStore) else {
            throw ReminderProblem.fetchFailed
        }
        return reminders
    }

    func reminder(id: String) throws -> EKReminder {
        guard let reminder = eventStore.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderProblem.missingReminder
        }
        return reminder
    }

    func previewReminder(listID: String?, due: ReminderDue?) throws -> EKReminder {
        let calendar = try list(id: listID)
        guard calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        reminder.title = ""
        reminder.dueDateComponents = due?.components
        return reminder
    }

    @discardableResult
    func save(_ draft: ReminderDraft, editing id: String? = nil,
              updateDue: Bool = true, updateLocation: Bool = true,
              notify: Bool = true) throws -> EKReminder {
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
        if notify { ReminderChangeNotifications.committed(id == nil ? .created : .edited) }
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
        try setCompletion(id, completed: !reminder(id: id).isCompleted)
    }

    func setCompletion(_ id: String, completed: Bool, notify: Bool = true) throws {
        try setCompletion([id], completed: completed, notify: notify)
    }

    func setCompletion(_ ids: [String], completed: Bool, notify: Bool = true) throws {
        let items = try writableReminders(ids).filter { $0.isCompleted != completed }
        guard !items.isEmpty else { return }
        try ReminderEventKit.commitCompletion(completed, for: items, in: eventStore)
        for reminder in items {
            guard let alarmID = ReminderDetailsStore.shared.details(for: reminder.calendarItemIdentifier).alarmID else { continue }
            if completed {
                ReminderAlarms.cancel(alarmID)
            } else {
                let title = reminder.title ?? ""
                let due = ReminderDue(reminder.dueDateComponents)
                let reminderID = reminder.calendarItemIdentifier
                Task { await ReminderAlarms.reopen(id: alarmID, reminderID: reminderID, title: title, due: due) }
            }
        }
        ReminderChangeNotifications.committed(completed ? .completed : .reopened, notify: notify)
    }

    func completeWithUndo(_ id: String, notify: Bool = true) async throws -> ReminderEventKit.CompletionUndo? {
        guard let item = try writableReminders([id]).first, !item.isCompleted else { return nil }
        return try await ReminderEventKit.completeWithUndo(item, in: eventStore) {
            try setCompletion(id, completed: true, notify: notify)
        }
    }

    @discardableResult
    func undoCompletion(_ id: String, completion: ReminderEventKit.CompletionUndo, notify: Bool = true) throws -> Bool {
        guard let item = try writableReminders([id]).first, completion.matches(item, in: eventStore) else { return false }
        if completion.recurrence != nil {
            guard try ReminderEventKit.undoRecurrence(completion, for: item, in: eventStore) else { return false }
            ReminderChangeNotifications.committed(.reopened, notify: notify)
        } else {
            try setCompletion(id, completed: false, notify: notify)
        }
        return true
    }

    func deleteReminder(_ id: String) throws {
        try deleteReminders([id])
    }

    func deleteReminders(_ ids: [String], notify: Bool = true) throws {
        let items = try writableReminders(ids)
        guard !items.isEmpty else { return }
        try commit {
            for reminder in items { try eventStore.remove(reminder, commit: false) }
        }
        removeLocalDetails(ids)
        ReminderChangeNotifications.committed(.deleted, notify: notify)
    }

    func moveReminders(_ ids: [String], to listID: String) throws {
        let destination = try list(id: listID)
        guard destination.allowsContentModifications else { throw ReminderProblem.readOnly }
        let items = try writableReminders(ids).filter { $0.calendar.calendarIdentifier != listID }
        guard !items.isEmpty else { return }
        let oldIDs = items.map(\.calendarItemIdentifier)
        try commit {
            for reminder in items {
                reminder.calendar = destination
                try eventStore.save(reminder, commit: false)
            }
        }
        defer { ReminderChangeNotifications.committed(.moved) }

        let detailsStore = ReminderDetailsStore.shared
        for (oldID, item) in zip(oldIDs, items) {
            var details = detailsStore.details(for: oldID)
            guard oldID != item.calendarItemIdentifier || details.sectionID != nil else { continue }
            details.sectionID = nil
            try detailsStore.save(details, id: item.calendarItemIdentifier, replacing: oldID)
        }
    }

    private func writableReminders(_ ids: [String]) throws -> [EKReminder] {
        var seen = Set<String>()
        return try ids.filter { seen.insert($0).inserted }.map { id in
            let reminder = try self.reminder(id: id)
            guard reminder.calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
            return reminder
        }
    }

    private func commit(_ stageChanges: () throws -> Void) throws {
        do {
            try stageChanges()
            try eventStore.commit()
        } catch {
            eventStore.reset()
            throw error
        }
    }

    @discardableResult
    func saveList(name: String, color: CGColor, editing id: String? = nil,
                  profile: ReminderListProfile? = nil, notify: Bool = true) throws -> EKCalendar {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptyListName }
        let calendar: EKCalendar
        if let id {
            calendar = try list(id: id)
            guard !calendar.isImmutable else { throw ReminderProblem.readOnly }
        } else {
            calendar = try newList()
        }
        calendar.title = name
        calendar.cgColor = color
        try eventStore.saveCalendar(calendar, commit: true)
        defer { ReminderChangeNotifications.committed(id == nil ? .listCreated : .listEdited, notify: notify) }
        if let profile { try ReminderListProfiles.save(profile, id: calendar.calendarIdentifier) }
        return calendar
    }

    private func newList() throws -> EKCalendar {
        let calendar = EKCalendar(for: .reminder, eventStore: eventStore)
        guard let source = defaultList?.source ?? lists.first(where: \.allowsContentModifications)?.source
            ?? eventStore.sources.first(where: { $0.sourceType == .local }) else {
            throw ReminderProblem.noAccount
        }
        calendar.source = source
        return calendar
    }

    func importReminders(_ batch: ReminderImport, newListName: String? = nil,
                         existingListID: String? = nil, notify: Bool = true) throws -> EKCalendar {
        let calendar: EKCalendar
        if let existingListID {
            calendar = try list(id: existingListID)
            guard calendar.allowsContentModifications else { throw ReminderProblem.readOnly }
        } else {
            calendar = try newList()
            let name = newListName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            calendar.title = name.isEmpty ? String(localized: "Imported Reminders") : name
            calendar.cgColor = RemindersStyle.deepTeal.cgColor
        }
        try commit {
            if existingListID == nil { try eventStore.saveCalendar(calendar, commit: false) }
            for item in batch.items {
                let reminder = EKReminder(eventStore: eventStore)
                reminder.calendar = calendar
                reminder.title = item.title
                reminder.dueDateComponents = item.due?.components
                applyTimeAlarms(due: item.due, repeats: false, earlyOffsets: [], to: reminder)
                try eventStore.save(reminder, commit: false)
            }
        }
        ReminderChangeNotifications.committed(existingListID == nil ? .listCreated : .created, notify: notify)
        return calendar
    }

    func createList(from template: ReminderListTemplate, name: String) throws -> EKCalendar {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptyListName }
        let calendar = try newList()
        calendar.title = name
        calendar.cgColor = template.color.uiColor.cgColor
        var created: [(EKReminder, Int?)] = []
        try commit {
            try eventStore.saveCalendar(calendar, commit: false)
            for item in template.items {
                let reminder = EKReminder(eventStore: eventStore)
                reminder.calendar = calendar
                reminder.title = item.title
                reminder.notes = item.notes
                reminder.url = item.url
                reminder.priority = item.priority
                try eventStore.save(reminder, commit: false)
                created.append((reminder, item.section))
            }
        }
        defer { ReminderChangeNotifications.committed(.listCreated) }
        let listID = calendar.calendarIdentifier
        try ReminderListProfiles.save(template.profile, id: listID)
        let sections = try ReminderSections.install(template.sections, in: listID)
        for (reminder, index) in created {
            guard let index, sections.indices.contains(index) else { continue }
            try ReminderDetailsStore.shared.save(ReminderDetails(sectionID: sections[index].id),
                                                 id: reminder.calendarItemIdentifier)
        }
        return calendar
    }

    func deleteList(_ id: String, knownReminderIDs: [String]) throws {
        let calendar = try list(id: id)
        guard !calendar.isImmutable else { throw ReminderProblem.readOnly }
        try eventStore.removeCalendar(calendar, commit: true)
        cleanUpDeletedLists([id], reminderIDs: knownReminderIDs)
    }

    func deleteLists(_ ids: [String], notify: Bool = true) async throws {
        let uniqueIDs = Set(ids)
        let calendars = try uniqueIDs.map { try list(id: $0) }
        guard !calendars.isEmpty else { return }
        guard calendars.allSatisfy({ !$0.isImmutable }) else { throw ReminderProblem.readOnly }
        var reminderIDs: [String] = []
        for calendar in calendars {
            reminderIDs += try await reminders(in: calendar).map(\.calendarItemIdentifier)
        }
        let current = try uniqueIDs.map { try list(id: $0) }
        guard current.allSatisfy({ !$0.isImmutable }) else { throw ReminderProblem.readOnly }
        try commit {
            for calendar in current { try eventStore.removeCalendar(calendar, commit: false) }
        }
        cleanUpDeletedLists(uniqueIDs, reminderIDs: reminderIDs, notify: notify)
    }

    private func cleanUpDeletedLists(_ ids: Set<String>, reminderIDs: [String], notify: Bool = true) {
        removeLocalDetails(reminderIDs)
        for id in ids {
            try? ReminderSections.removeList(id)
            try? ReminderGroups.removeList(id)
            try? ReminderListProfiles.remove(id)
        }
        if let defaultID = preferences.string(forKey: defaultListKey), ids.contains(defaultID) {
            preferences.removeObject(forKey: defaultListKey)
        }
        ReminderChangeNotifications.committed(.listDeleted, notify: notify)
    }
    private func removeLocalDetails(_ ids: [String]) {
        let detailsStore = ReminderDetailsStore.shared
        for id in ids { ReminderAlarms.cancel(detailsStore.details(for: id).alarmID) }
        try? detailsStore.remove(ids: ids)
    }

}
