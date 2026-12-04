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
}
