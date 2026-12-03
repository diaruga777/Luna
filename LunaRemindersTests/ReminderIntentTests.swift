import AppIntents
import EventKit
import ImageIO
import MapKit
import UIKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderIntentTests: XCTestCase {
    private let store = ReminderStore.shared

    func testCreateReminderUsesDefaultListAndSupportsExplicitListWithTriggers() async throws {
        try requireSimulatorAccess()
        let previousDefault = store.hasCustomDefault ? store.defaultList?.calendarIdentifier : nil
        let inbox = try testList()
        let errands = try testList()
        defer {
            try? store.deleteList(errands.calendarIdentifier, knownReminderIDs: [])
            try? store.deleteList(inbox.calendarIdentifier, knownReminderIDs: [])
            store.setDefaultList(previousDefault)
        }
        store.setDefaultList(inbox.calendarIdentifier)

        let quick = CreateLunaReminderIntent()
        quick.text = "  Check mail "
        _ = try await quick.perform()
        let mail = try await store.reminders(in: inbox)
        XCTAssertEqual(mail.map(\.title), ["Check mail"])
        XCTAssertNil(mail.first?.dueDateComponents)
        XCTAssertFalse(mail.first?.hasAlarms ?? true)

        let alert = CreateLunaReminderIntent()
        alert.text = "Pick up a parcel"
        alert.list = ReminderListEntity(id: errands.calendarIdentifier, name: errands.title, account: errands.source.title)
        let date = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + 86_400)
        let coordinate = CLLocationCoordinate2D(latitude: -33.867, longitude: 151.209)
        alert.alertTime = date
        alert.location = MKPlacemark(coordinate: coordinate)
        alert.locationTrigger = .leaving
        alert.radius = 300
        _ = try await alert.perform()

        let results = try await store.reminders(in: errands)
        let saved = try XCTUnwrap(results.first)
        XCTAssertEqual(saved.title, "Pick up a parcel")
        XCTAssertEqual(ReminderDue(saved.dueDateComponents)?.date, date)
        XCTAssertEqual(saved.alarms?.first(where: { $0.structuredLocation == nil })?.absoluteDate, date)
        let placeAlert = try XCTUnwrap(saved.alarms?.first(where: { $0.structuredLocation != nil }))
        let place = try XCTUnwrap(placeAlert.structuredLocation)
        XCTAssertEqual(placeAlert.proximity, .leave)
        XCTAssertEqual(place.radius, 300)
        let point = try XCTUnwrap(place.geoLocation?.coordinate)
        XCTAssertEqual(point.latitude, coordinate.latitude, accuracy: 0.0001)
        XCTAssertEqual(point.longitude, coordinate.longitude, accuracy: 0.0001)
    }

    func testCreateReminderWithOnlyAnArrivalTrigger() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        let action = CreateLunaReminderIntent()
        action.text = "Get a coffee"
        action.list = ReminderListEntity(id: list.calendarIdentifier, name: list.title, account: list.source.title)
        action.location = MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: -33.867, longitude: 151.209))
        _ = try await action.perform()

        let items = try await store.reminders(in: list)
        let saved = try XCTUnwrap(items.first)
        XCTAssertNil(saved.dueDateComponents)
        XCTAssertEqual(saved.alarms?.count, 1)
        let alarm = try XCTUnwrap(saved.alarms?.first)
        XCTAssertEqual(alarm.proximity, .enter)
        XCTAssertNil(alarm.absoluteDate)
        let place = try XCTUnwrap(alarm.structuredLocation)
        XCTAssertEqual(place.radius, 200)
    }

    func testWallpaperIntentUsesSavedSettingsAndSupportsLegacyListNames() async throws {
        try requireSimulatorAccess()
        let previousDefault = store.hasCustomDefault ? store.defaultList?.calendarIdentifier : nil
        let previousOrder = store.reminderOrder
        let previousSettings = ReminderWallpaperSettings.load()
        let inbox = try testList()
        let errands = try testList()
        defer {
            try? store.deleteList(errands.calendarIdentifier, knownReminderIDs: [])
            try? store.deleteList(inbox.calendarIdentifier, knownReminderIDs: [])
            try? ReminderWallpaperSettings.save(previousSettings)
            store.setDefaultList(previousDefault)
            store.reminderOrder = previousOrder
        }
        try ReminderWallpaperSettings.save(nil)
        store.setDefaultList(inbox.calendarIdentifier)
        store.reminderOrder = .priority
        try store.save(ReminderDraft(title: "Read library book", listID: inbox.calendarIdentifier))
        try store.save(ReminderDraft(title: "Water plants", listID: inbox.calendarIdentifier, priority: 1))
        let completed = try store.save(ReminderDraft(title: "Return keys", listID: inbox.calendarIdentifier))
        try store.toggleCompletion(completed.calendarItemIdentifier)

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let due = ReminderDue(date: date, includesTime: true)
        try store.save(ReminderDraft(title: "Buy a notebook", notes: "For the trip", listID: errands.calendarIdentifier,
                                    due: due, earlyAlert: .minutesBefore(15)))
        try store.save(ReminderDraft(title: "Apple from the market", listID: errands.calendarIdentifier, priority: 1))

        let size = ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen)
        let implicit = try await GenerateReminderWallpaperIntent().perform()
        let implicitFile = try XCTUnwrap(implicit.value)
        let titles = ["Water plants", "Read library book"].map { ReminderWallpaper.Row(title: $0) }
        let expectedDefault = try ReminderWallpaper.png(listName: inbox.title, rows: titles, total: 2,
                                                        pixels: size, settings: ReminderWallpaperSettings())
        XCTAssertEqual(implicitFile.type, .png)
        XCTAssertEqual(implicitFile.data, expectedDefault)

        let action = GenerateReminderWallpaperIntent()
        action.listName = " " + errands.title.uppercased() + " "
        let legacy = try await action.perform()
        let legacyFile = try XCTUnwrap(legacy.value)
        let legacyRows = ["Apple from the market", "Buy a notebook"].map { ReminderWallpaper.Row(title: $0) }
        let expectedLegacy = try ReminderWallpaper.png(listName: errands.title, rows: legacyRows, total: 2,
                                                       pixels: size, settings: ReminderWallpaperSettings())
        XCTAssertEqual(legacyFile.data, expectedLegacy)

        var settings = ReminderWallpaperSettings()
        settings.listID = errands.calendarIdentifier
        settings.order = .due
        settings.rowLimit = 1
        settings.metadata = [.dueDate, .alerts, .notes]
        settings.typeface = .rounded
        settings.rowStyle = .plain
        settings.background = .solid
        settings.firstColor = .init(.purple)
        try ReminderWallpaperSettings.save(settings)

        action.listName = inbox.title
        let configured = try await action.perform()
        let file = try XCTUnwrap(configured.value)
        let alertDates = [date.addingTimeInterval(-900), date]
            .map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: " · ")
        let notebook = ReminderWallpaper.Row(title: "Buy a notebook",
                                            metadata: ["Due: \(due.label)", "Alerts: \(alertDates)", "For the trip"])
        let rows = [notebook, ReminderWallpaper.Row(title: "Apple from the market")]
        let expected = try ReminderWallpaper.png(listName: errands.title, rows: rows, total: 2,
                                                 pixels: size, settings: settings)
        XCTAssertEqual(file.data, expected)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(file.data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(CGSize(width: image.width, height: image.height), size)
    }

    func testWallpaperCropScalesWithOutputAndClampsPanning() {
        let image = CGSize(width: 1000, height: 600)
        let preview = CGRect(x: 0, y: 0, width: 180, height: 390)
        let output = CGRect(x: 0, y: 0, width: 1080, height: 2340)
        var crop = ReminderWallpaperSettings.Crop()
        crop.zoom = 2
        crop.pan(by: CGPoint(x: 4000, y: -4000), image: image, in: preview)
        XCTAssertEqual(crop.x, 0)
        XCTAssertEqual(crop.y, 1)
        let rect = crop.imageRect(for: image, in: preview)
        XCTAssertTrue(rect.contains(preview))
        XCTAssertEqual(crop.imageRect(for: image, in: output), rect.applying(CGAffineTransform(scaleX: 6, y: 6)))
    }

    func testRepeatAndDateOnlySurviveEditingWithoutDroppingAlarm() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        let date = Calendar.current.startOfDay(for: .now.addingTimeInterval(172_800))
        let draft = ReminderDraft(title: "Send update", listID: list.calendarIdentifier,
                                  due: ReminderDue(date: date, includesTime: false), repeatChoice: .weekly)
        let original = try store.save(draft)
        let id = original.calendarItemIdentifier
        let copy = try store.reminder(id: id)
        XCTAssertEqual(copy.recurrenceRules?.first?.frequency, .weekly)
        XCTAssertNil(copy.dueDateComponents?.hour)

        let timed = date.addingTimeInterval(32_400)
        var updated = draft
        updated.due = ReminderDue(date: timed, includesTime: true)
        updated.repeatChoice = nil
        try store.save(updated, editing: id)
        let saved = try store.reminder(id: id)
        XCTAssertEqual(ReminderDue(saved.dueDateComponents)?.date, timed)
        XCTAssertEqual(saved.recurrenceRules?.first?.frequency, .weekly)
        XCTAssertTrue(saved.hasAlarms)
        XCTAssertEqual(saved.alarms?.first?.relativeOffset, 0)
    }

    func testEarlyAlertRetainsItsLeadTimeAndLocationWhenRescheduled() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }

        let date = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + 86_400)
        let action = CreateLunaReminderIntent()
        action.text = "Meet the delivery"
        action.list = ReminderListEntity(id: list.calendarIdentifier, name: list.title, account: list.source.title)
        action.alertTime = date
        action.repeatFrequency = .weekly
        action.earlyAlertMinutes = 15
        action.location = MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: -33.867, longitude: 151.209))
        _ = try await action.perform()

        let matches = try await store.reminders(in: list)
        let recurring = try XCTUnwrap(matches.first)
        let id = recurring.calendarItemIdentifier
        XCTAssertEqual(ReminderEarlyAlert(reminder: recurring), .minutesBefore(15))
        XCTAssertEqual(Set(recurring.alarms?.filter { $0.structuredLocation == nil }.map(\.relativeOffset) ?? []), [-900, 0])

        let newDate = date.addingTimeInterval(7200)
        var changes = ReminderDraft(title: "Meet the delivery", listID: list.calendarIdentifier,
                                    due: ReminderDue(date: newDate, includesTime: true), repeatChoice: .never)
        let updated = try store.save(changes, editing: id, updateLocation: false)
        let rescheduled = try store.reminder(id: updated.calendarItemIdentifier)
        XCTAssertFalse(rescheduled.hasRecurrenceRules)
        XCTAssertEqual(ReminderDue(rescheduled.dueDateComponents)?.date, newDate)
        XCTAssertEqual(ReminderEarlyAlert(reminder: rescheduled), .minutesBefore(15))
        XCTAssertEqual(Set(rescheduled.alarms?.filter { $0.structuredLocation == nil }.compactMap(\.absoluteDate) ?? []),
                       [newDate, newDate.addingTimeInterval(-900)])
        XCTAssertEqual(rescheduled.alarms?.first(where: { $0.structuredLocation != nil })?.proximity, .enter)

        changes.repeatChoice = nil
        changes.earlyAlert = .off
        let cleared = try store.save(changes, editing: updated.calendarItemIdentifier, updateDue: false, updateLocation: false)
        let fetched = try store.reminder(id: cleared.calendarItemIdentifier)
        XCTAssertEqual(ReminderDue(fetched.dueDateComponents)?.date, newDate)
        XCTAssertEqual(ReminderEarlyAlert(reminder: fetched), .off)
        XCTAssertEqual(fetched.alarms?.filter { $0.structuredLocation == nil }.compactMap(\.absoluteDate), [newDate])
        XCTAssertEqual(fetched.alarms?.first(where: { $0.structuredLocation != nil })?.proximity, .enter)
    }

    func testEarlyAlertNeedsADueTimeAndPositiveLead() async throws {
        let action = CreateLunaReminderIntent()
        action.text = "Prepare documents"
        action.earlyAlertMinutes = 15
        do {
            _ = try await action.perform()
            XCTFail("An early alert needs a due time")
        } catch ReminderProblem.earlyAlertNeedsTime { }

        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        action.list = ReminderListEntity(id: list.calendarIdentifier, name: list.title, account: list.source.title)
        action.alertTime = Date.now.addingTimeInterval(3600)
        action.earlyAlertMinutes = 0
        do {
            _ = try await action.perform()
            XCTFail("An early alert must have a positive lead time")
        } catch ReminderProblem.invalidEarlyAlert { }
        let matches = try await store.reminders(in: list)
        XCTAssertTrue(matches.isEmpty)
    }

    func testShortcutsSaveWeekdaysAndBiweeklyRecurrence() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        let action = CreateLunaReminderIntent()
        action.text = "Workday reminder"
        action.list = ReminderListEntity(id: list.calendarIdentifier, name: list.title, account: list.source.title)
        action.alertTime = Date.now.addingTimeInterval(86_400)
        action.repeatFrequency = .weekdays
        _ = try await action.perform()

        action.text = "Fortnightly reminder"
        action.repeatFrequency = .biweekly
        _ = try await action.perform()
        let reminders = try await store.reminders(in: list)
        let weekdays = try XCTUnwrap(reminders.first { $0.title == "Workday reminder" })
        let biweekly = try XCTUnwrap(reminders.first { $0.title == "Fortnightly reminder" })
        XCTAssertEqual(ReminderRepeat(rules: weekdays.recurrenceRules), .weekdays)
        XCTAssertEqual(ReminderRepeat(rules: biweekly.recurrenceRules), .biweekly)
        XCTAssertEqual(biweekly.recurrenceRules?.first?.interval, 2)
    }

    func testCustomWeeklyAndMonthlyRulesRoundTrip() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        let date = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + 86_400)
        let due = ReminderDue(date: date, includesTime: true)
        let everyOtherWeek = ReminderRepeatPattern(frequency: .weekly, interval: 2, weekdays: [.tuesday, .thursday],
                                                   limit: .date(date.addingTimeInterval(90 * 86_400)))
        let twiceAMonth = ReminderRepeatPattern(frequency: .monthly, monthDays: [15, -1], limit: .occurrences(8))
        for pattern in [everyOtherWeek, twiceAMonth] {
            let repeatChoice = ReminderRepeat.pattern(pattern)
            let saved = try store.save(ReminderDraft(title: "Custom schedule", listID: list.calendarIdentifier, due: due,
                                                      repeatChoice: repeatChoice, earlyAlert: .minutesBefore(15)))
            let fetched = try store.reminder(id: saved.calendarItemIdentifier)
            XCTAssertEqual(ReminderRepeat(rules: fetched.recurrenceRules), repeatChoice)
            XCTAssertEqual(ReminderEarlyAlert(reminder: fetched), .minutesBefore(15))
        }
    }

    func testImportedOrdinalRecurrenceSurvivesTitleEdits() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }
        let eventStore = EKEventStore()
        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = try XCTUnwrap(eventStore.calendar(withIdentifier: list.calendarIdentifier))
        reminder.title = "Second Tuesday"
        let due = ReminderDue(date: Date.now.addingTimeInterval(86_400), includesTime: true)
        reminder.dueDateComponents = due.components
        let secondTuesday = EKRecurrenceDayOfWeek(.tuesday, weekNumber: 2)
        reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, daysOfTheWeek: [secondTuesday],
                                                   daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil,
                                                   daysOfTheYear: nil, setPositions: nil, end: nil))
        try eventStore.save(reminder, commit: true)

        let id = reminder.calendarItemIdentifier
        let imported = try store.reminder(id: id)
        XCTAssertEqual(ReminderRepeat(rules: imported.recurrenceRules), .existing)
        let edited = try store.save(ReminderDraft(title: "Team check-in", listID: list.calendarIdentifier), editing: id,
                                    updateDue: false, updateLocation: false)
        let fetched = try store.reminder(id: edited.calendarItemIdentifier)
        XCTAssertEqual(fetched.title, "Team check-in")
        XCTAssertEqual(fetched.recurrenceRules?.first?.daysOfTheWeek?.first?.dayOfTheWeek, .tuesday)
        XCTAssertEqual(fetched.recurrenceRules?.first?.daysOfTheWeek?.first?.weekNumber, 2)
    }

    func testCompletingFridaySchedulesMonday() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }

        let calendar = Calendar.current
        let friday = try XCTUnwrap(calendar.nextDate(after: .now, matching: DateComponents(hour: 9, minute: 0, second: 0, weekday: 6),
                                                     matchingPolicy: .nextTime))
        let monday = try XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: friday))
        let reminder = try store.save(ReminderDraft(title: "Weekday reminder", listID: list.calendarIdentifier,
                                                    due: ReminderDue(date: friday, includesTime: true), repeatChoice: .weekdays))
        try store.toggleCompletion(reminder.calendarItemIdentifier)

        let matches = try await store.reminders(in: list)
        let next = try XCTUnwrap(matches.first { !$0.isCompleted })
        XCTAssertEqual(ReminderDue(next.dueDateComponents)?.date, monday)
    }

    func testRepeatCountStopsAfterLastOccurrence() async throws {
        try requireSimulatorAccess()
        let list = try testList()
        defer { try? store.deleteList(list.calendarIdentifier, knownReminderIDs: []) }

        let date = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + 86_400)
        let pattern = ReminderRepeatPattern(frequency: .daily, limit: .occurrences(2))
        let first = try store.save(ReminderDraft(title: "Two occurrences", listID: list.calendarIdentifier,
                                                 due: ReminderDue(date: date, includesTime: true), repeatChoice: .pattern(pattern)))
        try store.toggleCompletion(first.calendarItemIdentifier)
        let afterFirst = try await store.reminders(in: list)
        let second = try XCTUnwrap(afterFirst.first { !$0.isCompleted })
        XCTAssertEqual(second.recurrenceRules?.first?.recurrenceEnd?.occurrenceCount, 1)

        try store.toggleCompletion(second.calendarItemIdentifier)
        let afterSecond = try await store.reminders(in: list)
        XCTAssertEqual(afterSecond.filter(\.isCompleted).count, 2)
        XCTAssertFalse(afterSecond.contains { !$0.isCompleted })
    }

    private func requireSimulatorAccess() throws {
        #if targetEnvironment(simulator)
        XCTAssertEqual(ReminderStore.authorization, .fullAccess, "Grant Reminders permission to the app on the test simulator.")
        guard ReminderStore.authorization == .fullAccess else { throw ReminderProblem.permission }
        #else
        throw XCTSkip("Run the integration tests against an isolated simulator.")
        #endif
    }

    private func testList() throws -> EKCalendar {
        try store.saveList(name: "Luna QA " + UUID().uuidString, color: RemindersStyle.deepTeal.cgColor)
    }
}
