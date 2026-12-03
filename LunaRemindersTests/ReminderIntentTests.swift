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

    func testWallpaperIntentReturnsNativeSizedPNGFromDefaultOrNamedList() async throws {
        try requireSimulatorAccess()
        let previousDefault = store.hasCustomDefault ? store.defaultList?.calendarIdentifier : nil
        let previousOrder = store.reminderOrder
        let inbox = try testList()
        let errands = try testList()
        defer {
            try? store.deleteList(errands.calendarIdentifier, knownReminderIDs: [])
            try? store.deleteList(inbox.calendarIdentifier, knownReminderIDs: [])
            store.setDefaultList(previousDefault)
            store.reminderOrder = previousOrder
        }
        store.setDefaultList(inbox.calendarIdentifier)
        store.reminderOrder = .priority
        try store.save(ReminderDraft(title: "Read library book", listID: inbox.calendarIdentifier))
        try store.save(ReminderDraft(title: "Water plants", listID: inbox.calendarIdentifier, priority: 1))
        let completed = try store.save(ReminderDraft(title: "Return keys", listID: inbox.calendarIdentifier))
        try store.toggleCompletion(completed.calendarItemIdentifier)
        try store.save(ReminderDraft(title: "Buy a new notebook", listID: errands.calendarIdentifier))

        let screen = ReminderWallpaper.deviceScreen.nativeBounds.size
        let size = CGSize(width: min(screen.width, screen.height), height: max(screen.width, screen.height))
        let implicit = try await GenerateReminderWallpaperIntent().perform()
        let implicitFile = try XCTUnwrap(implicit.value)
        let expectedDefault = try ReminderWallpaper.render(listName: inbox.title, titles: ["Water plants", "Read library book"], pixels: size)
        XCTAssertEqual(implicitFile.type, .png)
        XCTAssertEqual(implicitFile.data, expectedDefault)

        let named = GenerateReminderWallpaperIntent()
        named.listName = " " + errands.title.uppercased() + " "
        let explicit = try await named.perform()
        let explicitFile = try XCTUnwrap(explicit.value)
        let expectedNamed = try ReminderWallpaper.render(listName: errands.title, titles: ["Buy a new notebook"], pixels: size)
        XCTAssertEqual(explicitFile.data, expectedNamed)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(explicitFile.data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(CGSize(width: image.width, height: image.height), size)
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
