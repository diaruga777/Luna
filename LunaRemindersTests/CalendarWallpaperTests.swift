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
        XCTAssertEqual(day.days.first?.entries.map(\.title), ["Offsite", "Coffee", "Review"])
        let marks = try XCTUnwrap(day.timeline?.marks)
        XCTAssertEqual(marks.map(\.lane), [0, 1])
        XCTAssertEqual(marks.map(\.color), [blue, red])
        XCTAssertLessThan(marks[1].start, marks[0].end)

        options.showTitles = false
        options.showAllDay = false
        options.useCalendarColors = false
        let privateDay = CalendarWallpaper(events: events, settings: options, now: now, calendar: calendar)
        XCTAssertEqual(privateDay.days.first?.entries.map(\.title), ["Busy", "Busy"])
        XCTAssertTrue(try XCTUnwrap(privateDay.timeline).marks.allSatisfy { $0.color == nil })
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
        XCTAssertEqual(monday.days.map(\.number), ["30", "1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(monday.days.map(\.eventCount), [0, 0, 0, 0, 0, 1, 1])
        XCTAssertEqual(monday.days.filter(\.isToday).map(\.number), ["5"])
        XCTAssertNil(monday.timeline)

        options.weekStart = .sunday
        let sunday = CalendarWallpaper(events: [overnight], settings: options, now: now,
                                        calendar: options.calendar(basedOn: calendar))
        XCTAssertEqual(sunday.days.map(\.number), ["29", "30", "1", "2", "3", "4", "5"])
        XCTAssertEqual(sunday.days.last?.eventCount, 1)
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
            event.startDate = Calendar.current.startOfDay(for: .now).addingTimeInterval(10 * 3600)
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
            XCTAssertTrue(added.allSatisfy { $0.request.content.body.isEmpty && $0.request.content.sound == nil })

            let loaded = try CalendarWallpaperStore.shared.load(settings: options)
            XCTAssertEqual(loaded.days.first?.entries.map(\.title), ["Coffee"])
            let configured = try await GenerateConfiguredWallpaperIntent().perform()
            let dedicated = try await GenerateCalendarWallpaperIntent().perform()
            let dedicatedPNG = try XCTUnwrap(dedicated.value?.data)
            XCTAssertEqual(configured.value?.data, dedicatedPNG)
            XCTAssertEqual(UIImage(data: dedicatedPNG)?.size,
                           ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen))

            event.title = "Lunch"
            try editor.save(event, span: .thisEvent)
            let edited = try await waitForNotifications(2)
            XCTAssertEqual(edited.count, 2)
            try editor.remove(event, span: .thisEvent)
            let removed = try await waitForNotifications(3)
            XCTAssertEqual(removed.count, 3)
            center.removeDeliveredNotifications(withIdentifiers: removed.map(\.request.identifier))
        } catch {
            try? await ReminderChangeNotifications.setEnabled(wasEnabled)
            throw error
        }
        try await ReminderChangeNotifications.setEnabled(wasEnabled)
    }

    func testCalendarDesignPreviewsAndImageSize() throws {
        let pixels = CGSize(width: 804, height: 1748)
        var night = ReminderWallpaperSettings()
        night.firstColor = .init(UIColor(red: 0.035, green: 0.08, blue: 0.16, alpha: 1))
        night.secondColor = .init(UIColor(red: 0.09, green: 0.22, blue: 0.30, alpha: 1))
        var paper = ReminderWallpaperSettings()
        paper.typeface = .rounded
        paper.textColor = .init(UIColor(red: 0.25, green: 0.15, blue: 0.20, alpha: 1))
        paper.accentColor = .init(UIColor(red: 0.53, green: 0.21, blue: 0.37, alpha: 1))
        paper.firstColor = .init(UIColor(red: 0.29, green: 0.13, blue: 0.23, alpha: 1))
        paper.secondColor = .init(UIColor(red: 0.99, green: 0.92, blue: 0.87, alpha: 1))
        paper.gradient = .init(start: CGPoint(x: 0.5, y: 0.16), end: CGPoint(x: 0.5, y: 0.34))

        for (name, settings) in [("Midnight", night), ("Paper", paper)] {
            var options = CalendarWallpaperSettings()
            options.weekStart = .monday
            for layout in CalendarWallpaperSettings.Layout.allCases {
                options.layout = layout
                let content = ReminderWallpaper.Content.calendar(.sample(settings: options, now: date(day: 5),
                                                                          calendar: calendar))
                let preview = try XCTUnwrap(ReminderWallpaper.render(content, pixels: pixels, settings: settings,
                                                                     lockScreen: true))
                let png = try ReminderWallpaper.png(content, pixels: pixels, settings: settings)
                XCTAssertEqual(UIImage(data: png)?.size, pixels)
                XCTAssertNotEqual(ReminderWallpaper.render(nil, pixels: pixels, settings: settings)?.pngData(), png)
                let attachment = XCTAttachment(image: preview)
                attachment.name = "\(name)-\(layout.rawValue)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    private func date(day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
}
