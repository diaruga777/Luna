import EventKit
import UserNotifications
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderCompletionNotificationTests: XCTestCase {
    func testExternalCompletionsNotifyOnceUntilTurnedOff() async throws {
        let fixture = try SimulatorReminderFixture()
        let firstList = try fixture.makeList()
        let secondList = try fixture.makeList()
        let suite = "ReminderCompletionNotificationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let center = UNUserNotificationCenter.current()
        let store = ReminderStore.shared
        let notifications = ReminderCompletionNotifications(store: store, defaults: defaults)
        defer {
            defaults.removePersistentDomain(forName: suite)
            fixture.remove(secondList)
            fixture.remove(firstList)
        }

        let historical = try fixture.add("Completed before enabling", to: firstList)
        historical.completionDate = .now.addingTimeInterval(-3600)
        try fixture.save(historical)
        let first = try fixture.add("Completed after enabling", to: firstList)
        let second = try fixture.add("Completed on another list", to: secondList)
        let itemIDs = Set([historical, first, second].map(\.calendarItemIdentifier))

        func delivered() async -> [UNNotification] {
            await center.deliveredNotifications().filter { notification in
                guard let id = notification.request.content.userInfo["itemID"] as? String else { return false }
                return itemIDs.contains(id)
            }
        }

        XCTAssertFalse(notifications.isEnabled)
        try await notifications.setEnabled(true)
        let changed = expectation(forNotification: .EKEventStoreChanged, object: nil)
        first.isCompleted = true
        try fixture.save(first)
        second.isCompleted = true
        try fixture.save(second)
        await fulfillment(of: [changed], timeout: 5)
        await notifications.refresh()

        var posted = await delivered()
        for _ in 0..<30 where posted.count < 2 {
            try await Task.sleep(for: .milliseconds(100))
            posted = await delivered()
        }
        defer { center.removeDeliveredNotifications(withIdentifiers: posted.map(\.request.identifier)) }
        XCTAssertEqual(Set(posted.compactMap { $0.request.content.userInfo["itemID"] as? String }),
                       [first.calendarItemIdentifier, second.calendarItemIdentifier])
        for notification in posted {
            XCTAssertEqual(notification.request.content.title, "Luna.reminders.reminder.completed")
            XCTAssertEqual(notification.request.content.interruptionLevel, .passive)
            XCTAssertTrue(notification.request.content.body.isEmpty)
        }

        let reopened = ReminderCompletionNotifications(store: store, defaults: defaults)
        XCTAssertTrue(reopened.isEnabled)
        await reopened.refresh()
        let checkedAgain = await delivered()
        XCTAssertEqual(checkedAgain.map(\.date).sorted(), posted.map(\.date).sorted())

        try await reopened.setEnabled(false)
        XCTAssertFalse(ReminderCompletionNotifications(store: store, defaults: defaults).isEnabled)
        let disabled = try fixture.add("Completed while off", to: secondList)
        disabled.isCompleted = true
        try fixture.save(disabled)
        await reopened.refresh()
        let cleared = await center.deliveredNotifications().filter {
            let id = $0.request.content.userInfo["itemID"] as? String
            return id == disabled.calendarItemIdentifier || id.map(itemIDs.contains) == true
        }
        XCTAssertTrue(cleared.isEmpty)
    }
}
