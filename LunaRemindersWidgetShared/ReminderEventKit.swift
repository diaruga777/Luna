import EventKit

@MainActor
enum ReminderEventKit {
    static var authorization: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }

    static func fetch(_ predicate: NSPredicate, from store: EKEventStore) async -> [EKReminder]? {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: $0) }
        }
    }

    static func commitCompletion(_ completed: Bool, for reminders: [EKReminder], in store: EKEventStore) throws {
        try commit(in: store) {
            for reminder in reminders {
                reminder.isCompleted = completed
                try store.save(reminder, commit: false)
            }
        }
    }

    struct CompletionUndo: Codable {
        struct Recurrence: Codable {
            let historyID: String
            let historyModified: Date?
            let nextStart: DateComponents?
            let nextDue: DateComponents?
        }

        let stamp: Date
        var recurrence: Recurrence?

        func matches(_ reminder: EKReminder, in store: EKEventStore) -> Bool {
            if let recurrence {
                return history(for: reminder, recurrence: recurrence, in: store) != nil
            }
            return reminder.isCompleted && reminder.completionDate == stamp
        }

        func history(for reminder: EKReminder, recurrence: Recurrence, in store: EKEventStore) -> EKReminder? {
            guard !reminder.isCompleted, reminder.hasRecurrenceRules,
                  reminder.startDateComponents == recurrence.nextStart, reminder.dueDateComponents == recurrence.nextDue,
                  let history = store.calendarItem(withIdentifier: recurrence.historyID) as? EKReminder,
                  history.calendar.calendarIdentifier == reminder.calendar.calendarIdentifier,
                  history.isCompleted, history.completionDate == stamp,
                  history.lastModifiedDate == recurrence.historyModified else { return nil }
            return history
        }
    }

    static func completeWithUndo(_ reminder: EKReminder, in store: EKEventStore,
                                 commit: () throws -> Void) async throws -> CompletionUndo? {
        let id = reminder.calendarItemIdentifier
        // EventKit keeps the original ID for the next occurrence and inserts a
        // separate completed item. Capture its old schedule and distinguish
        // newly created history from already completed copies in the same list.
        let due = reminder.dueDateComponents
        let start = reminder.startDateComponents
        let created = reminder.creationDate
        let title = reminder.title
        let notes = reminder.notes
        let priority = reminder.priority
        let predicate = reminder.hasRecurrenceRules ? store.predicateForCompletedReminders(
            withCompletionDateStarting: .now.addingTimeInterval(-5), ending: nil, calendars: [reminder.calendar]
        ) : nil
        var previousIDs = Set<String>()
        if let predicate {
            guard let previous = await fetch(predicate, from: store) else { return nil }
            previousIDs = Set(previous.map(\.calendarItemIdentifier))
            guard let latest = store.calendarItem(withIdentifier: id) as? EKReminder, !latest.isCompleted,
                  latest.startDateComponents == start, latest.dueDateComponents == due else { return nil }
        }
        try commit()
        guard let current = store.calendarItem(withIdentifier: id) as? EKReminder else { return nil }
        if current.isCompleted, let stamp = current.completionDate { return CompletionUndo(stamp: stamp) }
        guard let predicate, let completed = await fetch(predicate, from: store) else { return nil }
        let matches = completed.filter {
            !previousIDs.contains($0.calendarItemIdentifier) && $0.creationDate == created && $0.title == title
                && $0.notes == notes && $0.priority == priority
                && $0.startDateComponents == start && $0.dueDateComponents == due
        }
        guard matches.count == 1, let history = matches.first, let stamp = history.completionDate else { return nil }
        let recurrence = CompletionUndo.Recurrence(historyID: history.calendarItemIdentifier,
                                                   historyModified: history.lastModifiedDate,
                                                   nextStart: current.startDateComponents,
                                                   nextDue: current.dueDateComponents)
        return CompletionUndo(stamp: stamp, recurrence: recurrence)
    }

    @discardableResult
    static func undoRecurrence(_ completion: CompletionUndo, for reminder: EKReminder,
                               in store: EKEventStore) throws -> Bool {
        guard let recurrence = completion.recurrence,
              let history = completion.history(for: reminder, recurrence: recurrence, in: store) else { return false }
        try commit(in: store) {
            reminder.startDateComponents = history.startDateComponents
            reminder.dueDateComponents = history.dueDateComponents
            try store.save(reminder, commit: false)
            try store.remove(history, commit: false)
        }
        return true
    }

    private static func commit(in store: EKEventStore, changes: () throws -> Void) throws {
        do {
            try changes()
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
    }
}
