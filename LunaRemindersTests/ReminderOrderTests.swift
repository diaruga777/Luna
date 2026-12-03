import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderOrderTests: XCTestCase {
    func testDueDatesAndTimedAlarmsDetermineUrgency() throws {
        let eventStore = EKEventStore()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let now = try XCTUnwrap(calendar.date(byAdding: .hour, value: 12, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))

        let overdue = EKReminder(eventStore: eventStore)
        overdue.dueDateComponents = ReminderDue(date: today.addingTimeInterval(-24 * 3600), includesTime: false).components
        let dueToday = EKReminder(eventStore: eventStore)
        dueToday.dueDateComponents = ReminderDue(date: now.addingTimeInterval(3600), includesTime: true).components
        let earlyAlert = EKReminder(eventStore: eventStore)
        earlyAlert.dueDateComponents = ReminderDue(date: now.addingTimeInterval(3 * 24 * 3600), includesTime: true).components
        earlyAlert.addAlarm(EKAlarm(relativeOffset: -3 * 24 * 3600))
        let alarmOnly = EKReminder(eventStore: eventStore)
        alarmOnly.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(-3600)))
        let dateOnly = EKReminder(eventStore: eventStore)
        dateOnly.dueDateComponents = ReminderDue(date: tomorrow, includesTime: false).components
        let exactly24Hours = EKReminder(eventStore: eventStore)
        exactly24Hours.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(24 * 3600)))
        let beyond24Hours = EKReminder(eventStore: eventStore)
        beyond24Hours.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(24 * 3600 + 60)))
        let locationOnly = EKReminder(eventStore: eventStore)
        let geofence = EKAlarm()
        geofence.structuredLocation = EKStructuredLocation(title: "Station")
        geofence.proximity = .enter
        locationOnly.addAlarm(geofence)
        let completed = EKReminder(eventStore: eventStore)
        completed.dueDateComponents = dueToday.dueDateComponents
        completed.isCompleted = true

        let urgent = [overdue, dueToday, earlyAlert, alarmOnly]
        let soon = [dateOnly, exactly24Hours]
        let other = [locationOnly, beyond24Hours]
        let sorted = ReminderOrder.automatic.sorted(other + soon + urgent + [completed], now: now, calendar: calendar)
        // Compare identity so that equivalent unsaved EventKit items stay distinct.
        XCTAssertEqual(Set(sorted.prefix(4).map(ObjectIdentifier.init)), Set(urgent.map(ObjectIdentifier.init)))
        XCTAssertEqual(Set(sorted.dropFirst(4).prefix(2).map(ObjectIdentifier.init)), Set(soon.map(ObjectIdentifier.init)))
        XCTAssertEqual(Set(sorted.dropFirst(6).prefix(2).map(ObjectIdentifier.init)), Set(other.map(ObjectIdentifier.init)))
        XCTAssertTrue(sorted.last === completed)
        XCTAssertNil(ReminderOrder.firstScheduledDate(for: locationOnly))
    }

    func testCreationDateBreaksTiesWithinUrgencyAndAcrossUnscheduledAndLaterItems() async throws {
        #if targetEnvironment(simulator)
        guard ReminderStore.authorization == .fullAccess else { throw ReminderProblem.permission }
        let store = ReminderStore.shared
        let list = try store.saveList(name: "Luna sort QA " + UUID().uuidString, color: RemindersStyle.deepTeal.cgColor)
        let listID = list.calendarIdentifier
        defer { try? store.deleteList(listID, knownReminderIDs: []) }

        let now = Date.now
        let today = ReminderDue(date: now, includesTime: false)
        let later = ReminderDue(date: now.addingTimeInterval(72 * 3600), includesTime: true)
        try store.save(ReminderDraft(title: "A later reminder", listID: listID, due: later))
        try store.save(ReminderDraft(title: "A due reminder", listID: listID, due: today))
        // Some EventKit stores persist creation dates at whole-second precision.
        try await Task.sleep(for: .milliseconds(1100))
        try store.save(ReminderDraft(title: "Z unscheduled reminder", listID: listID))
        try store.save(ReminderDraft(title: "Z due reminder", listID: listID, due: today))

        let reminders = try await store.reminders(in: list)
        XCTAssertEqual(ReminderOrder.automatic.sorted(reminders, now: now).compactMap(\.title),
                       ["Z due reminder", "A due reminder", "Z unscheduled reminder", "A later reminder"])
        XCTAssertEqual(ReminderOrder.title.sorted(reminders).compactMap(\.title),
                       ["A due reminder", "A later reminder", "Z due reminder", "Z unscheduled reminder"])
        #else
        throw XCTSkip("Run the integration test against an isolated simulator.")
        #endif
    }

    func testNextRefreshIsWhenAnAlertEntersThe24HourWindow() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let now = today.addingTimeInterval(10 * 3600)
        let eventStore = EKEventStore()
        let enteringSoon = EKReminder(eventStore: eventStore)
        enteringSoon.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(25 * 3600)))
        let alreadySoon = EKReminder(eventStore: eventStore)
        alreadySoon.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(24 * 3600)))
        let completed = EKReminder(eventStore: eventStore)
        completed.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(24 * 3600 + 1800)))
        completed.isCompleted = true

        let reminders = [enteringSoon, alreadySoon, completed]
        let boundary = now.addingTimeInterval(3600)
        XCTAssertEqual(ReminderOrder.automatic.nextSoonChange(for: reminders, after: now, calendar: calendar), boundary)
        XCTAssertNil(ReminderOrder.automatic.nextSoonChange(for: reminders, after: boundary, calendar: calendar))
        XCTAssertNil(ReminderOrder.title.nextSoonChange(for: reminders, after: now, calendar: calendar))
    }

    func testFloatingDueDateUsesLocalTimeZone() throws {
        var foreign = Calendar(identifier: .gregorian)
        foreign.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT() >= 0 ? -8 * 3600 : 8 * 3600))
        var local = foreign
        local.timeZone = .current
        var components = DateComponents(year: 2027, month: 4, day: 5)
        components.calendar = foreign

        XCTAssertEqual(ReminderDue(components)?.date, local.date(from: components))
        components.hour = 9
        XCTAssertEqual(ReminderDue(components)?.date, local.date(from: components))
        components.timeZone = foreign.timeZone
        XCTAssertEqual(ReminderDue(components)?.date, foreign.date(from: components))
    }
}
