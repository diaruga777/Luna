import AppIntents
import EventKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderIntentTests: XCTestCase {
    func testCreateReminderModesIgnoreUnusedFieldsAndKeepLegacyDates() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        let date = Date.now.addingTimeInterval(86_400)
        let intent = CreateLunaReminderIntent()
        intent.text = "Collect the keys"
        intent.list = ReminderListEntity(list)
        intent.alertTime = date
        intent.repeatFrequency = .daily

        let legacyResult = try await intent.perform()
        let legacy = try XCTUnwrap(legacyResult.value)
        XCTAssertNotNil(legacy.dueDate)

        intent.alert = .noAlert
        let noAlertResult = try await intent.perform()
        let noAlert = try XCTUnwrap(noAlertResult.value)
        XCTAssertNil(noAlert.dueDate)
        let store = ReminderStore.shared
        XCTAssertFalse(try store.reminder(id: noAlert.id).hasRecurrenceRules)

        intent.alert = .onDate
        let allDayResult = try await intent.perform()
        let allDay = try XCTUnwrap(allDayResult.value)
        let reminder = try store.reminder(id: allDay.id)
        XCTAssertEqual(ReminderDue(reminder.dueDateComponents)?.includesTime, false)
        XCTAssertTrue(reminder.hasRecurrenceRules)
    }

    func testEditReminderUsesOnlySelectedDetailAndPreservesLegacyMultiEdit() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        defer { fixture.remove(list) }
        let reminder = try fixture.add("Old title", to: list, notes: "Original notes")
        let intent = EditLunaReminderIntent()
        intent.reminder = LunaReminderEntity(reminder)
        intent.titleText = "New title"
        intent.notes = "New notes"
        intent.detail = .title

        let titleResult = try await intent.perform()
        let renamed = try XCTUnwrap(titleResult.value)
        XCTAssertEqual(renamed.title, "New title")
        XCTAssertEqual(renamed.notes, "Original notes")

        intent.reminder = renamed
        intent.detail = .completed
        let completionResult = try await intent.perform()
        let completed = try XCTUnwrap(completionResult.value)
        XCTAssertTrue(completed.isCompleted)
        XCTAssertEqual(completed.notes, "Original notes")

        intent.reminder = completed
        intent.detail = nil
        intent.titleText = "Another title"
        let multiEditResult = try await intent.perform()
        let updated = try XCTUnwrap(multiEditResult.value)
        XCTAssertEqual(updated.title, "Another title")
        XCTAssertEqual(updated.notes, "New notes")
    }

    func testCreateReminderListAssignsParentGroupAndReturnsList() async throws {
        _ = try SimulatorReminderFixture()
        let group = try ReminderGroups.save(name: "Shortcut QA", listIDs: [])
        defer { try? ReminderGroups.delete([group.id]) }
        let intent = CreateLunaReminderListIntent()
        intent.name = "Shortcut QA " + UUID().uuidString
        intent.kind = .groceries
        intent.group = ReminderGroupEntity(group)

        let result = try await intent.perform()
        let list = try XCTUnwrap(result.value)
        defer { try? ReminderStore.shared.deleteList(list.id, knownReminderIDs: []) }
        XCTAssertEqual(list.kind, .groceries)
        XCTAssertEqual(try ReminderGroups.group(id: group.id).listIDs, [list.id])
    }

    func testReminderWallpaperUsesSavedSettingsAndSupportsLegacyListNames() async throws {
        let fixture = try SimulatorReminderFixture()
        let inbox = try fixture.makeList()
        let errands = try fixture.makeList()
        let defaults = UserDefaults.standard
        let previousDefault = defaults.string(forKey: "reminders.defaultListID")
        let previousOrder = defaults.string(forKey: "reminders.order")
        let previousSettings = ReminderWallpaperSettings.load()
        defer {
            fixture.remove(errands)
            fixture.remove(inbox)
            try? ReminderWallpaperSettings.save(previousSettings)
            defaults.set(previousDefault, forKey: "reminders.defaultListID")
            defaults.set(previousOrder, forKey: "reminders.order")
        }
        try ReminderWallpaperSettings.save(nil)
        defaults.set(inbox.calendarIdentifier, forKey: "reminders.defaultListID")
        defaults.set(ReminderOrder.priority.rawValue, forKey: "reminders.order")
        try fixture.add("Read library book", to: inbox)
        try fixture.add("Water plants", to: inbox, priority: 1)
        let completed = try fixture.add("Return keys", to: inbox)
        completed.isCompleted = true
        try fixture.save(completed)

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let due = Calendar.current.dateComponents(in: .current, from: date)
        let alarm = EKAlarm(absoluteDate: date.addingTimeInterval(-900))
        try fixture.add("Buy a notebook", to: errands, due: due, notes: "For the trip", alerts: [alarm])
        try fixture.add("Apple from the market", to: errands, priority: 1)

        let size = ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen)
        let implicit = try await GenerateReminderWallpaperIntent().perform()
        let implicitFile = try XCTUnwrap(implicit.value)
        let titles = ["Water plants", "Read library book"].map { ReminderWallpaper.Row(title: $0) }
        let expectedDefault = try ReminderWallpaper.png(.reminders("Reminders", titles, total: 2),
                                                        pixels: size, settings: .init())
        XCTAssertEqual(implicitFile.type, .png)
        XCTAssertEqual(implicitFile.data, expectedDefault)

        let action = GenerateReminderWallpaperIntent()
        action.listName = " " + errands.title.uppercased() + " "
        let legacy = try await action.perform()
        let legacyFile = try XCTUnwrap(legacy.value)
        let legacyRows = ["Apple from the market", "Buy a notebook"].map { ReminderWallpaper.Row(title: $0) }
        let expectedLegacy = try ReminderWallpaper.png(.reminders(errands.title, legacyRows, total: 2),
                                                       pixels: size, settings: .init())
        XCTAssertEqual(legacyFile.data, expectedLegacy)

        var settings = ReminderWallpaperSettings()
        settings.listID = errands.calendarIdentifier
        settings.order = .due
        settings.rowLimit = 1
        settings.metadata = [.dueDate, .alerts, .notes]
        settings.typeface = .rounded
        settings.rowStyle = .diamond
        settings.background = .solid
        settings.firstColor = .init(.purple)
        try ReminderWallpaperSettings.save(settings)

        action.listName = inbox.title
        let configured = try await action.perform()
        let file = try XCTUnwrap(configured.value)
        let dueLabel = date.formatted(date: .abbreviated, time: .shortened)
        let alertLabel = date.addingTimeInterval(-900).formatted(date: .abbreviated, time: .shortened)
        let notebook = ReminderWallpaper.Row(title: "Buy a notebook",
                                            metadata: ["Due: \(dueLabel)", "Alerts: \(alertLabel)", "For the trip"])
        let rows = [notebook, ReminderWallpaper.Row(title: "Apple from the market")]
        let expected = try ReminderWallpaper.png(.reminders(errands.title, rows, total: 2),
                                                 pixels: size, settings: settings)
        XCTAssertEqual(file.data, expected)
        try assertWallpaperFile(file)
    }

    func testReadsExternalChangesAndWallpaperRunFetchesNewestData() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        var settings = ReminderWallpaperSettings()
        settings.listID = list.calendarIdentifier
        let previousSettings = ReminderWallpaperSettings.load()
        defer {
            fixture.remove(list)
            try? ReminderWallpaperSettings.save(previousSettings)
        }
        try ReminderWallpaperSettings.save(settings)
        let store = ReminderStore.shared
        let empty = try await ReminderWallpaper.load(listID: settings.listID, from: store)
        XCTAssertTrue(empty.reminders.isEmpty)

        let before = try await GenerateReminderWallpaperIntent().perform()
        let changed = expectation(forNotification: .EKEventStoreChanged, object: nil)
        let reminder = try fixture.add("Written outside Luna", to: list)
        await fulfillment(of: [changed], timeout: 5)
        let read = try await ReminderWallpaper.load(listID: settings.listID, from: store)
        XCTAssertEqual(read.reminders.map(\.title), ["Written outside Luna"])
        let after = try await GenerateReminderWallpaperIntent().perform()
        XCTAssertNotEqual(before.value?.data, after.value?.data)

        let completed = expectation(forNotification: .EKEventStoreChanged, object: nil)
        reminder.isCompleted = true
        try fixture.save(reminder)
        await fulfillment(of: [completed], timeout: 5)
        let final = try await GenerateReminderWallpaperIntent().perform()
        XCTAssertEqual(before.value?.data, final.value?.data)
    }

    func testWallpaperSnippetKeepsSnapshotOrderDuringUndoAndRemovesExpiredCompletion() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let defaults = UserDefaults.standard
        let key = "reminders.lastGeneratedWallpaperReminders"
        let previous = defaults.data(forKey: key)
        defer {
            defaults.set(previous, forKey: key)
            fixture.remove(list)
        }

        let first = try fixture.add("Zebra", to: list)
        let second = try fixture.add("Apple", to: list)
        // Use the array format saved by earlier builds.
        let snapshot = [first, second].map { ["id": $0.calendarItemIdentifier, "title": $0.title ?? ""] }
        defaults.set(try JSONEncoder().encode(snapshot), forKey: key)
        let rows = LastWallpaperRemindersSnippetIntent.rows()
        XCTAssertEqual(rows.map(\.title), ["Zebra", "Apple"])

        let complete = SetWallpaperSnippetCompletionIntent(row: try XCTUnwrap(rows.first))
        _ = try await complete.perform()
        _ = try await complete.perform()
        let checked = LastWallpaperRemindersSnippetIntent.rows()
        XCTAssertEqual(checked.map(\.title), ["Zebra", "Apple"])
        let pending = try XCTUnwrap(checked.first)
        XCTAssertTrue(pending.completed)
        XCTAssertTrue(try ReminderStore.shared.reminder(id: pending.id).isCompleted)

        let undo = SetWallpaperSnippetCompletionIntent(row: pending)
        _ = try await undo.perform()
        XCTAssertFalse(try ReminderStore.shared.reminder(id: pending.id).isCompleted)
        XCTAssertEqual(LastWallpaperRemindersSnippetIntent.rows().map(\.completed), [false, false])

        _ = try await complete.perform()
        _ = try await undo.perform()
        XCTAssertTrue(try ReminderStore.shared.reminder(id: pending.id).isCompleted)
        let current = try XCTUnwrap(LastWallpaperRemindersSnippetIntent.rows().first)
        let lateUndo = SetWallpaperSnippetCompletionIntent(row: current)
        let saved = try XCTUnwrap(ReminderWallpaper.lastGeneratedReminders.first?.completion)
        try ReminderWallpaper.recordCompletion(.init(token: saved.token, undo: saved.undo, expires: .distantPast),
                                               for: pending.id, generationID: nil)
        XCTAssertEqual(LastWallpaperRemindersSnippetIntent.rows().map(\.title), ["Apple"])
        _ = try await lateUndo.perform()
        XCTAssertTrue(try ReminderStore.shared.reminder(id: pending.id).isCompleted)
    }

    func testWallpaperSelectionIncludesOnlyDrawnRowsAndCompletesChosenReminders() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let previousSettings = ReminderWallpaperSettings.load()
        let defaults = UserDefaults.standard
        let snapshotKey = "reminders.lastGeneratedWallpaperReminders"
        let previousSnapshot = defaults.data(forKey: snapshotKey)
        defer {
            try? ReminderWallpaperSettings.save(previousSettings)
            defaults.set(previousSnapshot, forKey: snapshotKey)
            fixture.remove(list)
        }

        defaults.removeObject(forKey: snapshotKey)
        let get = GetLastWallpaperRemindersIntent()
        let before = try await get.perform()
        XCTAssertEqual(before.value?.count, 0)

        var settings = ReminderWallpaperSettings()
        settings.listID = list.calendarIdentifier
        settings.order = .title
        settings.rowLimit = ReminderWallpaperSettings.rowRange.upperBound
        settings.textSize = .extraLarge
        settings.metadata = [.notes]
        try ReminderWallpaperSettings.save(settings)
        let reminders = try (1...53).map { index in
            try fixture.add(String(format: "Reminder %02d", index), to: list, notes: "Notes")
        }

        _ = try await GenerateReminderWallpaperIntent().perform()
        let result = try await get.perform()
        let shown = try XCTUnwrap(result.value)
        XCTAssertGreaterThan(shown.count, 2)
        XCTAssertLessThan(shown.count, settings.rowLimit)
        XCTAssertEqual(shown.map(\.identifier), reminders.prefix(shown.count).map(\.calendarItemIdentifier))
        XCTAssertEqual(shown.map(\.title), reminders.prefix(shown.count).map { $0.title ?? "" })
        let snippet = LastWallpaperRemindersSnippetIntent.rows()
        XCTAssertEqual(snippet.map(\.id), reminders.prefix(50).map(\.calendarItemIdentifier))

        let overflow = try XCTUnwrap(snippet.last)
        _ = try await SetWallpaperSnippetCompletionIntent(row: overflow).perform()
        let checkedOverflow = try XCTUnwrap(LastWallpaperRemindersSnippetIntent.rows().last)
        XCTAssertTrue(checkedOverflow.completed)
        _ = try await SetWallpaperSnippetCompletionIntent(row: checkedOverflow).perform()

        let complete = CompleteWallpaperRemindersIntent()
        complete.reminders = []
        _ = try await complete.perform()
        let store = ReminderStore.shared
        XCTAssertFalse(try store.reminder(id: shown[0].id).isCompleted)

        complete.reminders = [shown[0]]
        complete.identifiers = [shown[2].identifier, shown[0].identifier, "missing-id"]
        _ = try await complete.perform()
        for (index, reminder) in reminders.enumerated() {
            XCTAssertEqual(try store.reminder(id: reminder.calendarItemIdentifier).isCompleted, [0, 2].contains(index))
        }
        let unchangedSnapshot = try await get.perform()
        XCTAssertEqual(unchangedSnapshot.value?.map(\.id), shown.map(\.id))

        settings.listID = UUID().uuidString
        try ReminderWallpaperSettings.save(settings)
        do {
            _ = try await GenerateReminderWallpaperIntent().perform()
            XCTFail("Expected generation to fail for a missing list.")
        } catch ReminderProblem.missingList {}
        let afterFailure = try await get.perform()
        XCTAssertEqual(afterFailure.value?.map(\.id), shown.map(\.id))

        let emptyList = try fixture.makeList()
        defer { fixture.remove(emptyList) }
        settings.listID = emptyList.calendarIdentifier
        try ReminderWallpaperSettings.save(settings)
        _ = try await GenerateReminderWallpaperIntent().perform()
        let emptySnapshot = try await get.perform()
        XCTAssertEqual(emptySnapshot.value?.count, 0)
        XCTAssertTrue(LastWallpaperRemindersSnippetIntent.rows().isEmpty)
    }

    func testNoteIntentsReturnNativeSizePNGsAndRejectInvalidInput() async throws {
        let previousSettings = ReminderWallpaperSettings.load()
        defer { try? ReminderWallpaperSettings.save(previousSettings) }
        try ReminderWallpaperSettings.save(.init())

        let text = GenerateTextWallpaperIntent()
        text.text = "Pick up keys\nBring notebook"
        let textResult = try await text.perform()
        let textFile = try XCTUnwrap(textResult.value)
        try assertWallpaperFile(textFile)
        XCTAssertEqual(textFile.data, try ReminderWallpaper.make(.text(text.text)))

        let image = GenerateImageWallpaperIntent()
        let drawing = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).pngData { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 25, y: 12, width: 46, height: 18))
        }
        image.image = IntentFile(data: drawing, filename: "Note.png", type: .png)
        let imageResult = try await image.perform()
        let imageFile = try XCTUnwrap(imageResult.value)
        try assertWallpaperFile(imageFile)
        let cropped = try WallpaperNoteImage.load(fileURL: nil) { drawing }
        XCTAssertEqual(imageFile.data, try ReminderWallpaper.make(.image(cropped)))
        XCTAssertNotEqual(imageFile.data, textFile.data)

        text.text = " \n\t"
        do {
            _ = try await text.perform()
            XCTFail("Empty text should not produce a wallpaper.")
        } catch ReminderProblem.emptyText {}
        image.image = IntentFile(data: Data([1, 2, 3]), filename: "Note.png", type: .png)
        do {
            _ = try await image.perform()
            XCTFail("Invalid image data should not produce a wallpaper.")
        } catch ReminderProblem.invalidNoteImage {}
    }

    func testConfiguredWallpaperExportsSavedNoteAndCanvasReturnsSquarePNG() async throws {
        let previous = ReminderWallpaperSettings.load()
        defer { try? ReminderWallpaperSettings.save(previous) }
        var settings = ReminderWallpaperSettings()
        settings.contentMode = .note
        settings.noteText = "Meet at the picnic table"
        settings.noteAlignment = .center
        settings.noteFrame = .init(border: true, fill: true, rounded: true)
        try ReminderWallpaperSettings.save(settings)
        let configured = try await GenerateConfiguredWallpaperIntent().perform()
        let file = try XCTUnwrap(configured.value)
        try assertWallpaperFile(file)
        XCTAssertEqual(file.data, try ReminderWallpaper.make(.text("Meet at the picnic table"), settings: settings))

        let canvas = CreateScribbleCanvasIntent()
        canvas.color = "#194B7C"
        let result = try await canvas.perform()
        let png = try XCTUnwrap(result.value)
        XCTAssertEqual(png.type, .png)
        let size = try XCTUnwrap(UIImage(data: png.data)?.size)
        XCTAssertEqual(size.width, size.height)
        canvas.color = "pink"
        do {
            _ = try await canvas.perform()
            XCTFail("Expected an invalid hex color error.")
        } catch ReminderProblem.invalidCanvasColor {}
    }

    private func assertWallpaperFile(_ file: IntentFile, filePath: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(file.type, .png, file: filePath, line: line)
        let image = try XCTUnwrap(UIImage(data: file.data), file: filePath, line: line)
        XCTAssertEqual(image.size, ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen),
                       file: filePath, line: line)
    }
}
