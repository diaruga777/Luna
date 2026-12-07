import CryptoKit
import EventKit
import Foundation
import OSLog
import UserNotifications

@MainActor
enum ReminderChangeNotifications {
    enum Operation: String {
        case created, edited, completed, reopened, moved, deleted
        case listCreated, listEdited, listDeleted, defaultListChanged, sectionChanged, groupChanged, smartListChanged
        case wallpaperChanged, sortOrderChanged, externalChange, calendarChanged, calendarDailyRefresh, wordOfDayDailyRefresh
    }

    nonisolated static let title = "Luna.reminders.changed"
    nonisolated static let wordOfDayTitle = "Word of the Day Wallpaper Update"
    nonisolated static let threadIdentifier = "luna.changes"
    static let didCommit = Notification.Name("LunaRemindersDidCommit")
    private static let identifierPrefix = "luna.reminders.changed."
    private static let key = "reminders.changeNotifications"
    private static var enablement = UUID()
    private static var wallpaperUpdate: Task<Void, Never>?
    private static var externalCheck: Task<Void, Never>?
    private static var calendarCheck: Task<Void, Never>?
    private static var calendarRefresh: Task<Bool, Never>?
    private static var dailySchedule: Task<Void, Never>?
    static let dailyCalendarIdentifier = "luna.reminders.changed.calendar-daily"
    static let dailyWordOfDayIdentifier = "luna.reminders.changed.word-of-day-daily"
    private static let reminderSnapshotKey = "reminders.changeSnapshot"
    private static let calendarSnapshotKey = "reminders.calendarWallpaperSnapshot"

    private struct CalendarSnapshot: Codable {
        let configuration: Data
        let presentation: Data
        let nextEventEnd: Date?

        // Optional to read snapshots written before boundary notifications were queued.
        let capturedAt: Date?
        let coveredUntil: Date?
    }
    private static var needsBaseline = false

    private struct ReminderState: Encodable {
        let id: String
        let listID: String
        let title: String?
        let notes: String?
        let completed: Bool
        let completionDate: Date?
        let modified: Date?
        let due: DateComponents?
        let priority: Int

        init(_ reminder: EKReminder) {
            id = reminder.calendarItemIdentifier
            listID = reminder.calendar.calendarIdentifier
            title = reminder.title
            notes = reminder.notes
            completed = reminder.isCompleted
            completionDate = reminder.completionDate
            modified = reminder.lastModifiedDate
            due = reminder.dueDateComponents
            priority = reminder.priority
        }
    }

    private static func reminderFingerprint() async throws -> Data {
        let reminders = try await ReminderStore.shared.reminders()
        let states = reminders.map(ReminderState.init).sorted { $0.id < $1.id }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(states)))
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Automations")

    static var isEnabled: Bool {
        let defaults = UserDefaults.standard
        let legacyKey = "reminders.completionNotifications"
        if defaults.data(forKey: legacyKey) != nil {
            defaults.set(true, forKey: key)
            defaults.removeObject(forKey: legacyKey)
        }
        return defaults.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool, requireExplicitPermission: Bool = false) async throws {
        if enabled && (requireExplicitPermission || !isEnabled) {
            try await requestNotificationAccess(explicit: requireExplicitPermission)
        }
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        enablement = UUID()
        scheduleDailyWallpaperUpdates()
        if enabled {
            checkForExternalChanges()
        } else {
            wallpaperUpdate?.cancel()
            externalCheck?.cancel()
            calendarCheck?.cancel()
            UserDefaults.standard.removeObject(forKey: reminderSnapshotKey)
            needsBaseline = false
            let disabledSession = enablement
            await refreshCalendar()
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            guard enablement == disabledSession else { return }
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter {
                $0.request.content.threadIdentifier == threadIdentifier
            }.map(\.request.identifier))
        }
    }

    static func clearDelivered() async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let ids = delivered.filter {
            $0.request.content.threadIdentifier == threadIdentifier
        }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    static func requestNotificationAccess(explicit: Bool) async throws {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized:
            return
        case .provisional where !explicit:
            return
        case .notDetermined, .provisional:
            let options: UNAuthorizationOptions = explicit ? [.alert] : [.alert, .provisional]
            guard try await center.requestAuthorization(options: options) else {
                throw ReminderProblem.notificationsDenied
            }
            if explicit, await center.notificationSettings().authorizationStatus != .authorized {
                throw ReminderProblem.notificationsDenied
            }
        default:
            throw ReminderProblem.notificationsDenied
        }
    }

    static func committed(_ operation: Operation, notify: Bool = true) {
        NotificationCenter.default.post(name: didCommit, object: nil)
        guard isEnabled else { return }
        // EventKit reports silent writes too. Discard the stale baseline in case
        // the app exits before the debounced refresh can record the new one.
        if !notify { UserDefaults.standard.removeObject(forKey: reminderSnapshotKey) }
        needsBaseline = true
        checkForExternalChanges()
        if notify { post(operation) }
    }

    static func wallpaperDidChange() {
        guard isEnabled else { return }
        scheduleDailyWallpaperUpdates()
        checkForCalendarChanges()
        wallpaperUpdate?.cancel()
        guard ReminderWallpaperSettings.load()?.mode != .wordOfDay else { return }
        wallpaperUpdate = Task {
            // Continuous color and slider updates should trigger one render when editing pauses.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            post(.wallpaperChanged)
        }
    }

    static func checkForExternalChanges() {
        guard isEnabled else { return }
        checkForCalendarChanges()
        guard ReminderStore.authorization == .fullAccess else { return }
        externalCheck?.cancel()
        externalCheck = Task {
            // EventKit also reports Luna's own commits. Use the next fetch as their baseline.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                let snapshot = try await reminderFingerprint()
                guard !Task.isCancelled else { return }
                let defaults = UserDefaults.standard
                let previous = defaults.data(forKey: reminderSnapshotKey)
                defaults.set(snapshot, forKey: reminderSnapshotKey)
                if let previous, previous != snapshot, !needsBaseline { post(.externalChange) }
                needsBaseline = false
            } catch {
                log.error("Couldn’t check for reminder changes: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func checkForCalendarChanges(immediately: Bool = false) {
        guard isEnabled else { return }
        calendarCheck?.cancel()
        calendarCheck = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(400)) }
            await refreshCalendar()
        }
    }

    @discardableResult
    static func refreshCalendar(now: Date? = nil) async -> Bool {
        // A background refresh, an EventKit change and an app activation can overlap.
        let previous = calendarRefresh
        let refresh = Task {
            await previous?.value
            guard !Task.isCancelled else { return false }
            return await updateCalendar(now: now ?? .now)
        }
        calendarRefresh = refresh
        return await withTaskCancellationHandler {
            await refresh.value
        } onCancel: {
            refresh.cancel()
        }
    }

    private static func updateCalendar(now: Date) async -> Bool {
        let defaults = UserDefaults.standard
        let settings = ReminderWallpaperSettings.load() ?? .init()
        guard isEnabled, settings.mode == .calendar, CalendarWallpaperStore.authorization == .fullAccess else {
            CalendarWallpaperRefresh.scheduleRefill(at: nil)
            await CalendarWallpaperRefresh.cancelNotifications()
            defaults.removeObject(forKey: calendarSnapshotKey)
            return true
        }

        do {
            let session = enablement
            let options = settings.calendar ?? .init()
            let horizon = now.addingTimeInterval(CalendarWallpaperRefresh.lookahead)
            let store = CalendarWallpaperStore.shared
            let schedule = try store.schedule(settings: options, now: now, notificationHorizon: horizon)
            let coverage = await CalendarWallpaperRefresh.reconcileNotifications(
                at: schedule.notificationBoundaries, now: now, horizon: horizon, content: content(for: .calendarChanged)
            )
            guard session == enablement, !Task.isCancelled else { return false }
            CalendarWallpaperRefresh.scheduleRefill(at: coverage.refill)

            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            var style = options
            style.calendarIDs = nil
            style.colorTransparency = nil
            // Keep fingerprints and schedule metadata without storing event titles.
            let configData = try encoder.encode(style) + encoder.encode(options.calendarIDs?.sorted())
            func fingerprint(_ wallpaper: CalendarWallpaper) throws -> Data {
                Data(SHA256.hash(data: try encoder.encode(wallpaper)))
            }

            let snapshot = CalendarSnapshot(configuration: Data(SHA256.hash(data: configData)),
                                            presentation: try fingerprint(schedule.wallpaper),
                                            nextEventEnd: schedule.notificationBoundaries.first, capturedAt: now,
                                            coveredUntil: coverage.expires)
            let previous = defaults.data(forKey: calendarSnapshotKey).flatMap {
                try? JSONDecoder().decode(CalendarSnapshot.self, from: $0)
            }
            defaults.set(try encoder.encode(snapshot), forKey: calendarSnapshotKey)
            guard let previous, previous.configuration == snapshot.configuration else { return coverage.complete }

            let missedEventEnd = previous.nextEventEnd.map { end in
                end <= now && end >= (previous.coveredUntil ?? end)
            } ?? false
            // Compare at the same time to distinguish EventKit edits from the passage of time.
            let shouldNotify: Bool
            if missedEventEnd {
                shouldNotify = true
            } else if previous.presentation != snapshot.presentation, let capturedAt = previous.capturedAt {
                shouldNotify = try fingerprint(store.load(settings: options, now: capturedAt)) != previous.presentation
            } else {
                shouldNotify = false
            }
            if shouldNotify {
                let delivered = await deliver(.calendarChanged)
                return delivered && coverage.complete
            }
            return coverage.complete
        } catch {
            log.error("Couldn’t check for calendar wallpaper changes.")
            return false
        }
    }

    @discardableResult
    static func scheduleDailyWallpaperUpdates() -> Task<Void, Never> {
        let previous = dailySchedule
        let task = Task {
            await previous?.value
            let mode = ReminderWallpaperSettings.load()?.mode
            let center = UNUserNotificationCenter.current()
            let authorization = await center.notificationSettings().authorizationStatus
            let enabled = isEnabled && (authorization == .authorized || authorization == .provisional)
            let schedules: [(ReminderWallpaperSettings.ContentMode, String, Operation)] = [
                (.calendar, dailyCalendarIdentifier, .calendarDailyRefresh),
                (.wordOfDay, dailyWordOfDayIdentifier, .wordOfDayDailyRefresh)
            ]
            let obsolete = schedules.filter { !enabled || mode != $0.0 }.map { $0.1 }
            center.removePendingNotificationRequests(withIdentifiers: obsolete)
            guard enabled, let (_, identifier, operation) = schedules.first(where: { $0.0 == mode }) else { return }

            let midnight = DateComponents(hour: 0, minute: 0)
            let pending = await center.pendingNotificationRequests()
            if let trigger = pending.first(where: { $0.identifier == identifier })?.trigger as? UNCalendarNotificationTrigger,
               trigger.repeats, trigger.dateComponents == midnight { return }
            let request = UNNotificationRequest(identifier: identifier, content: content(for: operation),
                                                trigger: UNCalendarNotificationTrigger(dateMatching: midnight, repeats: true))
            do { try await center.add(request) }
            catch {
                log.error("Couldn’t schedule the midnight wallpaper update: \(error.localizedDescription, privacy: .public)")
            }
        }
        dailySchedule = task
        return task
    }

    private static func post(_ operation: Operation) {
        let session = enablement
        Task {
            guard enablement == session else { return }
            await deliver(operation)
        }
    }

    private static func content(for operation: Operation) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = operation == .wordOfDayDailyRefresh ? wordOfDayTitle : title
        content.body = "Update wallpaper"
        content.interruptionLevel = .passive
        content.threadIdentifier = threadIdentifier
        content.userInfo = ["app": "reminders", "operation": operation.rawValue]
        return content
    }

    @discardableResult
    private static func deliver(_ operation: Operation) async -> Bool {
        let request = UNNotificationRequest(identifier: identifierPrefix + UUID().uuidString,
                                            content: content(for: operation), trigger: nil)
        let center = UNUserNotificationCenter.current()
        let session = enablement
        do {
            try await center.add(request)
            if enablement != session {
                center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
                center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
            }
            return true
        } catch {
            log.error("Couldn’t post reminder change: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
