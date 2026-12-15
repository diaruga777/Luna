import AppIntents
import EventKit
import SwiftUI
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

    func testImportRemindersCreatesThenAppendsWithTextOrList() async throws {
        _ = try SimulatorReminderFixture()
        let store = ReminderStore.shared
        let intent = ImportLunaRemindersIntent()
        intent.text = "One, , Two"
        intent.notify = false
        let result = try await intent.perform()
        let destination = try XCTUnwrap(result.value)
        defer { try? store.deleteList(destination.id, knownReminderIDs: []) }
        XCTAssertFalse(destination.name.isEmpty)

        intent.list = destination
        intent.name = "Ignored"
        intent.text = "Three, four || Five"
        intent.separator = "||"
        let appended = try await intent.perform()
        XCTAssertEqual(appended.value?.id, destination.id)
        XCTAssertEqual(appended.value?.name, destination.name)

        intent.source = .list
        intent.titles = ["Six, seven", " ", "Eight || Nine"]
        let fromList = try await intent.perform()
        XCTAssertEqual(fromList.value?.id, destination.id)
        let reminders = try await store.reminders(in: store.list(id: destination.id))
        XCTAssertEqual(reminders.compactMap(\.title).sorted(),
                       ["One", "Two", "Three, four", "Five", "Six, seven", "Eight || Nine"].sorted())
    }

    func testImportRemindersRejectsEmptyInputBeforeCreatingList() async throws {
        _ = try SimulatorReminderFixture()
        let intent = ImportLunaRemindersIntent()
        intent.name = UUID().uuidString
        intent.text = " , , "
        do {
            _ = try await intent.perform()
            XCTFail("Expected empty input to fail")
        } catch ReminderImport.Problem.empty {}
        XCTAssertFalse(ReminderStore.shared.lists.contains { $0.title == intent.name })
        intent.text = "One"
        let result = try await intent.perform()
        let destination = try XCTUnwrap(result.value)
        defer { try? ReminderStore.shared.deleteList(destination.id, knownReminderIDs: []) }
        XCTAssertEqual(destination.name, intent.name)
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

    func testReminderWallpaperUsesSavedSettingsAndDefaultList() async throws {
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
        let implicit = try await GenerateConfiguredWallpaperIntent().perform()
        let implicitFile = try XCTUnwrap(implicit.value)
        let titles = ["Water plants", "Read library book"].map { ReminderWallpaper.Row(title: $0) }
        let expectedDefault = try ReminderWallpaper.png(.reminders("Reminders", titles, total: 2),
                                                        pixels: size, settings: .init())
        XCTAssertEqual(implicitFile.type, .png)
        XCTAssertEqual(implicitFile.data, expectedDefault)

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

        let configured = try await GenerateConfiguredWallpaperIntent().perform()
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

        let before = try await GenerateConfiguredWallpaperIntent().perform()
        let changed = expectation(forNotification: .EKEventStoreChanged, object: nil)
        let reminder = try fixture.add("Written outside Luna", to: list)
        await fulfillment(of: [changed], timeout: 5)
        let read = try await ReminderWallpaper.load(listID: settings.listID, from: store)
        XCTAssertEqual(read.reminders.map(\.title), ["Written outside Luna"])
        let after = try await GenerateConfiguredWallpaperIntent().perform()
        XCTAssertNotEqual(before.value?.data, after.value?.data)

        let completed = expectation(forNotification: .EKEventStoreChanged, object: nil)
        reminder.isCompleted = true
        try fixture.save(reminder)
        await fulfillment(of: [completed], timeout: 5)
        let final = try await GenerateConfiguredWallpaperIntent().perform()
        XCTAssertEqual(before.value?.data, final.value?.data)
    }

    func testQuickReminderHeightFitsRowsAndReservesAddNew() {
        func height(_ count: Int, showAddNew: Bool, limit: CGFloat = 400) -> CGFloat {
            let rows = (0..<count).map {
                QuickRemindersSnippet.Row(id: String($0), title: "Milk", canComplete: true)
            }
            let view = QuickRemindersSnippet(rows: rows, sessionID: "test", showAddNew: showAddNew)
            return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 340, height: limit)).height
        }
        let single = height(1, showAddNew: false)
        XCTAssertLessThan(single, 120)
        XCTAssertEqual(height(1, showAddNew: true), single + 56, accuracy: 1)
        XCTAssertEqual(height(2, showAddNew: true), single * 2 + 56, accuracy: 1)
        let longWithAdd = height(20, showAddNew: true, limit: 260)
        XCTAssertGreaterThan(longWithAdd, single + 56)
        XCTAssertLessThan(longWithAdd, single * 20 + 56)
        let longWithoutAdd = height(20, showAddNew: false, limit: 260)
        XCTAssertGreaterThan(longWithoutAdd, single)
        XCTAssertLessThan(longWithoutAdd, single * 20)
    }

    func testQuickShowReadsSelectedListAndKeepsCompletedRowInPlaceDuringUndo() async throws {
        let fixture = try SimulatorReminderFixture()
        let list = try fixture.makeList()
        let other = try fixture.makeList()
        let defaults = UserDefaults.standard
        let previousDefault = defaults.string(forKey: "reminders.defaultListID")
        let previousOrder = defaults.string(forKey: "reminders.order")
        defer {
            defaults.set(previousDefault, forKey: "reminders.defaultListID")
            defaults.set(previousOrder, forKey: "reminders.order")
            fixture.remove(list)
            fixture.remove(other)
        }
        defaults.set(list.calendarIdentifier, forKey: "reminders.defaultListID")
        defaults.set(ReminderOrder.title.rawValue, forKey: "reminders.order")
        let first = try fixture.add("Apple", to: list)
        try fixture.add("Zebra", to: list)
        try fixture.add("Elsewhere", to: other)

        let show = ShowLastWallpaperRemindersIntent()
        let session = try await show.makeSession()
        XCTAssertTrue(session.showAddNew)
        XCTAssertEqual(session.rows.map(\.title), ["Apple", "Zebra"])
        let complete = SetQuickReminderCompletionIntent(row: try XCTUnwrap(session.rows.first), sessionID: session.id)
        let result = try await session.present {
            _ = try await complete.perform()
            _ = try await complete.perform()
            XCTAssertEqual(session.rows.map(\.title), ["Apple", "Zebra"])
            let pending = try XCTUnwrap(session.rows.first)
            XCTAssertTrue(pending.completed)
            let store = ReminderStore.shared
            XCTAssertTrue(try store.reminder(id: first.calendarItemIdentifier).isCompleted)

            let undo = SetQuickReminderCompletionIntent(row: pending, sessionID: session.id)
            _ = try await undo.perform()
            XCTAssertFalse(try store.reminder(id: pending.id).isCompleted)
            _ = try await complete.perform()
            _ = try await undo.perform()
            XCTAssertTrue(try store.reminder(id: pending.id).isCompleted)
            try await Task.sleep(for: .seconds(5))
            XCTAssertTrue(session.rows[0].completed)
            _ = try await AddNewQuickReminderIntent(sessionID: session.id).perform()
            return .done
        }
        XCTAssertEqual(result, .addNew)
        XCTAssertNil(QuickReminderSession.active[session.id])
        let reopened = try await show.makeSession()
        XCTAssertEqual(reopened.rows.map(\.title), ["Zebra"])

        show.list = ReminderListEntity(other)
        show.showAddNew = false
        let selected = try await show.makeSession()
        XCTAssertEqual(selected.rows.map(\.title), ["Elsewhere"])
        let done = try await selected.present {
            _ = try await AddNewQuickReminderIntent(sessionID: selected.id).perform()
            let snippet = QuickRemindersSnippetIntent()
            snippet.sessionID = selected.id
            let response = try await snippet.perform()
            return try XCTUnwrap(response.value)
        }
        XCTAssertEqual(done, .done)
        XCTAssertNil(QuickReminderSession.active[selected.id])
    }

    func testNoteIntentsReturnNativeSizePNGsAndRejectInvalidInput() async throws {
        let previousSettings = ReminderWallpaperSettings.load()
        defer { try? ReminderWallpaperSettings.save(previousSettings) }
        try ReminderWallpaperSettings.save(.init())

        let text = GenerateConfiguredWallpaperIntent()
        text.wallpaperType = .note
        text.text = "Pick up keys\nBring notebook"
        let textResult = try await text.perform()
        let textFile = try XCTUnwrap(textResult.value)
        try assertWallpaperFile(textFile)
        XCTAssertEqual(textFile.data, try ReminderWallpaper.make(.text(try XCTUnwrap(text.text))))

        let image = GenerateConfiguredWallpaperIntent()
        image.wallpaperType = .scribble
        let drawing = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).pngData { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 25, y: 12, width: 46, height: 18))
        }
        image.image = IntentFile(data: drawing, filename: "Note.png", type: .png)
        let imageResult = try await image.perform()
        let imageFile = try XCTUnwrap(imageResult.value)
        try assertWallpaperFile(imageFile)
        let source = try WallpaperNoteImage.loadSource(fileURL: nil) { drawing }
        XCTAssertEqual(imageFile.data, try ReminderWallpaper.make(.scribble(WallpaperScribble(source))))

        image.wallpaperType = .note
        image.noteKind = .scribble
        let groupedScribble = try await image.perform()
        XCTAssertEqual(groupedScribble.value?.data, imageFile.data)
        let scribbleFile = ReminderWallpaperPhoto.folder.appending(path: "Scribble.png")
        let previous = try? Data(contentsOf: scribbleFile)
        defer {
            if let previous { try? WallpaperScribble.save(previous) }
            else { try? FileManager.default.removeItem(at: scribbleFile) }
        }
        try WallpaperScribble.save(drawing)
        image.image = nil
        let savedScribble = try await image.perform()
        XCTAssertEqual(savedScribble.value?.data, imageFile.data)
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
        settings.contentMode = .calendar
        settings.noteText = "Meet at the picnic table"
        settings.noteAlignment = .center
        settings.noteFrame = .init(borderColor: .init(.green), fillColor: .init(.purple))
        try ReminderWallpaperSettings.save(settings)
        let action = GenerateConfiguredWallpaperIntent()
        action.wallpaperType = .note
        let configured = try await action.perform()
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
