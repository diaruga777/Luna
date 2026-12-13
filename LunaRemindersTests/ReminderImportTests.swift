import AppIntents
import EventKit
import XCTest
@testable import LunaReminders

final class ReminderImportTests: XCTestCase {
    func testSimpleCSVPreservesTitlesAndSkipsEmptyCells() throws {
        let csv = "\u{FEFF}Milk, Bread, \"Apples, green\"\r\n\r\n\"Say \"\"hi\"\"\"\n2028-03-15,,Milk"
        let batch = try ReminderImport(csv: csv)
        XCTAssertEqual(batch.items.map(\.title), ["Milk", "Bread", "Apples, green", "Say \"hi\"", "2028-03-15", "Milk"])
        XCTAssertTrue(batch.items.allSatisfy { $0.due == nil })
        XCTAssertEqual(try ReminderImport(csv: "Title\nRead\nSleep").items.map(\.title), ["Read", "Sleep"])
    }

    func testInvalidFilesFailBeforeSaving() {
        for csv in ["", " , \n", "\"unclosed", "Title,Due\n", "Title,Due\n,2028-02-29",
                    "title,due\nOne,\nTwo,2028-02-30", "Title,Due\nOne,2028-03-02 25:00",
                    "Title,Due\nOne,2028-03-02,Extra"] {
            XCTAssertThrowsError(try ReminderImport(csv: csv), csv)
        }
        XCTAssertThrowsError(try ReminderImport(text: "One", separator: ""))
        XCTAssertThrowsError(try ReminderImport(titles: [" ", "\n"]))
    }

    @MainActor
    func testCSVAppliesOnlyTimedAlertsAndAppendsToSameList() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        try fixture.add("Original", to: list)
        let batch = try ReminderImport(csv: """
            Title, Due
            Book flights,2028-02-29
            "Pack, then leave",2028-03-01 09:05
            Return keys,
            """)
        let store = ReminderStore.shared
        let result = try store.importReminders(batch, newListName: "Ignored", existingListID: list.calendarIdentifier)
        XCTAssertEqual(result.calendarIdentifier, list.calendarIdentifier)
        XCTAssertEqual(result.title, list.title)
        let saved = try await store.reminders(in: result)
        XCTAssertEqual(saved.count, 4)
        let allDay = try XCTUnwrap(saved.first { $0.title == "Book flights" })
        XCTAssertEqual(allDay.dueDateComponents?.day, 29)
        XCTAssertNil(allDay.dueDateComponents?.hour)
        XCTAssertFalse(allDay.hasAlarms)
        let timed = try XCTUnwrap(saved.first { $0.title == "Pack, then leave" })
        XCTAssertEqual(timed.dueDateComponents?.hour, 9)
        XCTAssertEqual(timed.dueDateComponents?.minute, 5)
        XCTAssertEqual(timed.alarms?.first?.absoluteDate, batch.items[1].due?.date)
        let plain = try XCTUnwrap(saved.first { $0.title == "Return keys" })
        XCTAssertNil(plain.dueDateComponents)
        XCTAssertFalse(plain.hasAlarms)
    }
}
