import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderOrderTests: XCTestCase {
    func testMovesRespectRanksAndReachWallpaperAndQuickReminders() async throws {
        let fixture = try SimulatorReminderFixture()
        let store = ReminderStore.shared
        let list = try fixture.makeList()
        let order = ReminderOrder.automatic
        let defaults = ReminderWidgetInfo.preferences ?? .standard
        let saved = defaults.stringArray(forKey: order.positionsKey)
        let original = store.reminderOrder
        defer {
            fixture.remove(list)
            defaults.set(saved, forKey: order.positionsKey)
            store.reminderOrder = original
        }
        store.reminderOrder = order
        let urgent = try fixture.add("Urgent", to: list, due: dueComponents(.now, includesTime: false), priority: 1)
        try fixture.add("Beta", to: list)
        try fixture.add("Alpha", to: list)
        let items = try await store.incompleteReminders(in: store.list(id: list.calendarIdentifier))
        let ids = order.sorted(items).map(\.calendarItemIdentifier)
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(ids.first, urgent.calendarItemIdentifier)
        XCTAssertFalse(order.move(ids[1], to: ids[0], in: items))
        XCTAssertTrue(order.move(ids[2], to: ids[1], in: items))
        let wallpaper = ReminderWallpaper.List(heading: list.title, reminders: items)
        XCTAssertEqual(wallpaper.rows(using: .init(), order: .automatic).compactMap(\.reminderID), [ids[0], ids[2], ids[1]])
        XCTAssertEqual(wallpaper.rows(using: .init(), order: .title).map(\.title), ["Alpha", "Beta", "Urgent"])
        let rows = try await QuickRemindersSnippetIntent.rows(listID: list.calendarIdentifier)
        XCTAssertEqual(rows.map(\.id), [ids[0], ids[2], ids[1]])
        XCTAssertNil(rows[1].previousID)
        let previous = try XCTUnwrap(rows[2].previousID)
        _ = try await MoveQuickReminderUpIntent(row: rows[2], previousID: previous, notify: false).perform()
        XCTAssertEqual(wallpaper.rows(using: .init(), order: .automatic).compactMap(\.reminderID), ids)
    }

    func testExplicitSortBoundaries() {
        let events = EKEventStore()
        let a = EKReminder(eventStore: events)
        let b = EKReminder(eventStore: events)
        a.priority = 1
        a.dueDateComponents = dueComponents(.now, includesTime: false)
        XCTAssertFalse(ReminderOrder.priority.canMove(a, beside: b))
        XCTAssertFalse(ReminderOrder.due.canMove(a, beside: b))
        b.priority = 1
        XCTAssertTrue(ReminderOrder.priority.canMove(a, beside: b))
        b.dueDateComponents = a.dueDateComponents
        XCTAssertTrue(ReminderOrder.due.canMove(a, beside: b))
        b.isCompleted = true
        for order in ReminderOrder.allCases { XCTAssertFalse(order.canMove(a, beside: b)) }
    }

    func testDueDatesAndTimedAlarmsDetermineUrgency() throws {
        let eventStore = EKEventStore()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let now = try XCTUnwrap(calendar.date(byAdding: .hour, value: 12, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))

        let overdue = EKReminder(eventStore: eventStore)
        overdue.dueDateComponents = dueComponents(today.addingTimeInterval(-24 * 3600), includesTime: false)
        let dueToday = EKReminder(eventStore: eventStore)
        dueToday.dueDateComponents = dueComponents(now.addingTimeInterval(3600), includesTime: true)
        let earlyAlert = EKReminder(eventStore: eventStore)
        earlyAlert.dueDateComponents = dueComponents(now.addingTimeInterval(3 * 24 * 3600), includesTime: true)
        earlyAlert.addAlarm(EKAlarm(relativeOffset: -3 * 24 * 3600))
        let alarmOnly = EKReminder(eventStore: eventStore)
        alarmOnly.addAlarm(EKAlarm(absoluteDate: now.addingTimeInterval(-3600)))
        let dateOnly = EKReminder(eventStore: eventStore)
        dateOnly.dueDateComponents = dueComponents(tomorrow, includesTime: false)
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
        let fixture = try SimulatorReminderFixture()
        let store = ReminderStore.shared
        let list = try fixture.makeList()
        let listID = list.calendarIdentifier
        defer { fixture.remove(list) }

        let now = Date.now
        let today = dueComponents(now, includesTime: false)
        let later = dueComponents(now.addingTimeInterval(72 * 3600), includesTime: true)
        try fixture.add("A later reminder", to: list, due: later)
        try fixture.add("A due reminder", to: list, due: today)
        // Some EventKit stores persist creation dates at whole-second precision.
        try await Task.sleep(for: .milliseconds(1100))
        try fixture.add("Z unscheduled reminder", to: list)
        try fixture.add("Z due reminder", to: list, due: today)

        let reminders = try await store.incompleteReminders(in: store.list(id: listID))
        XCTAssertEqual(ReminderOrder.automatic.sorted(reminders, now: now).compactMap(\.title),
                       ["Z due reminder", "A due reminder", "Z unscheduled reminder", "A later reminder"])
        XCTAssertEqual(ReminderOrder.title.sorted(reminders).compactMap(\.title),
                       ["A due reminder", "A later reminder", "Z due reminder", "Z unscheduled reminder"])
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

    private func dueComponents(_ date: Date, includesTime: Bool) -> DateComponents {
        let units: Set<Calendar.Component> = includesTime
            ? [.year, .month, .day, .hour, .minute, .second] : [.year, .month, .day]
        return Calendar(identifier: .gregorian).dateComponents(units, from: date)
    }

}
