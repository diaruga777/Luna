import CoreLocation
import EventKit
import UIKit

extension Calendar {
    func advancing(_ date: Date, by value: Int, _ unit: Component = .day) -> Date {
        self.date(byAdding: unit, value: value, to: date) ?? date
    }

    func first(_ unit: Component, of date: Date) -> Date {
        dateInterval(of: unit, for: date)?.start ?? startOfDay(for: date)
    }

    func weekdayOffset(_ date: Date) -> Int {
        (component(.weekday, from: date) - firstWeekday + 7) % 7
    }

    // Use wall time so 9 AM stays at the same height on days with a clock change.
    func hourPosition(_ date: Date, on day: Date) -> CGFloat {
        if date < startOfDay(for: day) { return 0 }
        if date >= advancing(startOfDay(for: day), by: 1) { return 24 }
        return CGFloat(component(.hour, from: date)) + CGFloat(component(.minute, from: date)) / 60
    }
}

struct AgendaEntry {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: UIColor
    var location: String?
    var coordinate: CLLocationCoordinate2D?
    var notes: String?
    var url: URL?
    var isReminder = false
    var completed = false
    var reply: EKParticipantStatus?
    var organizer: String?
    var recurring = false
    var writable = false

    func matches(_ query: String) -> Bool {
        [title, location, notes, url?.absoluteString, organizer].contains { $0?.localizedStandardContains(query) == true }
    }

    static func grouped(_ entries: [Self], within range: DateInterval, calendar: Calendar) -> [Date: [Self]] {
        var result: [Date: [Self]] = [:]
        for entry in entries {
            var day = calendar.startOfDay(for: max(entry.start, range.start))
            let end = min(range.end, max(entry.start.addingTimeInterval(1), entry.end))
            while day < end {
                result[day, default: []].append(entry)
                day = calendar.advancing(day, by: 1)
            }
        }
        return result
    }

    struct Placement {
        let entry: AgendaEntry
        let lane: Int
        var count: Int
        let top: CGFloat
        let bottom: CGFloat
    }

    static func placements(_ entries: [Self], day: Date, calendar: Calendar, minimumHours: CGFloat) -> [Placement] {
        var result: [Placement] = []
        var ends: [CGFloat] = []
        var group = 0
        for entry in entries.filter({ !$0.allDay }).sorted(by: { $0.start < $1.start }) {
            let top = calendar.hourPosition(entry.start, on: day)
            let bottom = max(top + minimumHours, calendar.hourPosition(entry.end, on: day))
            if ends.allSatisfy({ $0 <= top }) {
                for index in group..<result.count { result[index].count = ends.count }
                group = result.count
                ends.removeAll(keepingCapacity: true)
            }
            let lane = ends.firstIndex { $0 <= top } ?? ends.count
            if lane == ends.count { ends.append(bottom) } else { ends[lane] = bottom }
            result.append(Placement(entry: entry, lane: lane, count: 1, top: top, bottom: bottom))
        }
        for index in group..<result.count { result[index].count = ends.count }
        return result
    }
}

// EventKit objects never leave the store that fetched them. Resolve the selected
// occurrence in the editor's store only when opening it.
private actor AgendaReader {
    private lazy var store = EKEventStore()

    func read(_ range: DateInterval, hidden: Set<String>, invitationsOnly: Bool = false) -> [AgendaEntry] {
        guard !Task.isCancelled else { return [] }
        let calendars = store.calendars(for: .event).filter { !hidden.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: calendars)
        return store.events(matching: predicate).compactMap { event in
            guard event.status != .canceled, let start = event.startDate, let end = event.endDate,
                  let id = event.eventIdentifier else { return nil }
            let attendee = event.attendees?.first(where: \.isCurrentUser)
            let isInvite = event.organizer?.isCurrentUser != true && attendee != nil
            if invitationsOnly && !isInvite { return nil }
            return AgendaEntry(id: id, title: event.title ?? String(localized: "Untitled Event"),
                               start: start, end: end, allDay: event.isAllDay,
                               color: event.calendar.cgColor.map(UIColor.init(cgColor:)) ?? .systemBlue,
                               location: event.location, coordinate: event.structuredLocation?.geoLocation?.coordinate,
                               notes: event.notes, url: event.url,
                               reply: isInvite ? attendee?.participantStatus : nil,
                               organizer: event.organizer?.name, recurring: event.hasRecurrenceRules,
                               writable: event.calendar.allowsContentModifications && !isInvite)
        }
    }
}

@MainActor
final class CalendarAgenda {
    static let didLoad = Notification.Name("CalendarAgenda.didLoad")
    let store = EKEventStore()
    private let reader = AgendaReader()
    private let defaults = UserDefaults.standard
    private var loading: Task<Void, Never>?
    private var range: DateInterval?
    private(set) var entries: [AgendaEntry] = []
    private(set) var days: [Date: [AgendaEntry]] = [:]
    var onChange: (() -> Void)?
    var onError: ((Error) -> Void)?
    var hidden: Set<String> {
        get { Set(defaults.stringArray(forKey: "agenda.hidden") ?? []) }
        set { defaults.set(Array(newValue), forKey: "agenda.hidden") }
    }
    var showReminders: Bool {
        get { !defaults.bool(forKey: "agenda.hideReminders") }
        set { defaults.set(!newValue, forKey: "agenda.hideReminders") }
    }
    var showCompleted: Bool {
        get { !defaults.bool(forKey: "agenda.hideCompleted") }
        set { defaults.set(!newValue, forKey: "agenda.hideCompleted") }
    }
    var showDeclined: Bool {
        get { defaults.bool(forKey: "agenda.showDeclined") }
        set { defaults.set(newValue, forKey: "agenda.showDeclined") }
    }

    var calendars: [EKCalendar] {
        guard CalendarWallpaperStore.authorization == .fullAccess else { return [] }
        return store.calendars(for: .event)
    }

    func items(on day: Date) -> [AgendaEntry] {
        days[Calendar.current.startOfDay(for: day)] ?? []
    }

    func event(for entry: AgendaEntry) -> EKEvent? {
        guard !entry.isReminder, CalendarWallpaperStore.authorization == .fullAccess else { return nil }
        let predicate = store.predicateForEvents(withStart: entry.start.addingTimeInterval(-1),
                                                 end: entry.start.addingTimeInterval(1), calendars: nil)
        return store.events(matching: predicate).first { $0.eventIdentifier == entry.id && $0.startDate == entry.start }
    }

    // Inbox follows the clock, even when browsing a different year or hiding a calendar.
    func upcomingInvitations() async -> [AgendaEntry] {
        guard CalendarWallpaperStore.authorization == .fullAccess else { return [] }
        let now = Date.now
        let range = DateInterval(start: now, end: Calendar.current.advancing(now, by: 2, .year))
        let invitations = await reader.read(range, hidden: [], invitationsOnly: true)
        return invitations.sorted { $0.start < $1.start }
    }

    func load(around date: Date, extended: Bool = false, force: Bool = false) {
        let calendar = Calendar.current
        let month = calendar.first(.month, of: date)
        let months = extended ? 18 : 3
        let needed = DateInterval(start: calendar.advancing(month, by: -months, .month),
                                  end: calendar.advancing(month, by: months + 1, .month))
        if !force, let range, range.start <= needed.start, range.end >= needed.end { return }
        let interval = extended ? needed : DateInterval(start: calendar.advancing(month, by: -5, .month),
                                                         end: calendar.advancing(month, by: 6, .month))
        range = interval
        loading?.cancel()
        guard CalendarWallpaperStore.authorization == .fullAccess else {
            entries = []
            days = [:]
            range = nil
            onChange?()
            NotificationCenter.default.post(name: Self.didLoad, object: store)
            return
        }
        loading = Task { [weak self, reader, hidden, showReminders, showCompleted] in
            var events = await reader.read(interval, hidden: hidden)
            guard !Task.isCancelled else { return }
            if showReminders, ReminderStore.authorization == .fullAccess {
                do {
                    let reminders = try await ReminderStore.shared.reminders()
                    guard !Task.isCancelled else { return }
                    for reminder in reminders {
                        guard let due = ReminderDue(reminder.dueDateComponents), interval.contains(due.date),
                              showCompleted || !reminder.isCompleted else { continue }
                        events.append(AgendaEntry(id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
                                                  start: due.date, end: due.date, allDay: !due.includesTime,
                                                  color: reminder.calendar.cgColor.map(UIColor.init(cgColor:)) ?? .systemBlue,
                                                  location: reminder.location, notes: reminder.notes, url: reminder.url,
                                                  isReminder: true, completed: reminder.isCompleted,
                                                  writable: reminder.calendar.allowsContentModifications))
                    }
                } catch {
                    if !Task.isCancelled { self?.onError?(error) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            events.sort { $0.start == $1.start ? $0.title < $1.title : $0.start < $1.start }
            entries = events.filter { self.showDeclined || $0.reply != .declined }
            days = AgendaEntry.grouped(entries.sorted { $0.allDay && !$1.allDay }, within: interval, calendar: calendar)
            onChange?()
            NotificationCenter.default.post(name: Self.didLoad, object: store)
        }
    }
}
