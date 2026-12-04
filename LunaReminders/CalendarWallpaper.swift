import EventKit
import UIKit

struct CalendarWallpaperSettings: Codable, Equatable {
    enum Layout: String, CaseIterable, Codable {
        case day, week

        var label: String {
            switch self {
            case .day: return String(localized: "Day")
            case .week: return String(localized: "Week")
            }
        }
    }

    enum WeekStart: String, CaseIterable, Codable {
        case system, monday, sunday

        var label: String {
            switch self {
            case .system: return String(localized: "System")
            case .monday: return String(localized: "Monday")
            case .sunday: return String(localized: "Sunday")
            }
        }
    }

    var layout = Layout.day
    var weekStart = WeekStart.system
    // nil follows all calendars, including calendars added later.
    var calendarIDs: Set<String>?
    var showAllDay = true
    var showTitles = true
    var useCalendarColors = true
    var colorTransparency: CGFloat?
    var extendBarLabels: Bool?

    var prefersExtendedBarLabels: Bool { extendBarLabels ?? true }

    var eventOpacity: CGFloat { 1 - min(1, max(0, colorTransparency ?? 0)) }

    func calendar(basedOn current: Calendar = .current) -> Calendar {
        var calendar = current
        switch weekStart {
        case .system: break
        case .sunday: calendar.firstWeekday = 1
        case .monday: calendar.firstWeekday = 2
        }
        return calendar
    }
}

struct CalendarWallpaper: Codable, Equatable {
    typealias Color = ReminderWallpaperSettings.Color

    struct Event {
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let color: Color
    }

    enum Phase: String, Codable {
        case upcoming, ongoing, ended
    }

    struct Entry: Codable, Equatable {
        let title: String
        let time: String
        let color: Color?
    }

    struct Timeline: Codable, Equatable {
        struct Mark: Codable, Equatable {
            let start: Double
            let end: Double
            let lane: Int
            let entry: Entry
            let phase: Phase
        }

        let marks: [Mark]
        let labels: [String]
        let todayColumn: Int?
    }

    private struct Block {
        let start: Double
        let end: Double
        let entry: Entry
        let phase: Phase
    }

    static let agendaLimit = 3
    static let laneCount = 3

    let layout: CalendarWallpaperSettings.Layout
    let timeline: Timeline?
    let agenda: [Entry]

    static func interval(for layout: CalendarWallpaperSettings.Layout, now: Date, calendar: Calendar) -> DateInterval {
        let component: Calendar.Component = layout == .day ? .day : .weekOfYear
        return calendar.dateInterval(of: component, for: now) ?? DateInterval(start: now, duration: 0)
    }

    static func nextBoundary(in events: [Event], settings: CalendarWallpaperSettings, now: Date,
                             calendar: Calendar) -> Date? {
        guard let today = calendar.dateInterval(of: .day, for: now), today.end > now else { return nil }
        // Midnight changes both the highlighted week column and today's agenda.
        var next = today.end
        for event in events where settings.showAllDay || !event.isAllDay {
            if event.start > now && event.start < next { next = event.start }
            if event.end > now && event.end < next { next = event.end }
        }
        return next
    }

    init(events: [Event], settings: CalendarWallpaperSettings, now: Date, calendar: Calendar) {
        layout = settings.layout
        let range = Self.interval(for: settings.layout, now: now, calendar: calendar)
        let locale = calendar.locale ?? .current
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        func label(_ date: Date, _ template: String) -> String {
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: date)
        }

        let timeRange = DateIntervalFormatter()
        timeRange.locale = locale
        timeRange.calendar = calendar
        timeRange.timeZone = calendar.timeZone
        timeRange.dateTemplate = "jm"

        func entry(_ event: Event, showTime: Bool = false) -> Entry {
            let time: String
            if !showTime {
                time = ""
            } else if event.isAllDay {
                time = String(localized: "All day")
            } else if event.end <= event.start {
                time = label(event.start, "jm")
            } else {
                time = timeRange.string(from: event.start, to: event.end)
            }
            return Entry(title: settings.showTitles ? event.title : String(localized: "Busy"),
                         time: time, color: settings.useCalendarColors ? event.color : nil)
        }

        func phase(_ event: Event) -> Phase {
            if event.start > now { return .upcoming }
            return event.end > now ? .ongoing : .ended
        }

        let today = calendar.dateInterval(of: .day, for: now) ?? range
        let ordered = events.filter { settings.showAllDay || !$0.isAllDay }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.title < $1.title
        }
        agenda = Array(ordered.lazy.filter { event in
            event.start < today.end && (event.end > now || event.start >= now)
        }.prefix(Self.agendaLimit).map { entry($0, showTime: true) })

        switch settings.layout {
        case .day:
            let timed = ordered.filter { event in
                !event.isAllDay && event.start < today.end && (event.end > today.start || event.start >= today.start)
            }
            timeline = Self.dayTimeline(timed, in: today, calendar: calendar, entry: { entry($0) },
                                        phase: phase, label: { label($0, "jm") })
        case .week:
            var week: [DateInterval] = []
            var date = range.start
            while date < range.end, let end = calendar.date(byAdding: .day, value: 1, to: date), end > date {
                week.append(DateInterval(start: date, end: end))
                date = end
            }
            let blocks = ordered.compactMap { event -> Block? in
                guard let first = week.firstIndex(where: {
                    event.start < $0.end && (event.end > $0.start || event.start >= $0.start)
                }) else { return nil }
                let last = week.lastIndex { event.end > $0.start && event.start < $0.end } ?? first
                return Block(start: Double(first) / Double(week.count), end: Double(last + 1) / Double(week.count),
                             entry: entry(event), phase: phase(event))
            }
            timeline = Timeline(marks: Self.pack(blocks), labels: week.map { label($0.start, "EEE") },
                                todayColumn: week.firstIndex { $0.start == today.start })
        }
    }

    private static func dayTimeline(_ events: [Event], in day: DateInterval, calendar: Calendar,
                                    entry: (Event) -> Entry, phase: (Event) -> Phase,
                                    label: (Date) -> String) -> Timeline? {
        guard let firstEvent = events.first else { return nil }
        let first = max(day.start, firstEvent.start)
        let last = min(day.end, events.map { max($0.start, $0.end) }.max() ?? day.end)
        let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day.start) ?? day.start
        let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: day.start) ?? day.end
        let start = min(morning, calendar.dateInterval(of: .hour, for: first)?.start ?? first)
        let lastHour = calendar.dateInterval(of: .hour, for: last)
        let roundedEnd = lastHour?.start == last ? last : (lastHour?.end ?? last)
        let end = max(evening, min(day.end, roundedEnd))
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return nil }

        let blocks = events.map { event in
            let startFraction = min(0.97, max(0, event.start.timeIntervalSince(start) / duration))
            let endFraction = min(1, max(startFraction + 0.03, event.end.timeIntervalSince(start) / duration))
            return Block(start: startFraction, end: endFraction, entry: entry(event), phase: phase(event))
        }
        let midpoint = start.addingTimeInterval(duration / 2)
        return Timeline(marks: pack(blocks), labels: [label(start), label(midpoint), label(end)], todayColumn: nil)
    }

    private static func pack(_ blocks: [Block]) -> [Timeline.Mark] {
        var laneEnds = Array(repeating: 0.0, count: laneCount)
        return blocks.sorted {
            $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start
        }.compactMap { block in
            guard let lane = laneEnds.firstIndex(where: { $0 <= block.start }) else { return nil }
            laneEnds[lane] = block.end
            return Timeline.Mark(start: block.start, end: block.end, lane: lane, entry: block.entry, phase: block.phase)
        }
    }

    static func sample(settings: CalendarWallpaperSettings, now: Date = .now,
                       calendar current: Calendar = .current) -> Self {
        let calendar = settings.calendar(basedOn: current)
        let today = calendar.startOfDay(for: now)
        let mint = Color(UIColor(red: 0.39, green: 0.84, blue: 0.72, alpha: 1))
        let lilac = Color(UIColor(red: 0.73, green: 0.63, blue: 0.99, alpha: 1))
        let red = Color(UIColor(red: 1, green: 0.26, blue: 0.31, alpha: 1))
        let yellow = Color(UIColor(red: 1, green: 0.87, blue: 0.20, alpha: 1))
        let fuchsia = Color(UIColor(red: 0.97, green: 0.32, blue: 0.78, alpha: 1))
        let blue = Color(UIColor(red: 0.49, green: 0.72, blue: 1, alpha: 1))
        let schedule: [(Int, Int, Int, String, Color)] = [
            (-5, 0, 3, String(localized: "Field trip"), red),
            (-4, 12, 1, String(localized: "Lunch with Ari"), fuchsia),
            (-2, 16, 1, String(localized: "Studio time"), lilac),
            (-1, 11, 1, String(localized: "Team catch-up"), mint),
            (-2, 0, 2, String(localized: "Design offsite"), yellow),
            (0, 9, 1, String(localized: "Coffee with Maya"), yellow),
            (0, 11, 1, String(localized: "Project review"), fuchsia),
            (0, 11, 2, String(localized: "Studio booking"), blue),
            (0, 14, 2, String(localized: "Pick up prints"), red),
            (0, 18, 2, String(localized: "Dinner with friends"), blue),
            (1, 10, 1, String(localized: "Farmers market"), red),
            (3, 17, 1, String(localized: "Pilates"), blue),
            (5, 11, 1, String(localized: "Planning"), mint),
        ]
        let events = schedule.compactMap { day, hour, duration, title, color -> Event? in
            guard let date = calendar.date(byAdding: .day, value: day, to: today),
                  let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date),
                  let end = calendar.date(byAdding: hour == 0 ? .day : .hour, value: duration, to: start) else { return nil }
            return Event(title: title, start: start, end: end, isAllDay: hour == 0, color: color)
        }
        return Self(events: events, settings: settings, now: now, calendar: calendar)
    }

    var accessibilitySummary: String {
        let agendaTitles = Set(agenda.map(\.title))
        let chartTitles = (timeline?.marks.map(\.entry.title) ?? []).filter { !agendaTitles.contains($0) }
        return (agenda.map { "\($0.title), \($0.time)" } + chartTitles).joined(separator: ". ")
    }
}

@MainActor
final class CalendarWallpaperStore {
    static let shared = CalendarWallpaperStore()
    static var authorization: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    private let eventStore = EKEventStore()

    var calendars: [EKCalendar] {
        guard Self.authorization == .fullAccess else { return [] }
        return eventStore.calendars(for: .event).sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.source.title < $1.source.title : order == .orderedAscending
        }
    }

    func requestAccess() async throws {
        if Self.authorization == .fullAccess { return }
        guard Self.authorization == .notDetermined || Self.authorization == .writeOnly,
              try await eventStore.requestFullAccessToEvents() else {
            throw ReminderProblem.calendarPermission
        }
    }

    struct Schedule {
        let wallpaper: CalendarWallpaper
        let nextBoundary: Date?
    }

    func load(settings: CalendarWallpaperSettings, now: Date = .now) throws -> CalendarWallpaper {
        try schedule(settings: settings, now: now).wallpaper
    }

    func schedule(settings: CalendarWallpaperSettings, now: Date = .now) throws -> Schedule {
        guard Self.authorization == .fullAccess else { throw ReminderProblem.calendarPermission }
        let calendar = settings.calendar()
        let range = CalendarWallpaper.interval(for: settings.layout, now: now, calendar: calendar)
        let selected = calendars.filter { settings.calendarIDs?.contains($0.calendarIdentifier) ?? true }
        let events: [EKEvent]
        if selected.isEmpty || range.duration <= 0 {
            events = []
        } else {
            let predicate = eventStore.predicateForEvents(withStart: range.start, end: range.end, calendars: selected)
            events = eventStore.events(matching: predicate).filter { $0.status != .canceled }.sorted {
                $0.calendarItemIdentifier < $1.calendarItemIdentifier
            }
        }
        let items = events.compactMap { event -> CalendarWallpaper.Event? in
            guard let start = event.startDate, let end = event.endDate else { return nil }
            let title = event.title?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
            let color = event.calendar.cgColor.map(UIColor.init(cgColor:)) ?? RemindersStyle.mint
            return CalendarWallpaper.Event(title: title.isEmpty ? String(localized: "Untitled Event") : title,
                                           start: start, end: end, isAllDay: event.isAllDay, color: .init(color))
        }
        let wallpaper = CalendarWallpaper(events: items, settings: settings, now: now, calendar: calendar)
        let boundary = CalendarWallpaper.nextBoundary(in: items, settings: settings, now: now, calendar: calendar)
        return Schedule(wallpaper: wallpaper, nextBoundary: boundary)
    }
}
