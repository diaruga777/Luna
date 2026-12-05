import EventKit
import UserNotifications
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderChangeNotificationTests: XCTestCase {
    func testIntentWritesAreQuietAndStoreWritesPostChangeNotifications() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let destination = try fixture.makeList()
        let center = UNUserNotificationCenter.current()
        let store = ReminderStore.shared
        let wasEnabled = ReminderChangeNotifications.isEnabled
        let completionNotifications = ReminderCompletionNotifications.shared
        let completionWasEnabled = completionNotifications.isEnabled
        let previousSettings = ReminderWallpaperSettings.load()
        let snapshotKey = "reminders.lastGeneratedWallpaperReminders"
        let previousSnapshot = UserDefaults.standard.data(forKey: snapshotKey)
        var settings = ReminderWallpaperSettings()
        settings.listID = list.calendarIdentifier
        try ReminderWallpaperSettings.save(settings)
        let snippetReminder = try fixture.add("Check the weather", to: list)
        let due = ReminderDue(date: .now.addingTimeInterval(3600), includesTime: true)
        let repeating = try fixture.add("Water the plants", to: list, due: due.components)
        repeating.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil))
        try fixture.save(repeating)
        let baseline = Set(await center.deliveredNotifications().map(\.request.identifier))
        defer {
            try? ReminderWallpaperSettings.save(previousSettings)
            UserDefaults.standard.set(previousSnapshot, forKey: snapshotKey)
            fixture.remove(list)
            fixture.remove(destination)
        }
        try await ReminderChangeNotifications.setEnabled(true)
        do {
            try await completionNotifications.setEnabled(true)
            try await Task.sleep(for: .milliseconds(700))
            let create = CreateLunaReminderIntent()
            create.text = "Prepare a picnic"
            create.notes = "Bring the rug"
            create.list = ReminderListEntity(list)

            let created = try await create.perform()
            try await Task.sleep(for: .milliseconds(700))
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
            await completionNotifications.refresh()
            try await Task.sleep(for: .milliseconds(500))
            let completionAlerts = await center.deliveredNotifications().filter {
                $0.request.content.userInfo["itemID"] as? String == movedEntity.id
            }
            XCTAssertTrue(completionAlerts.isEmpty)

            complete.completed = false
            _ = try await complete.perform()
            XCTAssertFalse(try store.reminder(id: movedEntity.id).isCompleted)

            _ = try await GenerateReminderWallpaperIntent().perform()
            let snippetRows = LastWallpaperRemindersSnippetIntent.rows()
            let row = try XCTUnwrap(snippetRows.first { $0.id == snippetReminder.calendarItemIdentifier })
            _ = try await SetWallpaperSnippetCompletionIntent(row: row).perform()
            let repeatingRow = try XCTUnwrap(snippetRows.first { $0.id == repeating.calendarItemIdentifier })
            _ = try await SetWallpaperSnippetCompletionIntent(row: repeatingRow).perform()
            let history = try XCTUnwrap(ReminderWallpaper.lastSnippetReminders.first { $0.id == repeatingRow.id }?
                .completion?.undo.recurrence?.historyID)
            let checkedRow = try XCTUnwrap(LastWallpaperRemindersSnippetIntent.rows().first { $0.id == row.id })
            XCTAssertTrue(checkedRow.completed)
            await completionNotifications.refresh()
            try await Task.sleep(for: .milliseconds(500))
            _ = try await SetWallpaperSnippetCompletionIntent(row: checkedRow).perform()
            XCTAssertFalse(try store.reminder(id: row.id).isCompleted)
            let snippetCompletionAlerts = await center.deliveredNotifications().filter {
                guard let id = $0.request.content.userInfo["itemID"] as? String else { return false }
                return id == row.id || id == repeatingRow.id || id == history
            }
            XCTAssertTrue(snippetCompletionAlerts.isEmpty)

            try await Task.sleep(for: .milliseconds(700))
            try store.deleteReminder(movedEntity.id)
            XCTAssertThrowsError(try store.reminder(id: movedEntity.id))

            let expected: Set<String> = ["deleted"]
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
            XCTAssertTrue(delivered.allSatisfy {
                $0.request.content.body.isEmpty && $0.request.content.sound == nil
                    && $0.request.content.interruptionLevel == .passive
            })

            let completionID = "luna.reminders.completed.\(UUID()).test"
            let alertID = UUID().uuidString
            let fixtureIDs: Set<String> = [completionID, alertID]
            defer { center.removeDeliveredNotifications(withIdentifiers: Array(fixtureIDs)) }

            let completion = UNMutableNotificationContent()
            completion.title = ReminderCompletionNotifications.title
            completion.interruptionLevel = .passive
            completion.threadIdentifier = "luna.changes"
            try await center.add(UNNotificationRequest(identifier: completionID, content: completion, trigger: nil))

            let alert = UNMutableNotificationContent()
            // The app delegate only lists known titles while the test host is in the foreground.
            alert.title = ReminderCompletionNotifications.title
            alert.sound = .default
            try await center.add(UNNotificationRequest(identifier: alertID, content: alert, trigger: nil))

            var deliveredIDs: Set<String> = []
            for _ in 0..<40 {
                deliveredIDs = Set(await center.deliveredNotifications().map(\.request.identifier))
                if fixtureIDs.isSubset(of: deliveredIDs) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(fixtureIDs.isSubset(of: deliveredIDs))

            _ = try await ClearReminderChangeNotificationsIntent().perform()
            var remaining: [UNNotification] = []
            for _ in 0..<40 {
                remaining = await center.deliveredNotifications()
                if !remaining.contains(where: { $0.request.content.threadIdentifier == "luna.changes" }) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertFalse(remaining.contains { $0.request.content.threadIdentifier == "luna.changes" })
            XCTAssertFalse(remaining.contains { $0.request.identifier == completionID })
            XCTAssertTrue(remaining.contains { $0.request.identifier == alertID })
            XCTAssertTrue(ReminderChangeNotifications.isEnabled)
        } catch {
            try? await completionNotifications.setEnabled(completionWasEnabled)
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await completionNotifications.setEnabled(completionWasEnabled)
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }

    func testExternalCreationIsQuietAndLaterEditPostsNotification() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let existing = try fixture.add("Existing reminder", to: list)
        let savedSettings = ReminderWallpaperSettings.load()
        let wasEnabled = ReminderChangeNotifications.isEnabled
        var settings = ReminderWallpaperSettings()
        settings.listID = list.calendarIdentifier
        settings.order = .title
        settings.rowLimit = 1
        try ReminderWallpaperSettings.save(settings)
        defer {
            try? ReminderWallpaperSettings.save(savedSettings)
            fixture.remove(list)
        }

        try await ReminderChangeNotifications.setEnabled(true)
        do {
            let center = UNUserNotificationCenter.current()
            let baseline = Set(await center.deliveredNotifications().map(\.request.identifier))
            settings.showHeading = false
            try ReminderWallpaperSettings.save(settings)
            ReminderChangeNotifications.wallpaperDidChange()
            ReminderChangeNotifications.wallpaperDidChange()

            func operations() async -> [String] {
                await center.deliveredNotifications().compactMap {
                    guard $0.request.content.title == ReminderChangeNotifications.title,
                          !baseline.contains($0.request.identifier) else { return nil }
                    return $0.request.content.userInfo["operation"] as? String
                }
            }

            for _ in 0..<40 {
                if await operations().contains("wallpaperChanged") { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let added = try fixture.add("Added outside Luna", to: list)
            try await Task.sleep(for: .seconds(1))
            let reminders = try await ReminderStore.shared.incompleteReminders(in: list)
            XCTAssertEqual(Set(reminders.map(\.calendarItemIdentifier)),
                           [added.calendarItemIdentifier, existing.calendarItemIdentifier])
            let afterCreation = await operations()
            XCTAssertEqual(afterCreation, ["wallpaperChanged"])

            added.title = "Edited outside Luna"
            try fixture.save(added)
            for _ in 0..<40 {
                if await operations().contains("externalChange") { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let received = await operations()
            XCTAssertEqual(received.sorted(), ["externalChange", "wallpaperChanged"])
            await ReminderChangeNotifications.clearDelivered()
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }
}
