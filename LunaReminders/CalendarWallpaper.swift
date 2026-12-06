import EventKit
import UIKit

struct CalendarWallpaperSettings: Codable, Equatable {
    typealias Color = ReminderWallpaperSettings.Color

    enum Layout: String, CaseIterable, Codable {
        case day, threeDays, week

        var label: String {
            switch self {
            case .day: return String(localized: "Day")
            case .threeDays: return String(localized: "3 Days")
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

    enum Orientation: String, CaseIterable, Codable {
        // Keep the stored values so saved wallpapers retain their layout.
        case bars = "vertical"
        case stacks = "horizontal"

        var label: String {
            switch self {
            case .bars: return String(localized: "Bars")
            case .stacks: return String(localized: "Stacks")
            }
        }
    }

    enum TimeIndicator: String, CaseIterable, Codable {
        case startToEnd, miniClock, none

        var label: String {
            switch self {
            case .startToEnd: return String(localized: "Start to End")
            case .miniClock: return String(localized: "Mini Clock")
            case .none: return String(localized: "None")
            }
        }
    }

    struct DailyRefresh: Codable, Equatable {
        var enabled = true
        var hour = 3
        var minute = 0

        var time: DateComponents { DateComponents(hour: hour, minute: minute) }
    }

    static let defaultColors: [Color] = [
        (0x58, 0xA6, 0xFF), (0xFF, 0xA3, 0x5C), (0x43, 0xD9, 0xAD), (0xF4, 0x76, 0xAA), (0xBA, 0x97, 0xFF)
    ].map { red, green, blue in
        Color(UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
    }

    var layout = Layout.day
    var weekStart = WeekStart.system
    // nil follows all calendars, including calendars added later.
    var calendarIDs: Set<String>?
    var showAllDay = true
    var showTitles = true
    private var useCalendarColors = false // Keep the original Codable key for saved settings.
    var colorTransparency: CGFloat?
    var orientation: Orientation?
    var timeIndicator: TimeIndicator?
    var customColors: [Color]?
    var dailyRefresh: DailyRefresh?

    var resolvedOrientation: Orientation { orientation ?? .bars }
    var resolvedTimeIndicator: TimeIndicator { timeIndicator ?? .startToEnd }

    var useCustomColors: Bool {
        get { !useCalendarColors }
        set { useCalendarColors = !newValue }
    }

    var palette: [Color] {
        guard let customColors, !customColors.isEmpty else { return Self.defaultColors }
        return customColors
    }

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

        func overlaps(_ range: DateInterval) -> Bool {
            start < range.end && (end > range.start || start >= range.start)
        }
    }

    enum Phase: String, Codable {
        case upcoming, ongoing, ended

        var displayPriority: Int {
            switch self {
            case .ongoing: return 0
            case .upcoming: return 1
            case .ended: return 2
            }
        }
    }

    struct Times: Codable, Equatable {
        let start: String
        let end: String
    }

    struct ClockRange: Codable, Equatable {
        // Fractions of a 12-hour dial, starting at 12 o’clock and increasing clockwise.
        let start: Double
        let duration: Double
    }

    struct Entry: Codable, Equatable {
        let title: String
        let time: String
        let color: Color?
        var phase: Phase?
        var times: Times?
        var clockRange: ClockRange?
    }

    struct Timeline: Codable, Equatable {
        struct Mark: Codable, Equatable {
            let start: Double
            let end: Double
            let lane: Int
            let entry: Entry
            let phase: Phase
            var dayRow: Int?
        }

        let marks: [Mark]
        let labels: [String]
        let todayColumn: Int?
        var hourLabels: [String]?
    }

    private struct Block {
        let start: Double
        let end: Double
        let entry: Entry
        let phase: Phase
    }

    static let laneCount = 3
    static let barHourLabelInterval = 4

    let layout: CalendarWallpaperSettings.Layout
    let timeline: Timeline?
    let agenda: [Entry]
    let tomorrow: [Entry]
    let legend: [Entry]?

    var isEmpty: Bool { agenda.isEmpty && tomorrow.isEmpty && (timeline?.marks.isEmpty ?? true) }

    static func interval(for layout: CalendarWallpaperSettings.Layout, now: Date, calendar: Calendar) -> DateInterval {
        let empty = DateInterval(start: now, duration: 0)
        switch layout {
        case .day: return calendar.dateInterval(of: .day, for: now) ?? empty
        case .threeDays:
            let start = calendar.startOfDay(for: now)
            let end = (0..<3).reduce(start) { date, _ in
                calendar.dateInterval(of: .day, for: date)?.end ?? date
            }
            return DateInterval(start: start, end: end)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: now) ?? empty
        }
    }

    static func tomorrowEnd(now: Date, calendar: Calendar) -> Date {
        let tomorrow = interval(for: .day, now: now, calendar: calendar).end
        return calendar.dateInterval(of: .day, for: tomorrow)?.end ?? tomorrow
    }

    static func queryEnd(for layout: CalendarWallpaperSettings.Layout, range: DateInterval,
                         now: Date, calendar: Calendar) -> Date {
        switch layout {
        case .day: return tomorrowEnd(now: now, calendar: calendar)
        case .threeDays: return range.end
        case .week:
            let tomorrow = interval(for: .day, now: now, calendar: calendar).end
            return max(range.end, calendar.date(byAdding: .day, value: 7, to: tomorrow) ?? tomorrow)
        }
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

    static func notificationBoundaries(in events: [Event], settings: CalendarWallpaperSettings, now: Date,
                                       before end: Date, calendar: Calendar) -> [Date] {
        var dates = Set<Date>()
        func include(_ date: Date) {
            guard date > now else { return }
            // Calendar triggers have second precision. Never render before the actual boundary.
            let rounded = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
            if rounded < end { dates.insert(rounded) }
        }

        for event in events where settings.showAllDay || !event.isAllDay {
            include(event.start)
            include(event.end)
        }
        var day = now
        while let midnight = calendar.dateInterval(of: .day, for: day)?.end, midnight > day, midnight < end {
            include(midnight)
            day = midnight
        }
        return dates.sorted()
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

        func shortTime(_ date: Date) -> String {
            let components = calendar.dateComponents([.hour, .minute], from: date)
            let minute = components.minute ?? 0
            if locale.language.languageCode == .english {
                let hour = components.hour ?? 0
                let clockHour = (hour + 11) % 12 + 1
                let minutes = minute == 0 ? "" : String(format: ":%02d", minute)
                return "\(clockHour)\(minutes)\(hour < 12 ? "a" : "p")"
            }
            var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .hour(.defaultDigits(amPM: .narrow))
            if minute != 0 { style = style.minute(.twoDigits) }
            return style.format(date)
        }

        func dialPosition(_ date: Date) -> Double {
            let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
            let seconds = (parts.hour ?? 0) % 12 * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
            return Double(seconds) / (12 * 3600)
        }

        func clockRange(_ event: Event) -> ClockRange {
            let elapsed = event.end.timeIntervalSince(event.start)
            let offsetChange = calendar.timeZone.secondsFromGMT(for: event.end) - calendar.timeZone.secondsFromGMT(for: event.start)
            let civilDuration = elapsed + Double(offsetChange)
            // Across a repeated hour, a later event end may have an earlier clock reading.
            let duration = elapsed > 0 ? min(1, (civilDuration > 0 ? civilDuration : elapsed) / (12 * 3600)) : 0
            return ClockRange(start: dialPosition(event.start), duration: duration)
        }

        func phase(_ event: Event) -> Phase {
            if event.start > now { return .upcoming }
            return event.end > now ? .ongoing : .ended
        }

        func entry(_ event: Event, showTime: Bool = false) -> Entry {
            let title = settings.showTitles ? event.title : String(localized: "Busy")
            let color = event.color
            guard showTime else {
                var entry = Entry(title: title, time: "", color: color)
                if settings.layout != .day, settings.resolvedOrientation == .stacks, !event.isAllDay {
                    switch settings.resolvedTimeIndicator {
                    case .startToEnd:
                        entry.times = Times(start: shortTime(event.start),
                                            end: event.end > event.start ? shortTime(event.end) : "")
                    case .miniClock:
                        entry.clockRange = clockRange(event)
                    case .none:
                        break
                    }
                }
                return entry
            }

            let eventPhase = phase(event)
            let time: String
            if event.isAllDay {
                time = String(localized: "All day")
            } else if event.end <= event.start {
                time = label(event.start, "jm")
            } else if settings.layout == .day, !calendar.isDate(event.start, inSameDayAs: event.end) {
                let start = label(event.start, "jm")
                let end = label(event.end, "jm")
                time = String(localized: "\(start)–\(end)")
            } else {
                time = timeRange.string(from: event.start, to: event.end)
            }
            if settings.layout != .day, !calendar.isDate(event.start, inSameDayAs: now) {
                let date = label(event.start, "EEEdMMM")
                return Entry(title: title, time: String(localized: "\(date) · \(time)"), color: color, phase: eventPhase)
            }
            return Entry(title: title, time: time, color: color, phase: eventPhase)
        }

        let usesBars = layout != .day && settings.resolvedOrientation == .bars
        let palette = settings.palette
        let queryEnd = Self.queryEnd(for: layout, range: range, now: now, calendar: calendar)
        let queryRange = DateInterval(start: range.start, end: queryEnd)
        let ordered = events.filter { (settings.showAllDay || !$0.isAllDay) && $0.overlaps(queryRange) }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.title < $1.title
        }
        let colors = usesBars ? Self.barColors(for: ordered, settings: settings) : []
        let colored = ordered.enumerated().map { index, event in
            let color = usesBars ? colors[index] : (settings.useCustomColors ? palette[index % palette.count] : event.color)
            return Event(title: event.title, start: event.start, end: event.end, isAllDay: event.isAllDay, color: color)
        }

        switch settings.layout {
        case .day:
            legend = nil
            let todayEvents = colored.filter { $0.overlaps(today) }
            agenda = todayEvents.filter { phase($0) != .ended }.sorted { (phase($0) == .ongoing) && (phase($1) != .ongoing) }
                .map { entry($0, showTime: true) }
            tomorrow = colored.lazy.filter { $0.start >= today.end }
                .map { entry($0, showTime: true) }
            let timed = todayEvents.filter { !$0.isAllDay }
            timeline = Self.dayTimeline(timed, in: today, calendar: calendar, entry: { entry($0) },
                                        phase: phase, label: { label($0, "jm") })
        case .threeDays, .week:
            tomorrow = []
            let upcoming = colored.first { $0.start > now }
            let next = upcoming.map { [entry($0, showTime: true)] } ?? []
            var days: [DateInterval] = []
            var date = range.start
            while date < range.end, let day = calendar.dateInterval(of: .day, for: date), day.end > date {
                days.append(day)
                date = day.end
            }
            let dayLabels = days.map { label($0.start, "EEE") }
            let todayIndex = days.firstIndex { $0.start == today.start }
            let visible = colored.filter { $0.overlaps(range) }
            let prioritized = visible.sorted { phase($0).displayPriority < phase($1).displayPriority }
            if usesBars {
                legend = prioritized.filter { phase($0) != .ended }.map { entry($0, showTime: true) }
                agenda = visible.isEmpty ? next : []
                timeline = Self.barsTimeline(visible, days: days, dayLabels: dayLabels, todayIndex: todayIndex,
                                             calendar: calendar, entry: { entry($0) }, phase: phase,
                                             label: { label($0, "j") })
                return
            }
            legend = nil
            agenda = next
            var dayCounts = Array(repeating: 0, count: days.count)
            // Reserve a lane on every day the event spans before packing the selected tiles.
            let blocks = prioritized.compactMap { event -> Block? in
                guard let first = days.firstIndex(where: { event.overlaps($0) }) else { return nil }
                let last = days.lastIndex { event.end > $0.start && event.start < $0.end } ?? first
                let span = first...last
                guard span.allSatisfy({ dayCounts[$0] < Self.laneCount }) else { return nil }
                for day in span { dayCounts[day] += 1 }
                return Block(start: Double(first) / Double(days.count), end: Double(last + 1) / Double(days.count),
                             entry: entry(event), phase: phase(event))
            }
            let marks = Self.pack(blocks)
            let lanePriorities = Dictionary(grouping: marks, by: \.lane)
                .mapValues { $0.map(\.phase.displayPriority).min() ?? Phase.ended.displayPriority }
            let lanes = lanePriorities.keys.sorted {
                lanePriorities[$0, default: 0] == lanePriorities[$1, default: 0]
                    ? $0 < $1 : lanePriorities[$0, default: 0] < lanePriorities[$1, default: 0]
            }
            let sortedMarks = lanes.enumerated().flatMap { index, lane in
                marks.lazy.filter { $0.lane == lane }.map {
                    Timeline.Mark(start: $0.start, end: $0.end, lane: index, entry: $0.entry, phase: $0.phase)
                }
            }
            timeline = Timeline(marks: sortedMarks, labels: dayLabels, todayColumn: todayIndex)
        }
    }

    private static func barColors(for events: [Event], settings: CalendarWallpaperSettings) -> [Color] {
        let palette = settings.palette
        let preferred = settings.useCustomColors ? palette : events.map(\.color)
        var used = Set<Color>()
        var generatedIndex = 0
        let reserved = Set(preferred)

        return events.indices.map { index in
            if index < preferred.count, used.insert(preferred[index]).inserted {
                return preferred[index]
            }
            while true {
                // Step around the color wheel so adjacent events get different hues.
                let hue = (0.08 + Double(generatedIndex) * 0.61803398875).truncatingRemainder(dividingBy: 1)
                generatedIndex += 1
                let color = Color(UIColor(hue: hue, saturation: 0.70, brightness: 0.98, alpha: 1))
                if !reserved.contains(color), used.insert(color).inserted { return color }
            }
        }
    }

    private static func barsTimeline(_ events: [Event], days: [DateInterval], dayLabels: [String],
                                     todayIndex: Int?, calendar: Calendar, entry: (Event) -> Entry,
                                     phase: (Event) -> Phase, label: (Date) -> String) -> Timeline? {
        guard let firstDay = days.first else { return nil }

        func hour(_ date: Date, on day: DateInterval) -> Double {
            if date <= day.start { return 0 }
            if date >= day.end { return 24 }
            let time = calendar.dateComponents([.hour, .minute, .second], from: date)
            return Double(time.hour ?? 0) + Double(time.minute ?? 0) / 60 + Double(time.second ?? 0) / 3600
        }

        let dailyEvents = days.map { day in events.filter { $0.overlaps(day) } }
        let tickInterval = barHourLabelInterval
        var firstTick = 8
        var lastTick = 20
        for (day, events) in zip(days, dailyEvents) {
            for event in events where !event.isAllDay {
                firstTick = min(firstTick, Int(floor(hour(event.start, on: day) / Double(tickInterval))) * tickInterval)
                lastTick = max(lastTick, Int(ceil(hour(event.end, on: day) / Double(tickInterval))) * tickInterval)
            }
        }

        // Use civil time so an hour has the same x position on every day, including DST changes.
        let duration = Double(lastTick - firstTick)
        let marks = days.indices.flatMap { index in
            let day = days[index]
            return dailyEvents[index].map { event in
                let start = event.isAllDay ? 0 : (hour(event.start, on: day) - Double(firstTick)) / duration
                let end = event.isAllDay ? 1 : (hour(event.end, on: day) - Double(firstTick)) / duration
                let visibleStart = min(0.99, start)
                return Timeline.Mark(start: visibleStart, end: max(visibleStart + 0.01, end),
                                     lane: 0, entry: entry(event), phase: phase(event), dayRow: index)
            }
        }
        let hours = stride(from: firstTick, through: lastTick, by: tickInterval).map { hour in
            let date = calendar.date(bySettingHour: hour % 24, minute: 0, second: 0, of: firstDay.start) ?? firstDay.start
            return label(date)
        }
        return Timeline(marks: marks, labels: dayLabels, todayColumn: todayIndex, hourLabels: hours)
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
        let notificationBoundaries: [Date]
    }

    func load(settings: CalendarWallpaperSettings, now: Date = .now) throws -> CalendarWallpaper {
        try schedule(settings: settings, now: now).wallpaper
    }

    func schedule(settings: CalendarWallpaperSettings, now: Date = .now,
                  notificationHorizon: Date? = nil) throws -> Schedule {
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
            let end = CalendarWallpaper.queryEnd(for: settings.layout, range: range, now: now, calendar: calendar)
            let predicate = eventStore.predicateForEvents(withStart: range.start, end: max(end, notificationHorizon ?? end),
                                                         calendars: selected)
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
        let notificationBoundaries = notificationHorizon.map {
            CalendarWallpaper.notificationBoundaries(in: items, settings: settings, now: now, before: $0, calendar: calendar)
        } ?? []
        return Schedule(calendars: choices, wallpaper: wallpaper, nextBoundary: boundary,
                        notificationBoundaries: notificationBoundaries)
    }
}
