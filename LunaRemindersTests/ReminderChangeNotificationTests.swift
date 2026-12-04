import EventKit
import UserNotifications
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderChangeNotificationTests: XCTestCase {
    func testIntentAndStoreWritesPostChangeNotifications() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let destination = try fixture.makeList()
        let center = UNUserNotificationCenter.current()
        let store = ReminderStore.shared
        let wasEnabled = ReminderChangeNotifications.isEnabled
        let baseline = Set(await center.deliveredNotifications().map(\.request.identifier))
        defer {
            fixture.remove(list)
            fixture.remove(destination)
        }
        try await ReminderChangeNotifications.setEnabled(true)
        do {
            let create = CreateLunaReminderIntent()
            create.text = "Prepare a picnic"
            create.notes = "Bring the rug"
            create.list = ReminderListEntity(list)

            let created = try await create.perform()
            let entity = try XCTUnwrap(created.value)
            let find = FindLunaRemindersIntent()
            find.list = ReminderListEntity(list)
            find.text = "rug"
            let found = try await find.perform()
            XCTAssertEqual(found.value?.map(\.id), [entity.id])

            let edit = EditLunaReminderIntent()
            edit.reminder = entity
            edit.titleText = "Pack for the picnic"
            edit.tags = ["weekend"]
            let updated = try await edit.perform()
            let edited = try XCTUnwrap(updated.value)
            XCTAssertEqual(edited.title, "Pack for the picnic")
            XCTAssertEqual(edited.notes, "Bring the rug")
            XCTAssertEqual(edited.tags, ["weekend"])

            XCTAssertThrowsError(try store.deleteReminders([edited.id, "missing-id"]))
            XCTAssertEqual(try store.reminder(id: edited.id).title, edited.title)

            let move = MoveLunaRemindersIntent()
            move.reminders = [edited, edited]
            move.list = ReminderListEntity(destination)
            _ = try await move.perform()
            find.list = move.list
            find.tag = "weekend"
            let moved = try await find.perform()
            let movedEntity = try XCTUnwrap(moved.value?.first)
            XCTAssertEqual(moved.value?.count, 1)
            XCTAssertEqual(movedEntity.list.id, destination.calendarIdentifier)

            let complete = SetLunaReminderCompletionIntent()
            complete.reminder = movedEntity
            complete.completed = true
            _ = try await complete.perform()
            _ = try await complete.perform()
            XCTAssertTrue(try store.reminder(id: movedEntity.id).isCompleted)

            complete.completed = false
            _ = try await complete.perform()
            XCTAssertFalse(try store.reminder(id: movedEntity.id).isCompleted)
            try store.deleteReminder(movedEntity.id)
            XCTAssertThrowsError(try store.reminder(id: movedEntity.id))

            let expected: Set<String> = ["created", "edited", "moved", "completed", "reopened", "deleted"]
            var delivered: [UNNotification] = []
            for _ in 0..<40 {
                delivered = await center.deliveredNotifications().filter {
                    $0.request.content.title == ReminderChangeNotifications.title
                        && !baseline.contains($0.request.identifier)
                }
                if delivered.count >= expected.count { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(delivered.count, expected.count)
            XCTAssertEqual(Set(delivered.compactMap { $0.request.content.userInfo["operation"] as? String }), expected)
            XCTAssertTrue(delivered.allSatisfy { $0.request.content.body.isEmpty })
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier))
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }
}
