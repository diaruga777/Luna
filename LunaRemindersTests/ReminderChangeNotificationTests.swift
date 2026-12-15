import EventKit
import UserNotifications
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderChangeNotificationTests: XCTestCase {
    func testStoreAndShortcutWritesUseOneChangeTriggerAndClearPreservesAlerts() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        let center = UNUserNotificationCenter.current()
        let store = ReminderStore.shared

        try await withChangeNotifications { baseline in
            let create = CreateLunaReminderIntent()
            create.text = "Prepare a picnic"
            create.list = ReminderListEntity(list)
            let created = try await create.perform()
            let entity = try XCTUnwrap(created.value)

            let complete = SetLunaReminderCompletionIntent()
            complete.reminder = entity
            _ = try await complete.perform()
            _ = try await complete.perform()
            XCTAssertTrue(try store.reminder(id: entity.id).isCompleted)
            complete.completed = false
            _ = try await complete.perform()
            XCTAssertFalse(try store.reminder(id: entity.id).isCompleted)

            try store.deleteReminder(entity.id)
            XCTAssertThrowsError(try store.reminder(id: entity.id))

            // Allow the debounced EventKit check to run so duplicate notifications fail the assertion.
            try await Task.sleep(for: .milliseconds(750))
            let delivered = try await waitForChanges(count: 4, excluding: baseline)
            XCTAssertEqual(operations(delivered), ["completed", "created", "deleted", "reopened"])
            XCTAssertTrue(delivered.allSatisfy {
                $0.request.content.body == "Update wallpaper" && $0.request.content.sound == nil
                    && $0.request.content.interruptionLevel == .passive
            })

            let alertID = UUID().uuidString
            defer { center.removeDeliveredNotifications(withIdentifiers: [alertID]) }
            let alert = UNMutableNotificationContent()
            alert.title = ReminderChangeNotifications.title
            alert.sound = .default
            try await center.add(UNNotificationRequest(identifier: alertID, content: alert, trigger: nil))
            for _ in 0..<40 {
                if await center.deliveredNotifications().contains(where: { $0.request.identifier == alertID }) { break }
                try await Task.sleep(for: .milliseconds(100))
            }

            _ = try await ClearReminderChangeNotificationsIntent().perform()
            var remaining = await center.deliveredNotifications()
            for _ in 0..<40 where remaining.contains(where: { $0.request.content.threadIdentifier == "luna.changes" }) {
                try await Task.sleep(for: .milliseconds(100))
                remaining = await center.deliveredNotifications()
            }
            XCTAssertFalse(remaining.contains { $0.request.content.threadIdentifier == "luna.changes" })
            XCTAssertTrue(remaining.contains { $0.request.identifier == alertID })
            XCTAssertTrue(ReminderChangeNotifications.isEnabled)
        }
    }

    func testNotifyOffKeepsShortcutChangesQuietAfterEventKitRefresh() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }

        try await withChangeNotifications { baseline in
            let create = CreateLunaReminderIntent()
            XCTAssertTrue(create.notify)
            create.text = "Quiet reminder"
            create.list = ReminderListEntity(list)
            create.notify = false
            let created = try await create.perform()
            let reminder = try XCTUnwrap(created.value)
            let store = ReminderStore.shared
            XCTAssertEqual(try store.reminder(id: reminder.id).title, "Quiet reminder")

            let widget = SetWidgetReminderCompletion(reminderID: reminder.id, listID: list.calendarIdentifier,
                                                     row: 0, completionDate: nil)
            widget.notify = false
            _ = try await widget.perform()
            XCTAssertTrue(try store.reminder(id: reminder.id).isCompleted)
            let hold = try XCTUnwrap(ReminderWidgetInfo.completions[reminder.id])
            let undoWidget = SetWidgetReminderCompletion(reminderID: reminder.id, listID: list.calendarIdentifier,
                                                         row: 0, completionDate: hold.stamp)
            undoWidget.notify = false
            _ = try await undoWidget.perform()
            XCTAssertFalse(try store.reminder(id: reminder.id).isCompleted)

            let edit = EditLunaReminderIntent()
            edit.reminder = reminder
            edit.detail = .completed
            edit.notify = false
            _ = try await edit.perform()
            XCTAssertTrue(try store.reminder(id: reminder.id).isCompleted)

            let group = CreateLunaReminderGroupIntent()
            group.name = "Quiet group"
            group.notify = false
            let createdGroup = try await group.perform()
            let entity = try XCTUnwrap(createdGroup.value)
            defer { try? ReminderGroups.delete([entity.id], notify: false) }
            XCTAssertEqual(try ReminderGroups.group(id: entity.id).name, "Quiet group")

            // A silent write can still produce an EventKit change event.
            ReminderChangeNotifications.checkForExternalChanges()
            try await Task.sleep(for: .milliseconds(750))
            let complete = SetLunaReminderCompletionIntent()
            complete.reminder = reminder
            complete.completed = false
            _ = try await complete.perform()

            let delivered = try await waitForChanges(count: 1, excluding: baseline)
            XCTAssertEqual(operations(delivered), ["reopened"])
        }
    }

    func testExternalAddEditCompletionAndWallpaperSettingsUseSameTrigger() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }

        // Daily Word intentionally skips immediate wallpaper updates. A previous
        // editor UI test may have left that mode selected in the test host.
        let previous = ReminderWallpaperSettings.load()
        var settings = previous ?? .init()
        settings.contentMode = .reminders
        try ReminderWallpaperSettings.save(settings)
        defer { try? ReminderWallpaperSettings.save(previous) }

        try await withChangeNotifications { baseline in
            ReminderChangeNotifications.wallpaperDidChange()
            ReminderChangeNotifications.wallpaperDidChange()
            let wallpaper = try await waitForChanges(count: 1, excluding: baseline)
            XCTAssertEqual(operations(wallpaper), ["wallpaperChanged"])

            let added = try fixture.add("Added outside Luna", to: list)
            let addedNotifications = try await waitForChanges(count: 2, excluding: baseline)
            XCTAssertEqual(operations(addedNotifications), ["externalChange", "wallpaperChanged"])

            added.title = "Edited outside Luna"
            try fixture.save(added)
            let edited = try await waitForChanges(count: 3, excluding: baseline)
            XCTAssertEqual(operations(edited), ["externalChange", "externalChange", "wallpaperChanged"])

            added.isCompleted = true
            try fixture.save(added)
            let completed = try await waitForChanges(count: 4, excluding: baseline)
            XCTAssertEqual(operations(completed), ["externalChange", "externalChange", "externalChange", "wallpaperChanged"])
        }
    }

    private func withChangeNotifications(_ test: (Set<String>) async throws -> Void) async throws {
        let wasEnabled = ReminderChangeNotifications.isEnabled
        let center = UNUserNotificationCenter.current()
        try await ReminderChangeNotifications.setEnabled(true)
        ReminderChangeNotifications.checkForExternalChanges()
        do {
            try await Task.sleep(for: .milliseconds(800))
            let baseline = Set(await center.deliveredNotifications().map(\.request.identifier))
            try await test(baseline)
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        await ReminderChangeNotifications.clearDelivered()
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }

    private func waitForChanges(count: Int, excluding baseline: Set<String>) async throws -> [UNNotification] {
        let center = UNUserNotificationCenter.current()
        var changes: [UNNotification] = []
        for _ in 0..<40 {
            changes = await center.deliveredNotifications().filter {
                $0.request.content.title == ReminderChangeNotifications.title
                    && $0.request.content.threadIdentifier == "luna.changes"
                    && !baseline.contains($0.request.identifier)
            }
            if changes.count >= count { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return changes
    }

    private func operations(_ notifications: [UNNotification]) -> [String] {
        notifications.compactMap { $0.request.content.userInfo["operation"] as? String }.sorted()
    }
}
