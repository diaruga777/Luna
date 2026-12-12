import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class CalendarAgendaTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func entry(_ start: Date, _ end: Date, allDay: Bool = false) -> AgendaEntry {
        AgendaEntry(id: UUID().uuidString, title: "Reading", start: start, end: end, allDay: allDay,
                    color: .systemBlue)
    }

    func testMidnightBoundariesAndDateOnlyRemindersAcrossDaylightSaving() throws {
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 4)))
        let second = calendar.advancing(first, by: 1)
        let third = calendar.advancing(second, by: 1)
        XCTAssertEqual(second.timeIntervalSince(first), 23 * 3600)
        XCTAssertEqual(calendar.weekdayOffset(first), 6)
        XCTAssertEqual(calendar.hourPosition(first.addingTimeInterval(8 * 3600), on: first), 9)
        XCTAssertEqual(calendar.hourPosition(second, on: first), 24)
        var reminder = entry(second, second, allDay: true)
        reminder.isReminder = true
        let crossing = entry(first.addingTimeInterval(-3600), second.addingTimeInterval(60))
        let holiday = entry(first, second, allDay: true)
        let days = AgendaEntry.grouped([crossing, holiday, reminder, entry(third, third)],
                                       within: .init(start: first, end: third), calendar: calendar)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[first]?.map(\.id), [crossing.id, holiday.id])
        XCTAssertEqual(days[second]?.map(\.id), [crossing.id, reminder.id])
    }

    func testOverlappingAppointmentsShareWidthOnlyUntilTheClusterEnds() throws {
        let day = calendar.startOfDay(for: .now)
        func at(_ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }
        let items = [entry(at(14), at(15)), entry(at(10), at(11)), entry(at(9), at(12)),
                     entry(at(11), at(13)), entry(day, at(14), allDay: true), entry(at(16), at(16))]
        let layouts = AgendaEntry.placements(items, day: day, calendar: calendar, minimumHours: 0.5)
        XCTAssertEqual(layouts.map(\.count), [2, 2, 2, 1, 1])
        XCTAssertEqual(layouts.map(\.lane), [0, 1, 1, 0, 0])
        XCTAssertEqual(layouts.last?.bottom, 16.5)
    }

    func testAgendaResolvesSecondOccurrenceAndUpdatesAfterChanges() async throws {
        #if targetEnvironment(simulator)
        let store = EKEventStore()
        guard CalendarWallpaperStore.authorization == .fullAccess else {
            throw XCTSkip("Requires Calendar access on an isolated simulator")
        }
        let local = try XCTUnwrap(store.sources.first { $0.sourceType == .local })
        let temporary = EKCalendar(for: .event, eventStore: store)
        temporary.source = local
        temporary.title = UUID().uuidString
        try store.saveCalendar(temporary, commit: true)
        var removed = false
        defer { if !removed { try? store.removeCalendar(temporary, commit: true) } }
        let event = EKEvent(eventStore: store)
        event.calendar = temporary
        event.title = UUID().uuidString
        event.location = "Café on Main"
        let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(36000)
        event.startDate = start
        event.endDate = start.addingTimeInterval(3600)
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1,
                                                  end: EKRecurrenceEnd(occurrenceCount: 2)))
        try store.save(event, span: .thisEvent, commit: true)
        let agenda = CalendarAgenda()
        let loaded = expectation(description: "Agenda fetched")
        agenda.onChange = { loaded.fulfill() }
        agenda.load(around: start)
        await fulfillment(of: [loaded], timeout: 12)
        let items = agenda.entries.filter { $0.title == event.title }
        XCTAssertEqual(items.count, 2)
        let second = try XCTUnwrap(items.last)
        XCTAssertTrue(second.matches("cafe"))
        XCTAssertFalse(second.matches("Unknown"))
        XCTAssertEqual(agenda.event(for: second)?.startDate, Calendar.current.advancing(start, by: 7))
        try store.removeCalendar(temporary, commit: true)
        removed = true
        let updated = expectation(description: "Deleted calendar removed from results")
        agenda.onChange = { updated.fulfill() }
        agenda.load(around: start, force: true)
        await fulfillment(of: [updated], timeout: 12)
        XCTAssertFalse(agenda.entries.contains { $0.id == second.id })
        #else
        throw XCTSkip("This test creates a temporary calendar in the simulator.")
        #endif
    }
}
