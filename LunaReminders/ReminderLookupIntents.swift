import AppIntents
import EventKit

struct GetLunaReminderDetailsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Details of Reminders"
    static let description = IntentDescription("Read the current details of reminders. Choose a property from the result to use in another action.")
    @Parameter(title: "Reminders") var reminders: [LunaReminderEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("Get details of \(\.$reminders)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[LunaReminderEntity]> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let details = try reminders.map { try LunaReminderEntity(store.reminder(id: $0.id)) }
        return .result(value: details)
    }
}

struct GetUpcomingLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Upcoming Reminders"
    static let description = IntentDescription("Get incomplete reminders with upcoming due dates, soonest first.")
    @Parameter(title: "List") var list: ReminderListEntity?
    @Parameter(title: "Limit", default: 10) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Get the next \(\.$limit) reminders") { \.$list }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[LunaReminderEntity]> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let calendar = try list.map { try store.list(id: $0.id) }
        let now = Date.now
        let today = Calendar.current.startOfDay(for: now)
        let reminders = try await store.reminders(in: calendar).compactMap { item -> (EKReminder, Date)? in
            guard !item.isCompleted, let due = ReminderDue(item.dueDateComponents),
                  due.date >= (due.includesTime ? now : today) else { return nil }
            return (item, due.date)
        }.sorted { $0.1 < $1.1 }
        return .result(value: reminders.prefix(max(0, limit)).map { LunaReminderEntity($0.0) })
    }
}
