import AppIntents
import EventKit

enum ReminderOrder: String, CaseIterable, Codable {
    case automatic, due, newest, title, priority

    private static let soonWindow: TimeInterval = 24 * 60 * 60

    var label: String {
        switch self {
        case .automatic: return String(localized: "Due Soon, Then Newest")
        case .due: return String(localized: "Due Date")
        case .newest: return String(localized: "Newest First")
        case .title: return String(localized: "Title")
        case .priority: return String(localized: "Priority")
        }
    }

    func sorted(_ reminders: [EKReminder], now: Date = .now, calendar: Calendar = .current,
                newReminder: EKReminder? = nil) -> [EKReminder] {
        func newest(_ a: EKReminder, _ b: EKReminder) -> Bool {
            Self.newest(a, b, newReminder: newReminder, now: now)
        }
        guard self == .automatic else {
            return reminders.sorted { a, b in
                if a.isCompleted != b.isCompleted { return !a.isCompleted }
                switch self {
                case .automatic, .newest: return newest(a, b)
                case .due: return Self.due(a, b)
                case .title: return Self.title(a, b)
                case .priority:
                    let left = a.priority == 0 ? Int.max : a.priority
                    let right = b.priority == 0 ? Int.max : b.priority
                    if left != right { return left < right }
                    return Self.due(a, b)
                }
            }
        }
        let endOfToday = calendar.dateInterval(of: .day, for: now)?.end ?? now
        let soon = now.addingTimeInterval(Self.soonWindow)
        let ranked = reminders.map { reminder in
            let rank: Int
            if reminder.isCompleted {
                rank = 3
            } else if let date = Self.firstScheduledDate(for: reminder) {
                if date < endOfToday || date <= now { rank = 0 }
                else if date <= soon { rank = 1 }
                else { rank = 2 }
            } else {
                rank = 2
            }
            return (reminder: reminder, rank: rank)
        }
        return ranked.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return newest(a.reminder, b.reminder)
        }.map(\.reminder)
    }

    func nextSoonChange(for reminders: [EKReminder], after now: Date, calendar: Calendar) -> Date? {
        guard self == .automatic, let endOfToday = calendar.dateInterval(of: .day, for: now)?.end else { return nil }
        // The system's significant-time-change notification handles midnight and clock changes.
        return reminders.lazy
            .filter { !$0.isCompleted }
            .compactMap(Self.firstScheduledDate)
            .filter { $0 >= endOfToday }
            .map { $0.addingTimeInterval(-Self.soonWindow) }
            .filter { $0 > now && $0 < endOfToday }
            .min()
    }

    static func firstScheduledDate(for reminder: EKReminder) -> Date? {
        let due = ReminderDue(reminder.dueDateComponents)?.date
        let reference = due ?? ReminderDue(reminder.startDateComponents)?.date
        return scheduledAlerts(for: reminder, relativeTo: reference).reduce(due) { earliest, date in
            min(earliest ?? date, date)
        }
    }

    static func scheduledAlerts(for reminder: EKReminder, relativeTo reference: Date?) -> [Date] {
        (reminder.alarms ?? []).compactMap { alarm in
            guard alarm.structuredLocation == nil,
                  let date = alarm.absoluteDate ?? reference?.addingTimeInterval(alarm.relativeOffset),
                  date.timeIntervalSinceReferenceDate.isFinite else { return nil }
            return date
        }
    }

    private static func newest(_ a: EKReminder, _ b: EKReminder,
                               newReminder: EKReminder?, now: Date) -> Bool {
        let left = a === newReminder ? now : a.creationDate ?? .distantPast
        let right = b === newReminder ? now : b.creationDate ?? .distantPast
        if left != right { return left > right }
        return a.calendarItemIdentifier < b.calendarItemIdentifier
    }

    private static func due(_ a: EKReminder, _ b: EKReminder) -> Bool {
        let left = ReminderDue(a.dueDateComponents)?.date ?? .distantFuture
        let right = ReminderDue(b.dueDateComponents)?.date ?? .distantFuture
        if left != right { return left < right }
        return title(a, b)
    }

    private static func title(_ a: EKReminder, _ b: EKReminder) -> Bool {
        switch (a.title ?? "").localizedStandardCompare(b.title ?? "") {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a.calendarItemIdentifier < b.calendarItemIdentifier
        }
    }
}

extension ReminderOrder: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Sort Order"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .automatic: "Due Soon, Then Newest", .due: "Due Date", .newest: "Newest First",
        .title: "Title", .priority: "Priority"
    ]
}
