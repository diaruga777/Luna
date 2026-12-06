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
        let day = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(day.agenda.map(\.title), ["Offsite", "Coffee", "Review"])
        let marks = try XCTUnwrap(day.timeline?.marks)
        XCTAssertEqual(marks.map(\.lane), [0, 1])
        XCTAssertEqual(marks.map(\.entry.color), [blue, red])
        XCTAssertLessThan(marks[1].start, marks[0].end)

        options.showTitles = false
        options.showAllDay = false
        options.useCalendarColors = false
        let privateDay = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(privateDay.agenda.map(\.title), ["Busy", "Busy"])
        XCTAssertTrue(try XCTUnwrap(privateDay.timeline).marks.allSatisfy { $0.entry.color == nil })
    }

    func testWeekStartsOnSelectedDayAndIncludesOngoingEvents() throws {
        let now = date(day: 5)
        var options = CalendarWallpaperSettings()
        options.layout = .week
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

    func testAgendaCapsRowsAndRefreshAdvancesThroughStartEndAndMidnight() throws {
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
        XCTAssertEqual(started.agenda.map(\.title), ["Event 9", "Event 10", "Event 11"])
        XCTAssertEqual(started.timeline?.marks.first?.phase, .ongoing)
        XCTAssertEqual(CalendarWallpaper.nextBoundary(in: events, settings: options, now: firstStart, calendar: calendar),
                       date(day: 5, hour: 10))

        let firstEnd = date(day: 5, hour: 10)
        let ended = CalendarWallpaper(events: events, settings: options, now: firstEnd, calendar: calendar)
        XCTAssertEqual(ended.agenda.map(\.title), ["Event 10", "Event 11", "Event 12"])
        XCTAssertEqual(ended.timeline?.marks.first?.phase, .ended)
        XCTAssertEqual(CalendarWallpaper.nextBoundary(in: events, settings: options,
                                                         now: date(day: 5, hour: 15), calendar: calendar), date(day: 6))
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
        XCTAssertEqual(schedule.wallpaper.agenda.map(\.title), [event.title])
        XCTAssertTrue(try XCTUnwrap(schedule.wallpaper.agenda.first).time.contains("·"))
        XCTAssertNil(schedule.wallpaper.timeline)
        XCTAssertEqual(schedule.nextBoundary, tomorrow)

        // A saved selection can become unavailable when an account is removed.
        options.calendarIDs = ["removed-calendar"]
        XCTAssertTrue(try store.load(settings: options, now: today).isEmpty)
        options.calendarIDs = nil
        XCTAssertTrue(try store.load(settings: options, now: today).agenda.contains { $0.title == event.title })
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
        let baseline = Set(await center.deliveredNotifications().map(\.request.identifier))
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

        func notifications() async -> [UNNotification] {
            await center.deliveredNotifications().filter {
                !baseline.contains($0.request.identifier) && $0.request.content.title == ReminderChangeNotifications.title
                    && $0.request.content.userInfo["operation"] as? String == "calendarChanged"
            }
        }

        func waitForNotifications(_ expected: Int) async throws -> [UNNotification] {
            for _ in 0..<40 {
                let delivered = await notifications()
                if delivered.count >= expected { return delivered }
                try await Task.sleep(for: .milliseconds(100))
            }
            return await notifications()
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
            let added = try await waitForNotifications(1)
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
            let edited = try await waitForNotifications(2)
            XCTAssertEqual(edited.count, 2)
            let atStart = try XCTUnwrap(event.startDate)
            let ranAtStart = await ReminderChangeNotifications.refreshCalendar(now: atStart)
            XCTAssertTrue(ranAtStart)
            let started = try await waitForNotifications(3)
            XCTAssertEqual(started.count, 3)
            let ranAgain = await ReminderChangeNotifications.refreshCalendar(now: atStart)
            XCTAssertTrue(ranAgain)
            let unchanged = await notifications()
            XCTAssertEqual(unchanged.count, 3)

            try editor.remove(event, span: .thisEvent)
            let removed = try await waitForNotifications(4)
            XCTAssertEqual(removed.count, 4)
            center.removeDeliveredNotifications(withIdentifiers: removed.map(\.request.identifier))
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }

    func testShortDayBarsUseAvailableLabelSpaceWithoutCoveringTheNextBar() throws {
        let now = date(day: 5, hour: 8)
        let calendar = calendar
        let events = [
            CalendarWallpaper.Event(title: "Coffee with Maya", start: date(day: 5, hour: 9),
                                    end: date(day: 5, hour: 9).addingTimeInterval(15 * 60),
                                    isAllDay: false, color: .init(.systemYellow)),
            CalendarWallpaper.Event(title: "Project review", start: date(day: 5, hour: 11),
                                    end: date(day: 5, hour: 12), isAllDay: false, color: .init(.systemPink))
        ]
        var options = CalendarWallpaperSettings()
        var settings = ReminderWallpaperSettings()
        let wallpaper = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        let body = CGRect(x: 31, y: 300, width: 338, height: 340)
        let extended = try XCTUnwrap(CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings).chart)
        let coffee = try XCTUnwrap(extended.bars.first)
        let next = try XCTUnwrap(extended.bars.last)
        let coffeeLabel = try XCTUnwrap(coffee.label)
        XCTAssertEqual(coffeeLabel.text, "Coffee with Maya")
        XCTAssertGreaterThan(coffeeLabel.bounds.maxX, coffee.bounds.maxX)
        XCTAssertLessThan(coffeeLabel.bounds.maxX, next.bounds.minX)
        XCTAssertTrue(body.contains(coffeeLabel.bounds))

        options.extendBarLabels = false
        settings.calendar = options
        let contained = try XCTUnwrap(CalendarWallpaperDrawing.layout(wallpaper, in: body, settings: settings).chart)
        XCTAssertTrue(contained.bars.allSatisfy { bar in
            bar.label.map { bar.bounds.contains($0.bounds) } ?? true
        })
    }

    func testDenseChartKeepsWrappedTitlesAndMakesRoomByDroppingTheThirdAgendaRow() throws {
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
        XCTAssertEqual(tight.agenda.count, 2)
        let labels = try XCTUnwrap(tight.chart).bars.compactMap(\.label)
        XCTAssertEqual(labels.count, 3)
        XCTAssertTrue(labels.allSatisfy { $0.bounds.height > ceil($0.font.lineHeight) })
        XCTAssertTrue(tight.agenda.allSatisfy { $0.title.bounds.height > ceil($0.title.font.lineHeight) })
    }

    func testCalendarDesignPreviewsAndImageSize() throws {
        let pixels = CGSize(width: 804, height: 1748)
        let now = date(day: 5, hour: 9)
        let events = [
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

    private func date(day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
}
