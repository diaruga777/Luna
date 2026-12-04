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
            let color: Color?
        }

        let marks: [Mark]
        let labels: [String]
    }

    struct Day: Codable, Equatable {
        let number: String
        let weekday: String
        let isToday: Bool
        let entries: [Entry]
        let eventCount: Int
    }

    let layout: CalendarWallpaperSettings.Layout
    let heading: String
    let detail: String
    let timeline: Timeline?
    let isSample: Bool
    let days: [Day]

    static func interval(for layout: CalendarWallpaperSettings.Layout, now: Date, calendar: Calendar) -> DateInterval {
        let component: Calendar.Component
        switch layout {
        case .day: component = .day
        case .week: component = .weekOfYear
        }
        return calendar.dateInterval(of: component, for: now) ?? DateInterval(start: now, duration: 0)
    }

    init(events: [Event], settings: CalendarWallpaperSettings, now: Date, calendar: Calendar,
         isSample: Bool = false) {
        layout = settings.layout
        self.isSample = isSample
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

        switch settings.layout {
        case .day:
            heading = label(range.start, "EEEE")
            detail = label(range.start, "MMMMd")
        case .week:
            heading = String(localized: "This Week")
            let interval = DateIntervalFormatter()
            interval.locale = locale
            interval.calendar = calendar
            interval.timeZone = calendar.timeZone
            interval.dateTemplate = "MMMd"
            let lastDay = calendar.date(byAdding: .day, value: -1, to: range.end) ?? range.start
            detail = interval.string(from: range.start, to: lastDay)
        }

        let ordered = events.enumerated().filter { settings.showAllDay || !$0.element.isAllDay }.sorted {
            let first = $0.element
            let second = $1.element
            if first.isAllDay != second.isAllDay { return first.isAllDay }
            if first.start != second.start { return first.start < second.start }
            if first.end != second.end { return first.end < second.end }
            if first.title != second.title { return first.title < second.title }
            return $0.offset < $1.offset
        }.map(\.element)

        var date = range.start
        var days: [Day] = []
        while date < range.end, let end = calendar.date(byAdding: .day, value: 1, to: date), end > date {
            let matches = ordered.filter { event in
                event.start < end && (event.end > date || (event.end <= event.start && event.start >= date))
            }
            let limit = settings.layout == .week ? 2 : 8
            let entries = matches.prefix(limit).map { event in
                let time: String
                if event.isAllDay {
                    time = String(localized: "All day")
                } else if event.start < date {
                    time = event.end < end
                        ? String(localized: "Until \(label(event.end, "jm"))")
                        : String(localized: "Ongoing")
                } else {
                    time = label(event.start, "jm")
                }
                return Entry(title: settings.showTitles ? event.title : String(localized: "Busy"),
                             time: time, color: settings.useCalendarColors ? event.color : nil)
            }
            days.append(Day(number: label(date, "d"), weekday: label(date, "EEE"),
                            isToday: calendar.isDate(date, inSameDayAs: now),
                            entries: entries, eventCount: matches.count))
            date = end
        }
        self.days = days

        let timed = ordered.filter {
            !$0.isAllDay && $0.start < range.end && ($0.end > range.start || $0.start >= range.start)
        }
        if settings.layout == .day, !timed.isEmpty {
            timeline = Self.makeTimeline(timed, in: range, calendar: calendar,
                                         useCalendarColors: settings.useCalendarColors) { label($0, "jm") }
        } else {
            timeline = nil
        }
    }

    private static func makeTimeline(_ events: [Event], in day: DateInterval, calendar: Calendar,
                                     useCalendarColors: Bool, label: (Date) -> String) -> Timeline? {
        let first = max(day.start, events[0].start)
        let last = min(day.end, events.map { max($0.start, $0.end) }.max() ?? day.end)
        let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day.start) ?? day.start
        let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: day.start) ?? day.end
        let start = min(morning, calendar.dateInterval(of: .hour, for: first)?.start ?? first)
        let lastHour = calendar.dateInterval(of: .hour, for: last)
        let roundedEnd = lastHour?.start == last ? last : (lastHour?.end ?? last)
        let end = max(evening, min(day.end, roundedEnd))
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return nil }

        // Lanes keep concurrent blocks distinct. The agenda still includes events beyond the chart's capacity.
        var laneEnds = Array(repeating: 0.0, count: 3)
        let marks = events.compactMap { event -> Timeline.Mark? in
            let startFraction = min(0.98, max(0, event.start.timeIntervalSince(start) / duration))
            let endFraction = min(1, max(startFraction + 0.02, event.end.timeIntervalSince(start) / duration))
            guard let lane = laneEnds.firstIndex(where: { $0 <= startFraction }) else { return nil }
            laneEnds[lane] = endFraction
            return Timeline.Mark(start: startFraction, end: endFraction, lane: lane,
                                 color: useCalendarColors ? event.color : nil)
        }
        let midpoint = start.addingTimeInterval(duration / 2)
        return Timeline(marks: marks, labels: [label(start), label(midpoint), label(end)])
    }

    static func sample(settings: CalendarWallpaperSettings, now: Date = .now,
                       calendar current: Calendar = .current) -> Self {
        let calendar = settings.calendar(basedOn: current)
        let today = calendar.startOfDay(for: now)
        let mint = Color(UIColor(red: 0.39, green: 0.84, blue: 0.72, alpha: 1))
        let lilac = Color(UIColor(red: 0.73, green: 0.63, blue: 0.99, alpha: 1))
        let peach = Color(UIColor(red: 1, green: 0.65, blue: 0.51, alpha: 1))
        let blue = Color(UIColor(red: 0.49, green: 0.72, blue: 1, alpha: 1))
        let schedule: [(Int, Int, Int, String, Color)] = [
            (-6, 9, 1, String(localized: "Planning"), mint),
            (-4, 12, 1, String(localized: "Lunch with Ari"), peach),
            (-2, 16, 1, String(localized: "Studio time"), lilac),
            (-1, 11, 1, String(localized: "Team catch-up"), mint),
            (0, 0, 1, String(localized: "Design offsite"), lilac),
            (0, 9, 1, String(localized: "Coffee with Maya"), peach),
            (0, 11, 1, String(localized: "Project review"), mint),
            (0, 11, 2, String(localized: "Studio booking"), blue),
            (0, 14, 2, String(localized: "Pick up prints"), lilac),
            (0, 18, 2, String(localized: "Dinner with friends"), blue),
            (1, 10, 1, String(localized: "Farmers market"), peach),
            (3, 17, 1, String(localized: "Pilates"), blue),
            (5, 11, 1, String(localized: "Planning"), mint),
        ]
        let events = schedule.compactMap { day, hour, duration, title, color -> Event? in
            guard let date = calendar.date(byAdding: .day, value: day, to: today),
                  let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date),
                  let end = calendar.date(byAdding: hour == 0 ? .day : .hour, value: duration, to: start) else { return nil }
            return Event(title: title, start: start, end: end, isAllDay: hour == 0, color: color)
        }
        return Self(events: events, settings: settings, now: now, calendar: calendar, isSample: true)
    }

    var accessibilitySummary: String {
        ([heading, detail] + days.flatMap { day -> [String] in
            guard !day.entries.isEmpty else { return [] }
            let events = day.entries.map { "\($0.time) \($0.title)" }
            let count = day.eventCount - events.count
            let more = count > 0 ? [String(localized: "\(count) more")] : []
            return (layout == .week ? [day.weekday, day.number] : []) + events + more
        }).joined(separator: ", ")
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

    func load(settings: CalendarWallpaperSettings, now: Date = .now) throws -> CalendarWallpaper {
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
        return CalendarWallpaper(events: items, settings: settings, now: now, calendar: calendar)
    }
}
