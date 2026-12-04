import BackgroundTasks
import Foundation
import OSLog

@MainActor
enum CalendarWallpaperRefresh {
    private static var identifier: String {
        (Bundle.main.bundleIdentifier ?? "com.hsanabria.luna.reminders") + ".calendar-wallpaper-refresh"
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders",
                                    category: "CalendarRefresh")
    private static var registered = false
    private static var requestedBoundary: Date?
    private static var timer: Timer?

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

    static func schedule(at boundary: Date?) {
        if timer?.fireDate != boundary {
            timer?.invalidate()
            timer = nil
            if let boundary {
                let next = Timer(fire: boundary, interval: 0, repeats: false) { _ in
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
        guard let boundary else {
            scheduler.cancel(taskRequestWithIdentifier: identifier)
            requestedBoundary = nil
            return
        }
        guard boundary != requestedBoundary else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = boundary
        do {
            try scheduler.submit(request)
            requestedBoundary = boundary
        } catch {
            log.debug("Calendar refresh request was unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func run(_ task: BGAppRefreshTask) {
        requestedBoundary = nil
        let work = Task {
            let completed = await ReminderChangeNotifications.refreshCalendar()
            task.setTaskCompleted(success: completed && !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
