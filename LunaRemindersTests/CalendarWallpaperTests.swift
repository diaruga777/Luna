import EventKit
import UIKit
import UserNotifications
import XCTest
@testable import LunaReminders

@MainActor
final class CalendarWallpaperTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_AU")
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney") ?? .gmt
        return calendar
    }

    func testDayTimelineUsesOverlappingLanesAndAgendaOrdersEvents() throws {
        let now = date(day: 5)
        let red = ReminderWallpaperSettings.Color(.red)
        let blue = ReminderWallpaperSettings.Color(.blue)
        let events: [CalendarWallpaper.Event] = [
            .init(title: "Tomorrow", start: date(day: 6, hour: 9), end: date(day: 6, hour: 10), isAllDay: false, color: red),
            .init(title: "Review", start: date(day: 5, hour: 11), end: date(day: 5, hour: 13), isAllDay: false, color: red),
            .init(title: "Coffee", start: date(day: 5, hour: 9), end: date(day: 5, hour: 12), isAllDay: false, color: blue),
            .init(title: "Offsite", start: now, end: date(day: 6), isAllDay: true, color: red),
            .init(title: "Ends at midnight", start: date(day: 4, hour: 23), end: now, isAllDay: false, color: blue)
        ]
        var options = CalendarWallpaperSettings()
        XCTAssertTrue(options.useCustomColors)
        options.useCustomColors = false
        let day = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(day.agenda.map(\.title), ["Offsite", "Coffee", "Review"])
        XCTAssertEqual(day.tomorrow.map(\.title), ["Tomorrow"])
        let marks = try XCTUnwrap(day.timeline?.marks)
        XCTAssertEqual(marks.map(\.lane), [0, 1])
        XCTAssertEqual(marks.map(\.entry.color), [blue, red])
        XCTAssertLessThan(marks[1].start, marks[0].end)

        options.showTitles = false
        options.showAllDay = false
        options.useCustomColors = true
        let privateDay = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(privateDay.agenda.map(\.title), ["Busy", "Busy"])
        XCTAssertEqual(try XCTUnwrap(privateDay.timeline).marks.map(\.entry.color), options.palette.prefix(2).map(Optional.some))
        XCTAssertEqual(privateDay.agenda.map(\.color), options.palette.prefix(2).map(Optional.some))
    }

    func testWeekStartsOnSelectedDayAndIncludesOngoingEvents() throws {
        let now = date(day: 5)
        var options = CalendarWallpaperSettings()
        options.layout = .week
        options.orientation = .stacks
        options.weekStart = .monday
        let overnight = CalendarWallpaper.Event(title: "Overnight", start: date(day: 5, hour: 22),
                                                end: date(day: 6, hour: 1), isAllDay: false, color: .init(.purple))
        let monday = CalendarWallpaper(events: [overnight], settings: options, now: now,
                                        calendar: options.calendar(basedOn: calendar))
        let mondayGrid = try XCTUnwrap(monday.timeline)
        XCTAssertEqual(mondayGrid.labels.count, 7)
        XCTAssertEqual(mondayGrid.labels.first, "Mon")
        XCTAssertEqual(mondayGrid.todayColumn, 5)
        let saturday = try XCTUnwrap(mondayGrid.marks.first)
        XCTAssertEqual(saturday.start, 5.0 / 7, accuracy: 0.001)
        XCTAssertEqual(saturday.end, 1, accuracy: 0.001)
        XCTAssertEqual(monday.agenda.map(\.title), ["Overnight"])

        options.weekStart = .sunday
        let sunday = CalendarWallpaper(events: [overnight], settings: options, now: now,
                                        calendar: options.calendar(basedOn: calendar))
        let sundayGrid = try XCTUnwrap(sunday.timeline)
        XCTAssertEqual(sundayGrid.labels.first, "Sun")
        XCTAssertEqual(sundayGrid.todayColumn, 6)
        let finalDay = try XCTUnwrap(sundayGrid.marks.first)
        XCTAssertEqual(finalDay.start, 6.0 / 7, accuracy: 0.001)
        XCTAssertEqual(finalDay.end, 1, accuracy: 0.001)
    }

    func testDayRefreshAdvancesThroughStartEndAndMidnight() throws {
        let options = CalendarWallpaperSettings()
        let events = (9...13).map { hour in
            CalendarWallpaper.Event(title: "Event \(hour)", start: date(day: 5, hour: hour),
                                    end: date(day: 5, hour: hour + 1), isAllDay: false, color: .init(.purple))
        }
        let before = date(day: 5, hour: 8)
        XCTAssertEqual(CalendarWallpaper.nextBoundary(in: events, settings: options, now: before, calendar: calendar),
                       date(day: 5, hour: 9))
        let firstStart = date(day: 5, hour: 9)
        let started = CalendarWallpaper(events: events, settings: options, now: firstStart, calendar: calendar)
        XCTAssertEqual(started.agenda.map(\.phase), [.ongoing, .upcoming, .upcoming, .upcoming, .upcoming])
        XCTAssertEqual(started.timeline?.marks.first?.phase, .ongoing)
        XCTAssertEqual(CalendarWallpaper.nextBoundary(in: events, settings: options, now: firstStart, calendar: calendar),
                       date(day: 5, hour: 10))

        let firstEnd = date(day: 5, hour: 10)
        let ended = CalendarWallpaper(events: events, settings: options, now: firstEnd, calendar: calendar)
        XCTAssertEqual(ended.agenda.map(\.title), ["Event 10", "Event 11", "Event 12", "Event 13"])
        XCTAssertEqual(ended.agenda.map(\.phase), [.ongoing, .upcoming, .upcoming, .upcoming])
        XCTAssertEqual(ended.timeline?.marks.first?.phase, .ended)
        XCTAssertEqual(CalendarWallpaper.nextBoundary(in: events, settings: options,
                                                         now: date(day: 5, hour: 15), calendar: calendar), date(day: 6))
    }

    func testNotificationBoundariesIncludeOnlyDistinctEndsOutsideMidnight() {
        let now = date(day: 5, hour: 22)
        let midnight = date(day: 6)
        let sharedEnd = date(day: 6, hour: 1)
        let color = CalendarWallpaper.Color(.blue)
        let events = [
            CalendarWallpaper.Event(title: "First", start: date(day: 5, hour: 23),
                                    end: sharedEnd, isAllDay: false, color: color),
            .init(title: "Second", start: now, end: sharedEnd, isAllDay: false, color: color),
            .init(title: "Ends at midnight", start: date(day: 5, hour: 23), end: midnight, isAllDay: false, color: color),
            .init(title: "All day", start: midnight, end: date(day: 7), isAllDay: true, color: color),
            .init(title: "Tomorrow", start: sharedEnd, end: date(day: 6, hour: 2), isAllDay: false, color: color),
            .init(title: "Outside the horizon", start: date(day: 6, hour: 22), end: date(day: 7),
                  isAllDay: false, color: color)
        ]
        var settings = CalendarWallpaperSettings()
        settings.showAllDay = false
        let boundaries = CalendarWallpaper.notificationBoundaries(in: events, settings: settings, now: now,
                                                                 before: now.addingTimeInterval(24 * 3600),
                                                                 calendar: calendar)
        XCTAssertEqual(boundaries, [sharedEnd, date(day: 6, hour: 2)])
    }

    func testDayExcludesPastEventsFromAgendaButKeepsThemOnTimeline() throws {
        let events = [
            event("Late tomorrow", day: 6, start: 14, end: 15),
            event("Afternoon", day: 5, start: 14, end: 15),
            event("Ongoing", day: 5, start: 11, end: 13),
            event("Early tomorrow", day: 6, start: 8, end: 9),
            event("Morning", day: 5, start: 9, end: 10)
        ]
        let wallpaper = CalendarWallpaper(events: events, settings: .init(), now: date(day: 5, hour: 12), calendar: calendar)
        func plan(height: CGFloat) -> CalendarWallpaperDrawing.Layout {
            CalendarWallpaperDrawing.layout(wallpaper, in: CGRect(x: 8, y: 300, width: 384, height: height),
                                            settings: .init())
        }
        let generous = plan(height: 420)
        XCTAssertEqual(generous.agenda.map(\.entry.title), ["Ongoing", "Afternoon"])
        XCTAssertEqual(generous.tomorrow.map(\.entry.title), ["Early tomorrow", "Late tomorrow"])

        XCTAssertTrue(try XCTUnwrap(wallpaper.timeline).marks.contains { $0.entry.title == "Morning" && $0.phase == .ended })
        let tight = plan(height: 140)
        XCTAssertFalse(tight.agenda.contains { $0.entry.title == "Morning" })
    }

    func testMultiDayLegendOrdersPhasesAndStacksKeepOngoingAndUpcomingWhenFull() throws {
        let events = [
            event("Late", day: 5, start: 16, end: 17),
            event("Past first", day: 5, start: 7, end: 8),
            event("Tomorrow", day: 6, start: 9, end: 10),
            event("Ongoing", day: 5, start: 11, end: 13),
            event("Next", day: 5, start: 14, end: 15),
            event("Past second", day: 5, start: 9, end: 10)
        ]
        let now = date(day: 5, hour: 12)
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        for layout in [CalendarWallpaperSettings.Layout.threeDays, .week] {
            var options = CalendarWallpaperSettings()
            options.layout = layout
            options.weekStart = .monday
            let bars = CalendarWallpaper(events: events, settings: options, now: now,
                                         calendar: options.calendar(basedOn: calendar))
            let plan = CalendarWallpaperDrawing.layout(bars, in: body, settings: .init())
            XCTAssertEqual(plan.agenda.map(\.entry.title), ["Ongoing", "Next", "Late", "Tomorrow"])
            XCTAssertEqual(plan.agenda.map(\.entry.phase), [.ongoing, .upcoming, .upcoming, .upcoming])
            XCTAssertTrue(try XCTUnwrap(bars.timeline).marks.contains { $0.entry.title == "Past first" && $0.phase == .ended })
            let tightBars = CalendarWallpaperDrawing.layout(bars, in: CGRect(x: 8, y: 300, width: 220, height: 65),
                                                             settings: .init())
            let tightLegend = tightBars.agenda.map(\.entry.title)
            XCTAssertFalse(tightLegend.isEmpty)
            XCTAssertEqual(tightLegend, Array(plan.agenda.prefix(tightLegend.count).map(\.entry.title)))

            options.orientation = .stacks
            let stacks = CalendarWallpaper(events: events, settings: options, now: now,
                                           calendar: options.calendar(basedOn: calendar))
            let timeline = try XCTUnwrap(stacks.timeline)
            XCTAssertEqual(timeline.marks.filter { $0.entry.title != "Tomorrow" }
                .map(\.entry.title), ["Ongoing", "Next", "Late"])
            XCTAssertEqual(timeline.marks.first { $0.entry.title == "Ongoing" }?.lane, 0)
            XCTAssertTrue(timeline.marks.contains { $0.entry.title == "Tomorrow" })
        }
    }

    func testPastOnlyEventsStayOnCalendarButNotInBottomArea() throws {
        let past = event("Past", day: 5, start: 9, end: 10)
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        for layout in [CalendarWallpaperSettings.Layout.day, .threeDays, .week] {
            for orientation in [CalendarWallpaperSettings.Orientation.bars, .stacks] {
                var options = CalendarWallpaperSettings()
                options.layout = layout
                options.orientation = orientation
                let wallpaper = CalendarWallpaper(events: [past], settings: options,
                                                  now: date(day: 5, hour: 12), calendar: calendar)
                let plan = CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: .init())
                XCTAssertTrue(plan.agenda.isEmpty)
                XCTAssertTrue(plan.tomorrow.isEmpty)
                XCTAssertTrue(try XCTUnwrap(plan.chart).bars.contains { $0.mark.entry.title == "Past" })
            }
        }
    }

    func testDayWallpaperLoadsTomorrowFromEventKitWhenTodayIsEmpty() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Run the EventKit integration test on an isolated simulator.")
        #endif
        guard CalendarWallpaperStore.authorization == .fullAccess else { throw ReminderProblem.calendarPermission }
        let store = CalendarWallpaperStore.shared
        let current = Calendar.current
        let today = current.startOfDay(for: .now)
        _ = try store.schedule(settings: .init(), now: today)

        let editor = EKEventStore()
        let source = try XCTUnwrap(editor.sources.first { $0.sourceType == .local })
        let events = EKCalendar(for: .event, eventStore: editor)
        events.source = source
        events.title = "Luna QA " + UUID().uuidString
        try editor.saveCalendar(events, commit: true)
        defer { try? editor.removeCalendar(events, commit: true) }

        let tomorrow = try XCTUnwrap(current.date(byAdding: .day, value: 1, to: today))
        let event = EKEvent(eventStore: editor)
        event.calendar = events
        event.title = "Tomorrow’s event " + UUID().uuidString
        event.startDate = tomorrow.addingTimeInterval(9 * 3600)
        event.endDate = tomorrow.addingTimeInterval(10 * 3600)
        try editor.save(event, span: .thisEvent)

        var options = CalendarWallpaperSettings()
        options.calendarIDs = [events.calendarIdentifier]
        let schedule = try store.schedule(settings: options, now: today)
        XCTAssertTrue(schedule.calendars.contains { $0.id == events.calendarIdentifier })
        XCTAssertEqual(schedule.wallpaper.tomorrow.map(\.title), [event.title])
        XCTAssertFalse(try XCTUnwrap(schedule.wallpaper.tomorrow.first).time.contains("·"))
        XCTAssertNil(schedule.wallpaper.timeline)
        XCTAssertEqual(schedule.nextBoundary, tomorrow)

        // A saved selection can become unavailable when an account is removed.
        options.calendarIDs = ["removed-calendar"]
        XCTAssertTrue(try store.load(settings: options, now: today).isEmpty)
        options.calendarIDs = nil
        XCTAssertTrue(try store.load(settings: options, now: today).tomorrow.contains { $0.title == event.title })
    }

    func testBackgroundRefreshCapabilitiesAreInTheAppBundle() throws {
        let bundle = Bundle.main
        let identifier = try XCTUnwrap(bundle.bundleIdentifier) + ".calendar-wallpaper-refresh"
        let permitted = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        let modes = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(permitted.contains(identifier))
        XCTAssertTrue(modes.contains("fetch"))
    }

    func testCalendarWallpaperUsesSelectedEventKitCalendarsAndPostsExternalChanges() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Run the EventKit integration test on an isolated simulator.")
        #endif
        guard CalendarWallpaperStore.authorization == .fullAccess else { throw ReminderProblem.calendarPermission }
        let editor = EKEventStore()
        let source = try XCTUnwrap(editor.sources.first { $0.sourceType == .local })
        let included = EKCalendar(for: .event, eventStore: editor)
        let excluded = EKCalendar(for: .event, eventStore: editor)
        for calendar in [included, excluded] {
            calendar.source = source
            calendar.title = "Luna QA " + UUID().uuidString
            try editor.saveCalendar(calendar, commit: true)
        }
        let previousSettings = ReminderWallpaperSettings.load()
        var settings = ReminderWallpaperSettings()
        settings.contentMode = .calendar
        var options = CalendarWallpaperSettings()
        options.calendarIDs = [included.calendarIdentifier]
        settings.calendar = options
        try ReminderWallpaperSettings.save(settings)
        let center = UNUserNotificationCenter.current()
        var seen = Set(await center.deliveredNotifications().map(\.request.identifier))
        let wasEnabled = ReminderChangeNotifications.isEnabled

        defer {
            try? ReminderWallpaperSettings.save(previousSettings)
            try? editor.removeCalendar(included, commit: true)
            try? editor.removeCalendar(excluded, commit: true)
        }

        func add(_ title: String, to calendar: EKCalendar) throws -> EKEvent {
            let event = EKEvent(eventStore: editor)
            event.title = title
            event.calendar = calendar
            event.startDate = .now.addingTimeInterval(120)
            event.endDate = event.startDate.addingTimeInterval(3600)
            try editor.save(event, span: .thisEvent)
            return event
        }

        func boundaryRequests() async -> [UNNotificationRequest] {
            await center.pendingNotificationRequests().filter { CalendarWallpaperRefresh.isBoundaryNotification($0) }
        }

        func notifications() async -> [UNNotification] {
            await center.deliveredNotifications().filter {
                !seen.contains($0.request.identifier) && $0.request.content.title == ReminderChangeNotifications.title
                    && $0.request.content.userInfo["operation"] as? String == "calendarChanged"
            }
        }

        func waitForNewNotification() async throws -> [UNNotification] {
            for _ in 0..<40 {
                let delivered = await notifications()
                if !delivered.isEmpty {
                    seen.formUnion(delivered.map(\.request.identifier))
                    return delivered
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            return []
        }

        try await ReminderChangeNotifications.setEnabled(true)
        do {
            ReminderChangeNotifications.checkForCalendarChanges()
            try await Task.sleep(for: .milliseconds(700))
            _ = try add("Excluded", to: excluded)
            try await Task.sleep(for: .milliseconds(700))
            let before = await notifications()
            XCTAssertTrue(before.isEmpty)

            let event = try add("Coffee", to: included)
            let added = try await waitForNewNotification()
            XCTAssertEqual(added.count, 1)
            XCTAssertTrue(added.allSatisfy { $0.request.content.body == "Update wallpaper" && $0.request.content.sound == nil })

            let loaded = try CalendarWallpaperStore.shared.load(settings: options)
            XCTAssertEqual(loaded.agenda.map(\.title), ["Coffee"])
            let action = GenerateConfiguredWallpaperIntent()
            action.wallpaperType = .calendar
            let result = try await action.perform()
            let png = try XCTUnwrap(result.value?.data)
            XCTAssertEqual(png, try ReminderWallpaper.make(.calendar(loaded), settings: settings))
            XCTAssertEqual(UIImage(data: png)?.size,
                           ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen))

            event.title = "Lunch"
            try editor.save(event, span: .thisEvent)
            let edited = try await waitForNewNotification()
            XCTAssertEqual(edited.count, 1)
            let atStart = try XCTUnwrap(event.startDate)
            let atEnd = try XCTUnwrap(event.endDate)
            func rounded(_ date: Date) -> Date {
                Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
            }
            func fireDates(_ requests: [UNNotificationRequest]) -> Set<Date> {
                Set(requests.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() })
            }
            let queued = await boundaryRequests()
            XCTAssertTrue(fireDates(queued).contains(rounded(atEnd)))
            XCTAssertFalse(fireDates(queued).contains(rounded(atStart)))
            XCTAssertTrue(queued.allSatisfy {
                $0.content.title == ReminderChangeNotifications.title && $0.content.body == "Update wallpaper"
                    && $0.content.sound == nil && $0.content.interruptionLevel == .passive
                    && ($0.trigger as? UNCalendarNotificationTrigger)?.repeats == false
            })

            let ranAtStart = await ReminderChangeNotifications.refreshCalendar(now: atStart)
            XCTAssertTrue(ranAtStart)
            try await Task.sleep(for: .milliseconds(250))
            let unchanged = await notifications()
            XCTAssertTrue(unchanged.isEmpty, "Event starts do not post wallpaper notifications.")

            try editor.remove(event, span: .thisEvent)
            let removed = try await waitForNewNotification()
            XCTAssertEqual(removed.count, 1)
            let afterRemoval = await boundaryRequests()
            XCTAssertTrue(fireDates(afterRemoval).isDisjoint(with: [rounded(atStart), rounded(atEnd)]))
            try await ReminderChangeNotifications.setEnabled(false)
            let afterDisabling = await boundaryRequests()
            XCTAssertTrue(afterDisabling.isEmpty)
            center.removeDeliveredNotifications(withIdentifiers: (added + edited + removed).map(\.request.identifier))
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }

    func testBarLabelsStayInsideShortAndLongEvents() throws {
        let now = date(day: 5, hour: 8)
        let events = [
            CalendarWallpaper.Event(title: "Coffee with Maya", start: date(day: 5, hour: 9),
                                    end: date(day: 5, hour: 9).addingTimeInterval(15 * 60),
                                    isAllDay: false, color: .init(.systemYellow)),
            CalendarWallpaper.Event(title: "Project review", start: date(day: 5, hour: 11),
                                    end: date(day: 5, hour: 12), isAllDay: false, color: .init(.systemPink))
        ]
        let wallpaper = CalendarWallpaper(events: events, settings: .init(), now: now, calendar: calendar)
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        let chart = try XCTUnwrap(CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: .init()).chart)
        XCTAssertEqual(chart.bars.count, 2)
        XCTAssertNil(chart.bars.first?.label)
        XCTAssertEqual(chart.bars.last?.label?.text, "Project review")
        for bar in chart.bars {
            XCTAssertTrue(body.contains(bar.bounds))
            if let title = bar.label { XCTAssertTrue(bar.bounds.contains(title.bounds)) }
        }
    }

    func testDayWallpaperIsBlankBeyondTomorrow() throws {
        let now = date(day: 5, hour: 9)
        let later = CalendarWallpaper.Event(title: "Later", start: date(day: 7, hour: 9), end: date(day: 7, hour: 10),
                                           isAllDay: false, color: .init(.red))
        let emptyDay = CalendarWallpaper(events: [later], settings: .init(), now: now, calendar: calendar)
        XCTAssertTrue(emptyDay.isEmpty)
        XCTAssertTrue(emptyDay.tomorrow.isEmpty)

        var settings = ReminderWallpaperSettings()
        settings.contentMode = .calendar
        let pixels = CGSize(width: 400, height: 868)
        XCTAssertEqual(ReminderWallpaper.render(.calendar(emptyDay), pixels: pixels, settings: settings)?.pngData(),
                       ReminderWallpaper.render(nil, pixels: pixels, settings: settings)?.pngData())
        let tomorrow = CalendarWallpaper(events: [later], settings: .init(), now: date(day: 6), calendar: calendar)
        let plan = CalendarWallpaperDrawing.layout(tomorrow, in: CGRect(x: 8, y: 300, width: 384, height: 340),
                                                    settings: settings)
        XCTAssertEqual(plan.heading?.text, "Tomorrow")
        XCTAssertTrue(plan.agenda.isEmpty)
        XCTAssertEqual(plan.tomorrow.map(\.entry.title), ["Later"])
        XCTAssertFalse(try XCTUnwrap(plan.tomorrow.first).entry.time.contains("·"))

        let today = CalendarWallpaper.Event(title: "Today", start: date(day: 6, hour: 11), end: date(day: 6, hour: 12),
                                           isAllDay: false, color: .init(.blue))
        let bothDays = CalendarWallpaper(events: [today, later], settings: .init(), now: date(day: 6), calendar: calendar)
        let both = CalendarWallpaperDrawing.layout(bothDays, in: CGRect(x: 8, y: 300, width: 384, height: 340),
                                                    settings: settings)
        let heading = try XCTUnwrap(both.heading)
        XCTAssertGreaterThan(heading.bounds.minY, try XCTUnwrap(both.agenda.last).bounds.maxY)
        XCTAssertLessThan(heading.bounds.maxY, try XCTUnwrap(both.tomorrow.first).bounds.minY)
    }

    func testStacksTimesAndUpNextFitAlongsideEventTitles() throws {
        let now = date(day: 5, hour: 10)
        let color = ReminderWallpaperSettings.Color(.red)
        let events: [CalendarWallpaper.Event] = [
            event("Morning", day: 5, start: 7, end: 8),
            .init(title: "Ongoing", start: date(day: 5, hour: 9), end: date(day: 5, hour: 11), isAllDay: false, color: color),
            .init(title: "Tomorrow", start: date(day: 6, hour: 8), end: date(day: 6, hour: 9).addingTimeInterval(30 * 60), isAllDay: false, color: color),
            .init(title: "Last", start: date(day: 7, hour: 11), end: date(day: 7, hour: 13), isAllDay: false, color: color)
        ]
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        let settings = ReminderWallpaperSettings()
        var options = CalendarWallpaperSettings()
        options.weekStart = .sunday
        let day = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let dayPlan = CalendarWallpaperDrawing.layout(day, in: body, settings: settings)
        let dayFont = try XCTUnwrap(dayPlan.agenda.first).title.font

        options.layout = .threeDays
        options.orientation = .stacks
        let three = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(three.timeline?.labels.count, 3)
        XCTAssertEqual(three.timeline?.todayColumn, 0)
        XCTAssertEqual(three.agenda.map(\.title), ["Tomorrow"])
        let threePlan = CalendarWallpaperDrawing.layout(three, in: body, settings: settings)
        let threeBar = try XCTUnwrap(threePlan.chart?.bars.first)
        let preview = try XCTUnwrap(ReminderWallpaper.render(.calendar(three), pixels: CGSize(width: 804, height: 1748),
                                                             settings: settings, lockScreen: true))
        let attachment = XCTAttachment(image: preview)
        attachment.name = "Calendar-Stacks"
        attachment.lifetime = .keepAlways
        add(attachment)

        options.layout = .week
        let week = CalendarWallpaper(events: events, settings: options, now: now,
                                     calendar: options.calendar(basedOn: calendar))
        XCTAssertEqual(week.agenda.map(\.title), ["Tomorrow"])
        let weekPlan = CalendarWallpaperDrawing.layout(week, in: body, settings: settings)
        let weekBar = try XCTUnwrap(weekPlan.chart?.bars.first)
        XCTAssertGreaterThan(threeBar.bounds.width, weekBar.bounds.width)
        XCTAssertLessThan(try XCTUnwrap(weekPlan.agenda.first).title.font.pointSize, dayFont.pointSize)

        let upNext = try XCTUnwrap(threePlan.heading)
        let agendaRow = try XCTUnwrap(threePlan.agenda.first)
        XCTAssertEqual(upNext.text, "Up next")
        XCTAssertLessThan(upNext.font.pointSize, agendaRow.title.font.pointSize)
        XCTAssertLessThan(upNext.bounds.maxY, agendaRow.bounds.minY)
        let morning = try XCTUnwrap(threePlan.chart?.bars.first { $0.mark.entry.title == "Tomorrow" })
        XCTAssertEqual(morning.times.map(\.text), ["8a", "to", "9:30a"])
        XCTAssertEqual(threePlan.chart?.bars.first { $0.mark.entry.title == "Last" }?.times.map(\.text), ["11a", "to", "1p"])
        XCTAssertLessThan(morning.times[1].font.pointSize, morning.times[0].font.pointSize)
        XCTAssertLessThan(morning.times[0].bounds.minY, morning.times[1].bounds.minY)
        XCTAssertLessThan(morning.times[1].bounds.minY, morning.times[2].bounds.minY)
        for time in morning.times {
            XCTAssertTrue(morning.bounds.contains(time.bounds))
            XCTAssertEqual(time.alignment, .right)
            XCTAssertLessThan(try XCTUnwrap(morning.label).bounds.maxX, time.bounds.minX)
        }
    }

    func testMiniClockUsesCivilTimeAndCanBeHidden() throws {
        let now = date(day: 5)
        let color = ReminderWallpaperSettings.Color(.systemOrange)
        let events: [CalendarWallpaper.Event] = [
            .init(title: "Overnight", start: date(day: 5, hour: 22).addingTimeInterval(30 * 60),
                  end: date(day: 6, hour: 1), isAllDay: false, color: color),
            .init(title: "All day", start: date(day: 7), end: date(day: 8), isAllDay: true, color: color)
        ]
        var options = CalendarWallpaperSettings()
        options.layout = .threeDays
        options.orientation = .stacks
        options.timeIndicator = .miniClock
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        let settings = ReminderWallpaperSettings()
        let wallpaper = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let chart = try XCTUnwrap(CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings).chart)
        let overnight = try XCTUnwrap(chart.bars.first { $0.mark.entry.title == "Overnight" })
        let clock = try XCTUnwrap(overnight.clock)
        let range = try XCTUnwrap(overnight.mark.entry.clockRange)
        XCTAssertEqual(range.start, 10.5 / 12, accuracy: 0.001)
        XCTAssertEqual(range.duration, 2.5 / 12, accuracy: 0.001)
        XCTAssertTrue(overnight.bounds.contains(clock))
        XCTAssertGreaterThan(clock.midX, overnight.bounds.midX)
        XCTAssertLessThan(clock.minY, overnight.bounds.midY)
        XCTAssertLessThan(try XCTUnwrap(overnight.label).bounds.maxX, clock.minX)
        XCTAssertTrue(overnight.times.isEmpty)
        XCTAssertNil(chart.bars.first { $0.mark.entry.title == "All day" }?.clock)
        let image = try XCTUnwrap(ReminderWallpaper.render(.calendar(wallpaper), pixels: CGSize(width: 1206, height: 2622),
                                                           settings: settings))
        let attachment = XCTAttachment(image: image)
        attachment.name = "Calendar-Mini-Clock"
        attachment.lifetime = .keepAlways
        add(attachment)

        options.timeIndicator = CalendarWallpaperSettings.TimeIndicator.none
        let hidden = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let hiddenChart = try XCTUnwrap(CalendarWallpaperDrawing.layout(hidden, in: body, settings: settings).chart)
        XCTAssertTrue(hiddenChart.bars.allSatisfy { $0.clock == nil && $0.times.isEmpty })

        options.timeIndicator = .miniClock
        options.layout = .day
        let day = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertTrue(try XCTUnwrap(day.timeline).marks.allSatisfy { $0.entry.clockRange == nil })
    }

    func testBarsAreCompactAndHaveHourlyTicksAndMatchingLegend() throws {
        let now = date(day: 5, hour: 8)
        let color = ReminderWallpaperSettings.Color(.red)
        let events: [CalendarWallpaper.Event] = [
            .init(title: "First", start: date(day: 5, hour: 9), end: date(day: 5, hour: 11), isAllDay: false, color: color),
            .init(title: "Second", start: date(day: 6, hour: 8), end: date(day: 6, hour: 9), isAllDay: false, color: color),
            .init(title: "Third", start: date(day: 7, hour: 8), end: date(day: 7, hour: 9), isAllDay: false, color: color)
        ]
        let body = CGRect(x: 8, y: 300, width: 384, height: 340)
        let settings = ReminderWallpaperSettings()
        var options = CalendarWallpaperSettings()
        options.layout = .threeDays
        options.orientation = nil
        let wallpaper = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let layout = CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings)
        let chart = try XCTUnwrap(layout.chart)
        XCTAssertEqual(chart.dayRows.count, 3)
        XCTAssertEqual(chart.bars.count, 3)
        let first = try XCTUnwrap(chart.bars.first)
        let second = chart.bars[1]
        let third = chart.bars[2]
        XCTAssertEqual(second.bounds.minX, third.bounds.minX, accuracy: 0.01)
        XCTAssertGreaterThan(first.bounds.minX, second.bounds.minX)
        XCTAssertLessThan(second.bounds.minY, third.bounds.minY)
        for bar in chart.bars {
            XCTAssertTrue(body.contains(bar.bounds))
            XCTAssertNil(bar.label)
            XCTAssertTrue(bar.times.isEmpty)
            XCTAssertLessThan(bar.bounds.height, 15)
        }
        XCTAssertNil(layout.heading)
        XCTAssertEqual(layout.agenda.map(\.entry.title), ["First", "Second", "Third"])
        XCTAssertEqual(layout.agenda.map(\.entry.color), chart.bars.map(\.mark.entry.color))
        let phone = CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings, displayScale: 402.0 / 400)
        XCTAssertEqual(Set(phone.agenda.map(\.bounds.minX)).count, 2)
        XCTAssertEqual(phone.agenda[0].bounds.minY, phone.agenda[1].bounds.minY)
        XCTAssertLessThan(phone.agenda[1].bounds.minY, phone.agenda[2].bounds.minY)
        let narrow = CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings, displayScale: 375.0 / 400)
        XCTAssertEqual(Set(narrow.agenda.map(\.bounds.minX)).count, 1)
        var larger = settings
        larger.fontSize = 27
        let large = CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: larger, displayScale: 402.0 / 400)
        XCTAssertEqual(Set(large.agenda.map(\.bounds.minX)).count, 1)
        options.layout = .day
        let day = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let dayRows = CalendarWallpaperDrawing.layout(day, in: body, settings: settings).agenda
        XCTAssertEqual(Set(dayRows.map(\.bounds.minX)).count, 1)
        XCTAssertEqual(chart.hourTicks.count, 13)
        XCTAssertEqual(chart.hourTicks.compactMap(\.label), wallpaper.timeline?.hourLabels)
        XCTAssertEqual(chart.hourTicks[1].x - chart.hourTicks[0].x, chart.plot.width / 12, accuracy: 0.001)
    }

    func testBarsSplitOvernightEventsAndKeepColorsUniqueWhenEventsOverlap() throws {
        let now = date(day: 5, hour: 8)
        let color = ReminderWallpaperSettings.Color(.blue)
        let events: [CalendarWallpaper.Event] = [
            .init(title: "All day", start: date(day: 5), end: date(day: 6), isAllDay: true, color: color),
            .init(title: "Overnight", start: date(day: 5, hour: 22), end: date(day: 6, hour: 1), isAllDay: false, color: color),
            .init(title: "Overlap", start: date(day: 5, hour: 23), end: date(day: 6), isAllDay: false, color: color),
            .init(title: "Same time", start: date(day: 6, hour: 22), end: date(day: 6, hour: 23), isAllDay: false, color: color)
        ]
        var options = CalendarWallpaperSettings()
        options.layout = .threeDays
        XCTAssertEqual(options.resolvedOrientation, .bars)
        let wallpaper = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let timeline = try XCTUnwrap(wallpaper.timeline)
        XCTAssertEqual(timeline.hourLabels?.count, 7)
        XCTAssertEqual(timeline.marks.map(\.dayRow), [0, 0, 0, 1, 1])
        XCTAssertTrue(timeline.marks.allSatisfy { $0.lane == 0 })
        XCTAssertEqual(timeline.marks[0].end, 1)
        XCTAssertEqual(timeline.marks[1].start, 22.0 / 24, accuracy: 0.001)
        XCTAssertEqual(timeline.marks[1].end, 1)
        XCTAssertEqual(timeline.marks[3].start, 0)
        XCTAssertEqual(timeline.marks[3].end, 1.0 / 24, accuracy: 0.001)
        XCTAssertEqual(timeline.marks[1].start, timeline.marks[4].start)

        let copies = (0..<15).map { index in
            CalendarWallpaper.Event(title: "Overlap \(index)", start: date(day: 5, hour: 23), end: date(day: 6),
                                    isAllDay: false, color: color)
        }
        options.layout = .week
        options.weekStart = .monday
        for customColors in [false, true] {
            options.useCustomColors = customColors
            let dense = CalendarWallpaper(events: events + copies, settings: options, now: now,
                                          calendar: options.calendar(basedOn: calendar))
            let legend = try XCTUnwrap(dense.legend)
            let marks = try XCTUnwrap(dense.timeline?.marks)
            XCTAssertEqual(legend.count, 19)
            XCTAssertEqual(Set(legend.compactMap(\.color)).count, legend.count)
            let segments = marks.filter { $0.entry.title == "Overnight" }
            XCTAssertEqual(segments.count, 2)
            XCTAssertEqual(segments[0].entry.color, segments[1].entry.color)
            XCTAssertEqual(segments[0].entry.color, legend.first { $0.title == "Overnight" }?.color)
            XCTAssertEqual(marks.filter { $0.dayRow == 5 }.count, 18)
            let body = CGRect(x: 8, y: 300, width: 384, height: 340)
            let rows = CalendarWallpaperDrawing.layout(dense, in: body, settings: .init()).agenda
            XCTAssertEqual(rows.map(\.entry), legend)
        }
    }

    func testExistingSettingsDecodeAndNewOptionsRoundTrip() throws {
        let old = Data("""
        {"layout":"week","weekStart":"monday","showAllDay":true,"showTitles":true,
         "useCalendarColors":true,"orientation":"vertical","extendBarLabels":true}
        """.utf8)
        var settings = try JSONDecoder().decode(CalendarWallpaperSettings.self, from: old)
        XCTAssertFalse(settings.useCustomColors)
        XCTAssertEqual(settings.layout, .week)
        XCTAssertEqual(settings.resolvedOrientation, .bars)
        XCTAssertEqual(settings.resolvedTimeIndicator, .startToEnd)
        XCTAssertEqual(settings.palette.count, 5)
        settings.layout = .threeDays
        settings.orientation = .stacks
        settings.timeIndicator = .miniClock
        settings.customColors = [.init(.red)]
        XCTAssertEqual(try JSONDecoder().decode(CalendarWallpaperSettings.self,
                                                from: JSONEncoder().encode(settings)), settings)
    }

    func testDailyWallpaperNotificationReplacesOldTimeAndFollowsTheSelectedType() async throws {
        let previous = ReminderWallpaperSettings.load()
        let previouslyEnabled = ReminderChangeNotifications.isEnabled
        let center = UNUserNotificationCenter.current()
        let calendarID = ReminderChangeNotifications.dailyCalendarIdentifier
        let wordID = ReminderChangeNotifications.dailyWordOfDayIdentifier

        func restore() async {
            try? ReminderWallpaperSettings.save(previous)
            try? await ReminderChangeNotifications.setEnabled(previouslyEnabled)
            await ReminderChangeNotifications.scheduleDailyWallpaperUpdates().value
        }

        func pending(_ identifier: String) async -> UNNotificationRequest? {
            await center.pendingNotificationRequests().first { $0.identifier == identifier }
        }

        func assertMidnight(_ identifier: String, title: String) async throws {
            let scheduled = await pending(identifier)
            let request = try XCTUnwrap(scheduled)
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertTrue(trigger.repeats)
            XCTAssertEqual(trigger.dateComponents, DateComponents(hour: 0, minute: 0))
            XCTAssertEqual(request.content.title, title)
            XCTAssertNil(request.content.sound)
        }

        do {
            var settings = ReminderWallpaperSettings()
            settings.contentMode = .calendar
            try ReminderWallpaperSettings.save(settings)
            try await ReminderChangeNotifications.setEnabled(true)
            await ReminderChangeNotifications.scheduleDailyWallpaperUpdates().value
            let legacyContent = UNMutableNotificationContent()
            legacyContent.title = ReminderChangeNotifications.title
            let oldTime = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: 14, minute: 20), repeats: true)
            try await center.add(UNNotificationRequest(identifier: calendarID, content: legacyContent, trigger: oldTime))
            await ReminderChangeNotifications.scheduleDailyWallpaperUpdates().value
            try await assertMidnight(calendarID, title: ReminderChangeNotifications.title)

            settings.contentMode = .wordOfDay
            try ReminderWallpaperSettings.save(settings)
            await ReminderChangeNotifications.scheduleDailyWallpaperUpdates().value
            let oldCalendar = await pending(calendarID)
            XCTAssertNil(oldCalendar)
            try await assertMidnight(wordID, title: ReminderChangeNotifications.wordOfDayTitle)

            settings.contentMode = .note
            try ReminderWallpaperSettings.save(settings)
            await ReminderChangeNotifications.scheduleDailyWallpaperUpdates().value
            let oldWord = await pending(wordID)
            XCTAssertNil(oldWord)
        } catch {
            await restore()
            throw error
        }
        await restore()
    }

    func testDenseChartWrapsTitlesAndCompactsAgendaToFitAllEvents() throws {
        let start = date(day: 5, hour: 9)
        let titles = [
            "Coffee with the studio team about next month’s workshop",
            "Planning session for the summer programme and venues",
            "Review the new exhibition invitations with the printers"
        ]
        let colors: [UIColor] = [.systemRed, .systemYellow, .systemPink]
        let events = zip(titles, colors).map { title, color in
            CalendarWallpaper.Event(title: title, start: start, end: start.addingTimeInterval(3600),
                                    isAllDay: false, color: .init(color))
        }
        let wallpaper = CalendarWallpaper(events: events, settings: .init(), now: start, calendar: calendar)
        let settings = ReminderWallpaperSettings()
        let generous = CalendarWallpaperDrawing.layout(wallpaper, in: CGRect(x: 30, y: 300, width: 300, height: 420),
                                                       settings: settings)
        let tight = CalendarWallpaperDrawing.layout(wallpaper, in: CGRect(x: 30, y: 300, width: 300, height: 330),
                                                    settings: settings)
        XCTAssertEqual(generous.agenda.count, 3)
        XCTAssertEqual(tight.agenda.count, 3)
        let labels = try XCTUnwrap(tight.chart).bars.compactMap(\.label)
        XCTAssertEqual(labels.count, 3)
        XCTAssertTrue(try XCTUnwrap(generous.chart).bars.compactMap(\.label).allSatisfy { $0.bounds.height > ceil($0.font.lineHeight) })
    }

    func testCalendarDesignPreviewsAndImageSize() throws {
        let pixels = CGSize(width: 804, height: 1748)
        let now = date(day: 5, hour: 9)
        let events = [
            event("Breakfast", day: 5, start: 7, end: 8),
            CalendarWallpaper.Event(title: "Studio time", start: date(day: 5, hour: 11),
                                    end: date(day: 5, hour: 12), isAllDay: false, color: .init(.systemMint)),
            CalendarWallpaper.Event(title: "Field trip", start: date(day: 4),
                                    end: date(day: 6), isAllDay: true, color: .init(.systemRed))
        ]
        for layout in CalendarWallpaperSettings.Layout.allCases {
            var settings = ReminderWallpaperSettings()
            settings.contentMode = .calendar
            var options = CalendarWallpaperSettings()
            options.weekStart = .monday
            options.layout = layout
            settings.calendar = options

            let content = ReminderWallpaper.Content.calendar(.init(events: events, settings: options, now: now,
                                                                    calendar: options.calendar(basedOn: calendar)))
            let preview = try XCTUnwrap(ReminderWallpaper.render(content, pixels: pixels, settings: settings,
                                                                 lockScreen: true))
            let png = try ReminderWallpaper.png(content, pixels: pixels, settings: settings)
            XCTAssertEqual(UIImage(data: png)?.size, pixels)
            XCTAssertNotEqual(ReminderWallpaper.render(nil, pixels: pixels, settings: settings)?.pngData(), png)

            options.colorTransparency = 1
            settings.calendar = options
            let transparent = try ReminderWallpaper.png(content, pixels: pixels, settings: settings)
            XCTAssertNotEqual(transparent, png)
            XCTAssertEqual(try JSONDecoder().decode(ReminderWallpaperSettings.self,
                                                    from: JSONEncoder().encode(settings)).calendar?.eventOpacity, 0)

            let attachment = XCTAttachment(image: preview)
            attachment.name = "Calendar-\(layout.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func event(_ title: String, day: Int, start: Int, end: Int) -> CalendarWallpaper.Event {
        .init(title: title, start: date(day: day, hour: start), end: date(day: day, hour: end),
              isAllDay: false, color: .init(.systemMint))
    }

    private func date(day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
}
