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

    var isEmpty: Bool { agenda.isEmpty && (timeline?.marks.isEmpty ?? true) }

    static func interval(for layout: CalendarWallpaperSettings.Layout, now: Date, calendar: Calendar) -> DateInterval {
        let component: Calendar.Component = layout == .day ? .day : .weekOfYear
        return calendar.dateInterval(of: component, for: now) ?? DateInterval(start: now, duration: 0)
    }

    static func upcomingAgendaEnd(now: Date, calendar: Calendar) -> Date {
        let tomorrow = interval(for: .day, now: now, calendar: calendar).end
        return calendar.date(byAdding: .day, value: 7, to: tomorrow) ?? tomorrow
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
        let today = Self.interval(for: .day, now: now, calendar: calendar)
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
            let title = settings.showTitles ? event.title : String(localized: "Busy")
            let color = settings.useCalendarColors ? event.color : nil
            guard showTime else { return Entry(title: title, time: "", color: color) }

            let time: String
            if event.isAllDay {
                time = String(localized: "All day")
            } else if event.end <= event.start {
                time = label(event.start, "jm")
            } else {
                time = timeRange.string(from: event.start, to: event.end)
            }
            if event.start >= today.end {
                let date = label(event.start, "EEEdMMM")
                return Entry(title: title, time: String(localized: "\(date) · \(time)"), color: color)
            }
            return Entry(title: title, time: time, color: color)
        }

        func phase(_ event: Event) -> Phase {
            if event.start > now { return .upcoming }
            return event.end > now ? .ongoing : .ended
        }

        let ordered = events.filter { settings.showAllDay || !$0.isAllDay }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.title < $1.title
        }
        let todayAgenda = ordered.lazy.filter { event in
            event.start < today.end && (event.end > now || event.start >= now)
        }.prefix(Self.agendaLimit)
        if todayAgenda.isEmpty {
            let end = Self.upcomingAgendaEnd(now: now, calendar: calendar)
            agenda = ordered.lazy.filter { $0.start >= today.end && $0.start < end }
                .prefix(Self.agendaLimit).map { entry($0, showTime: true) }
        } else {
            agenda = todayAgenda.map { entry($0, showTime: true) }
        }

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

    var accessibilitySummary: String {
        let agendaTitles = Set(agenda.map(\.title))
        let chartTitles = (timeline?.marks.map(\.entry.title) ?? []).filter { !agendaTitles.contains($0) }
        return (agenda.map { "\($0.title), \($0.time)" } + chartTitles).joined(separator: ". ")
    }
}

@MainActor
final class CalendarWallpaperStore {
    static let shared = CalendarWallpaperStore()
    static var authorization: EKAuthorizationStatus {
        let status = EKEventStore.authorizationStatus(for: .event)
        // The status query can still report .notDetermined after the permission prompt returns.
        if status == .notDetermined, let result = shared.authorizationAfterPrompt { return result }
        shared.authorizationAfterPrompt = nil
        return status
    }

    private lazy var eventStore = EKEventStore()
    private var authorizationAfterPrompt: EKAuthorizationStatus?

    func requestAccess() async throws {
        if Self.authorization == .fullAccess { return }
        guard Self.authorization == .notDetermined else {
            throw ReminderProblem.calendarPermission
        }
        let granted = try await eventStore.requestFullAccessToEvents()
        authorizationAfterPrompt = granted ? .fullAccess : .denied
        guard granted else { throw ReminderProblem.calendarPermission }
    }

    struct CalendarChoice: Equatable {
        let id: String
        let title: String
        let account: String
        let color: CalendarWallpaper.Color
    }

    struct Schedule {
        let calendars: [CalendarChoice]
        let wallpaper: CalendarWallpaper
        let nextBoundary: Date?
    }

    func load(settings: CalendarWallpaperSettings, now: Date = .now) throws -> CalendarWallpaper {
        try schedule(settings: settings, now: now).wallpaper
    }

    func schedule(settings: CalendarWallpaperSettings, now: Date = .now) throws -> Schedule {
        guard Self.authorization == .fullAccess else { throw ReminderProblem.calendarPermission }
        // This store only reads. Discard cached calendar objects before checking for newly synced calendars.
        eventStore.reset()
        let calendars = eventStore.calendars(for: .event)
        let calendar = settings.calendar()
        let range = CalendarWallpaper.interval(for: settings.layout, now: now, calendar: calendar)
        // EventKit interprets nil as all calendars, including newly synced accounts.
        let selected = settings.calendarIDs.map { ids in calendars.filter { ids.contains($0.calendarIdentifier) } }
        let events: [EKEvent]
        if selected?.isEmpty == true || range.duration <= 0 {
            events = []
        } else {
            let end = max(range.end, CalendarWallpaper.upcomingAgendaEnd(now: now, calendar: calendar))
            let predicate = eventStore.predicateForEvents(withStart: range.start, end: end, calendars: selected)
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
        let choices = calendars.map { item in
            let color = item.cgColor.map(UIColor.init(cgColor:)) ?? RemindersStyle.mint
            return CalendarChoice(id: item.calendarIdentifier, title: item.title, account: item.source.title,
                                  color: .init(color))
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.account < $1.account : order == .orderedAscending
        }
        return Schedule(calendars: choices, wallpaper: wallpaper, nextBoundary: boundary)
    }
}
