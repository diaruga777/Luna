import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderWidgetCompletionTests: XCTestCase {
    func testWidgetCompletesAndReopensTheSameReminder() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        let reminder = try fixture.add("Pack lunch", to: list)
        let id = reminder.calendarItemIdentifier
        let listID = list.calendarIdentifier
        let store = ReminderStore.shared
        defer { ReminderWidgetInfo.record(nil, for: id) }

        _ = try await SetWidgetReminderCompletion(reminderID: id, listID: listID, row: 2, completionDate: nil).perform()
        XCTAssertTrue(try store.reminder(id: id).isCompleted)
        let hold = try XCTUnwrap(ReminderWidgetInfo.completions[id])
        XCTAssertEqual(hold.row, 2)
        XCTAssertEqual(hold.listID, listID)

        _ = try await SetWidgetReminderCompletion(reminderID: id, listID: listID, row: 2,
                                                  completionDate: hold.stamp.addingTimeInterval(-60)).perform()
        XCTAssertTrue(try store.reminder(id: id).isCompleted)

        _ = try await SetWidgetReminderCompletion(reminderID: id, listID: listID, row: 2, completionDate: hold.stamp).perform()
        XCTAssertFalse(try store.reminder(id: id).isCompleted)
        XCTAssertNil(ReminderWidgetInfo.completions[id])
    }

    func testWidgetCanReopenARepeatingReminder() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        let due = ReminderDue(date: .now.addingTimeInterval(3600), includesTime: true)
        let reminder = try fixture.add("Water plants", to: list, due: due.components)
        reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil))
        try fixture.save(reminder)
        let id = reminder.calendarItemIdentifier
        let listID = list.calendarIdentifier
        defer { ReminderWidgetInfo.record(nil, for: id) }

        let originalDue = ReminderDue(reminder.dueDateComponents)?.date
        let complete = SetWidgetReminderCompletion(reminderID: id, listID: listID, row: 0,
                                                   dueDate: originalDue, completionDate: nil)
        _ = try await complete.perform()
        _ = try await complete.perform() // A stale widget button must not complete tomorrow's occurrence.
        let hold = try XCTUnwrap(ReminderWidgetInfo.completions[id])
        let store = ReminderStore.shared
        XCTAssertNotNil(hold.undo.recurrence)

        _ = try await SetWidgetReminderCompletion(reminderID: id, listID: listID, row: 0, completionDate: hold.stamp).perform()
        let remaining = try await store.incompleteReminders(in: store.list(id: listID))
        XCTAssertEqual(remaining.map(\.calendarItemIdentifier), [id])
        XCTAssertTrue(try store.reminder(id: id).hasRecurrenceRules)
        XCTAssertEqual(ReminderDue(remaining.first?.dueDateComponents)?.date, originalDue)
        let all = try await store.reminders(in: store.list(id: listID))
        XCTAssertEqual(all.count, 1)
    }
}
