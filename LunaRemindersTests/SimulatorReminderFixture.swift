import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class SimulatorReminderFixture {
    private let eventStore = EKEventStore()

    init() throws {
        #if targetEnvironment(simulator)
        guard ReminderStore.authorization == .fullAccess else { throw ReminderProblem.permission }
        #else
        throw XCTSkip("Run the EventKit integration tests on an isolated simulator.")
        #endif
    }

    func makeList() throws -> EKCalendar {
        let source = try XCTUnwrap(eventStore.sources.first { $0.sourceType == .local })
        let list = EKCalendar(for: .reminder, eventStore: eventStore)
        list.source = source
        list.title = "Luna QA " + UUID().uuidString
        try eventStore.saveCalendar(list, commit: true)
        return list
    }

    func remove(_ list: EKCalendar) {
        try? eventStore.removeCalendar(list, commit: true)
    }

    @discardableResult
    func add(_ title: String, to list: EKCalendar, due: DateComponents? = nil, priority: Int = 0,
             notes: String? = nil, alerts: [EKAlarm] = []) throws -> EKReminder {
        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = list
        reminder.title = title
        reminder.priority = priority
        reminder.dueDateComponents = due
        reminder.notes = notes
        for alert in alerts { reminder.addAlarm(alert) }
        try save(reminder)
        return reminder
    }

    func save(_ reminder: EKReminder) throws {
        try eventStore.save(reminder, commit: true)
    }
}
