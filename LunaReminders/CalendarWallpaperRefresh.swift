import BackgroundTasks
import Foundation
import OSLog
import UserNotifications

@MainActor
enum CalendarWallpaperRefresh {
    private static var identifier: String {
        (Bundle.main.bundleIdentifier ?? "com.hsanabria.luna.reminders") + ".calendar-wallpaper-refresh"
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders",
                                    category: "CalendarRefresh")
    private static var registered = false
    private static var requestedRefill: Date?
    private static var timer: Timer?
    private static let notificationPrefix = "luna.reminders.changed.calendar-boundary."
    private static let notificationLimit = 32
    static let lookahead: TimeInterval = 24 * 60 * 60

    struct Coverage {
        let expires: Date
        let refill: Date
        let complete: Bool
    }

    static func register() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let refresh = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                run(refresh)
            }
        }
        if !registered { log.error("Could not register the calendar wallpaper refresh.") }
    }

    static func reconcileNotifications(at dates: [Date], now: Date, horizon: Date,
                                       content: UNNotificationContent) async -> Coverage {
        let center = UNUserNotificationCenter.current()
        let authorization = await center.notificationSettings().authorizationStatus
        let pending = await center.pendingNotificationRequests().filter { isBoundaryNotification($0) }
        guard authorization == .authorized || authorization == .provisional else {
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier))
            return Coverage(expires: now, refill: now.addingTimeInterval(lookahead / 2), complete: false)
        }

        let desired = dates.prefix(notificationLimit)
        let existing = Set(pending.map(\.identifier))
        let identifiers = Set(desired.map(notificationIdentifier))
        let obsolete = existing.subtracting(identifiers)
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(obsolete)) }

        var firstUnscheduled = dates.dropFirst(notificationLimit).first
        var complete = true
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        for date in desired where !existing.contains(notificationIdentifier(for: date)) {
            guard !Task.isCancelled else {
                return Coverage(expires: now, refill: now.addingTimeInterval(lookahead / 2), complete: false)
            }
            let components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second],
                                                     from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: notificationIdentifier(for: date), content: content, trigger: trigger)
            do {
                try await center.add(request)
            } catch {
                firstUnscheduled = min(firstUnscheduled ?? date, date)
                complete = false
                log.error("Couldn’t schedule a calendar wallpaper update: \(error.localizedDescription, privacy: .public)")
            }
        }

        let regularRefill = now.addingTimeInterval(lookahead / 2)
        let refill = if !complete {
            now.addingTimeInterval(60)
        } else if firstUnscheduled != nil, let first = desired.first {
            min(regularRefill, first.addingTimeInterval(1))
        } else {
            regularRefill
        }
        return Coverage(expires: firstUnscheduled ?? horizon, refill: refill, complete: complete)
    }

    static func isBoundaryNotification(_ request: UNNotificationRequest) -> Bool {
        request.identifier.hasPrefix(notificationPrefix)
    }

    static func cancelNotifications() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests().filter { isBoundaryNotification($0) }.map(\.identifier)
        if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
    }

    private static func notificationIdentifier(for date: Date) -> String {
        notificationPrefix + String(Int64(date.timeIntervalSince1970))
    }

    static func scheduleRefill(at date: Date?) {
        if timer?.fireDate != date {
            timer?.invalidate()
            timer = nil
            if let date {
                let next = Timer(fire: date, interval: 0, repeats: false) { _ in
                    Task { @MainActor in
                        ReminderChangeNotifications.checkForCalendarChanges(immediately: true)
                    }
                }
                next.tolerance = 1
                RunLoop.main.add(next, forMode: .common)
                timer = next
            }
        }

        guard registered else { return }
        let scheduler = BGTaskScheduler.shared
        guard let date else {
            scheduler.cancel(taskRequestWithIdentifier: identifier)
            requestedRefill = nil
            return
        }
        // Retain an outstanding earlier opportunity when another refresh extends coverage.
        if let requestedRefill, requestedRefill <= date { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        do {
            try scheduler.submit(request)
            requestedRefill = date
        } catch {
            log.debug("Calendar refresh request was unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func run(_ task: BGAppRefreshTask) {
        requestedRefill = nil
        let work = Task {
            let completed = await ReminderChangeNotifications.refreshCalendar()
            task.setTaskCompleted(success: completed && !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
