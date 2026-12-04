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
        do {
            for reminder in reminders {
                reminder.isCompleted = completed
                try store.save(reminder, commit: false)
            }
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
    }
}
