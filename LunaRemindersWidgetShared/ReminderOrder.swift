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
        let ranked = reminders.map { (item: $0, rank: rank($0, now: now, calendar: calendar)) }
        let natural = ranked.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            switch self {
            case .automatic, .newest: return Self.newest(a.item, b.item, newReminder: newReminder, now: now)
            case .due, .priority: return Self.due(a.item, b.item)
            case .title: return Self.title(a.item, b.item)
            }
        }
        let saved = preferences.stringArray(forKey: positionsKey) ?? []
        guard !saved.isEmpty else { return natural.map(\.item) }
        var positions = [String: Int]()
        for (position, id) in saved.enumerated() { positions[id] = position }
        var result = natural.map(\.item)
        // Only permute known rows within a rank. New items and drafts keep their natural slots.
        var start = 0
        while start < natural.count {
            var end = start + 1
            while end < natural.count, natural[end].rank == natural[start].rank { end += 1 }
            let slots = (start..<end).compactMap { index in
                positions[result[index].calendarItemIdentifier].map { (index, $0) }
            }
            for (slot, source) in zip(slots, slots.sorted { $0.1 < $1.1 }) {
                result[slot.0] = natural[source.0].item
            }
            start = end
        }
        return result
    }

    private var preferences: UserDefaults { ReminderWidgetInfo.preferences ?? .standard }
    var positionsKey: String { "reminders.positions." + rawValue }

    private struct Rank: Comparable {
        let completed: Bool
        let value: Double
        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.completed != rhs.completed ? !lhs.completed : lhs.value < rhs.value
        }
    }

    private func rank(_ item: EKReminder, now: Date, calendar: Calendar) -> Rank {
        let value: Double
        switch self {
        case .automatic:
            if !item.isCompleted, let date = Self.firstScheduledDate(for: item) {
                let end = calendar.dateInterval(of: .day, for: now)?.end ?? now
                value = date < end || date <= now ? 0 : date <= now.addingTimeInterval(Self.soonWindow) ? 1 : 2
            } else { value = 2 }
        case .priority: value = item.priority == 0 ? .infinity : Double(item.priority)
        case .due: value = ReminderDue(item.dueDateComponents)?.date.timeIntervalSinceReferenceDate ?? .infinity
        case .newest, .title: value = 0
        }
        return Rank(completed: item.isCompleted, value: value)
    }

    func canMove(_ item: EKReminder, beside other: EKReminder, now: Date = .now) -> Bool {
        let calendar = Calendar.current
        return rank(item, now: now, calendar: calendar) == rank(other, now: now, calendar: calendar)
    }

    // Resolve moves against the full store, keeping the relative order of hidden rows.
    @discardableResult
    func move(_ id: String, to target: String, in reminders: [EKReminder], now: Date = .now) -> Bool {
        var items = sorted(reminders, now: now)
        guard id != target, let from = items.firstIndex(where: { $0.calendarItemIdentifier == id }),
              let to = items.firstIndex(where: { $0.calendarItemIdentifier == target }),
              canMove(items[from], beside: items[to], now: now) else { return false }
        items.insert(items.remove(at: from), at: to)
        // Avoid pinning untouched ranks or storing the entire completion history.
        var known = Set(preferences.stringArray(forKey: positionsKey) ?? [])
        known.formUnion(items[min(from, to)...max(from, to)].map(\.calendarItemIdentifier))
        let ids = items.map(\.calendarItemIdentifier).filter(known.contains)
        preferences.set(ids, forKey: positionsKey)
        return true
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
