import EventKit

enum ReminderOrder: String, CaseIterable {
    case due, newest, title, priority

    var label: String {
        switch self {
        case .due: return String(localized: "Due Date")
        case .newest: return String(localized: "Newest First")
        case .title: return String(localized: "Title")
        case .priority: return String(localized: "Priority")
        }
    }

    func compare(_ a: EKReminder, _ b: EKReminder) -> Bool {
        switch self {
        case .due: return Self.due(a, b)
        case .newest:
            let left = a.creationDate ?? .distantPast
            let right = b.creationDate ?? .distantPast
            if left != right { return left > right }
            return Self.title(a, b)
        case .title: return Self.title(a, b)
        case .priority:
            let left = a.priority == 0 ? Int.max : a.priority
            let right = b.priority == 0 ? Int.max : b.priority
            if left != right { return left < right }
            return Self.due(a, b)
        }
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
