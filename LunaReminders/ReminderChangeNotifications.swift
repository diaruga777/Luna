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
        case wallpaperChanged, sortOrderChanged, externalChange, calendarChanged, calendarDailyRefresh
    }

    nonisolated static let title = "Luna.reminders.changed"
    static let threadIdentifier = "luna.changes"
    static let didCommit = Notification.Name("LunaRemindersDidCommit")
    private static let identifierPrefix = "luna.reminders.changed."
    private static let key = "reminders.changeNotifications"
    private static var enablement = UUID()
    private static var wallpaperUpdate: Task<Void, Never>?
    private static var externalCheck: Task<Void, Never>?
    private static var calendarCheck: Task<Void, Never>?
    private static var dailySchedule: Task<Void, Never>?
    static let dailyCalendarIdentifier = "luna.reminders.changed.calendar-daily"
    private static let reminderSnapshotKey = "reminders.changeSnapshot"
    private static let calendarSnapshotKey = "reminders.calendarWallpaperSnapshot"

    private struct CalendarSnapshot: Codable {
        let configuration: Data
        let presentation: Data
        let nextBoundary: Date?

        func shouldNotify(after previous: CalendarSnapshot?, now: Date) -> Bool {
            guard let previous, configuration == previous.configuration else { return false }
            let reachedBoundary = previous.nextBoundary.map { $0 <= now } ?? false
            return presentation != previous.presentation || reachedBoundary
        }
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
        scheduleDailyCalendarUpdate()
        if enabled {
            checkForExternalChanges()
        } else {
            wallpaperUpdate?.cancel()
            externalCheck?.cancel()
            calendarCheck?.cancel()
            CalendarWallpaperRefresh.schedule(at: nil)
            UserDefaults.standard.removeObject(forKey: calendarSnapshotKey)
            UserDefaults.standard.removeObject(forKey: reminderSnapshotKey)
            needsBaseline = false
            let disabledSession = enablement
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

    static func committed(_ operation: Operation) {
        NotificationCenter.default.post(name: didCommit, object: nil)
        guard isEnabled else { return }
        needsBaseline = true
        checkForExternalChanges()
        post(operation)
    }

    static func wallpaperDidChange() {
        guard isEnabled else { return }
        scheduleDailyCalendarUpdate()
        checkForCalendarChanges()
        wallpaperUpdate?.cancel()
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
    static func refreshCalendar(now: Date = .now) async -> Bool {
        guard !Task.isCancelled else { return false }
        let defaults = UserDefaults.standard
        let settings = ReminderWallpaperSettings.load() ?? .init()
        guard isEnabled, settings.mode == .calendar, CalendarWallpaperStore.authorization == .fullAccess else {
            CalendarWallpaperRefresh.schedule(at: nil)
            defaults.removeObject(forKey: calendarSnapshotKey)
            return true
        }
        do {
            let options = settings.calendar ?? .init()
            let schedule = try CalendarWallpaperStore.shared.schedule(settings: options, now: now)
            CalendarWallpaperRefresh.schedule(at: schedule.nextBoundary)

            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            var style = options
            style.calendarIDs = nil
            style.colorTransparency = nil
            style.dailyRefresh = nil
            // Keep fingerprints and the next wake date without storing event titles.
            let configData = try encoder.encode(style) + encoder.encode(options.calendarIDs?.sorted())
            let snapshot = CalendarSnapshot(configuration: Data(SHA256.hash(data: configData)),
                                            presentation: Data(SHA256.hash(data: try encoder.encode(schedule.wallpaper))),
                                            nextBoundary: schedule.nextBoundary)
            let previous = defaults.data(forKey: calendarSnapshotKey).flatMap {
                try? JSONDecoder().decode(CalendarSnapshot.self, from: $0)
            }
            defaults.set(try encoder.encode(snapshot), forKey: calendarSnapshotKey)
            if snapshot.shouldNotify(after: previous, now: now) {
                return await deliver(.calendarChanged)
            }
            return true
        } catch {
            log.error("Couldn’t check for calendar wallpaper changes.")
            return false
        }
    }

    @discardableResult
    static func scheduleDailyCalendarUpdate() -> Task<Void, Never> {
        // Serialize changes so a request in flight can’t overwrite a newer time or re-enable a cancelled schedule.
        let previous = dailySchedule
        let task = Task {
            await previous?.value
            let settings = ReminderWallpaperSettings.load() ?? .init()
            let refresh = settings.calendar?.dailyRefresh ?? .init()
            let center = UNUserNotificationCenter.current()
            guard isEnabled, settings.mode == .calendar, refresh.enabled else {
                center.removePendingNotificationRequests(withIdentifiers: [dailyCalendarIdentifier])
                return
            }
            let authorization = await center.notificationSettings().authorizationStatus
            guard authorization == .authorized || authorization == .provisional else {
                center.removePendingNotificationRequests(withIdentifiers: [dailyCalendarIdentifier])
                return
            }

            let pending = await center.pendingNotificationRequests()
            if let request = pending.first(where: { $0.identifier == dailyCalendarIdentifier }),
               let trigger = request.trigger as? UNCalendarNotificationTrigger,
               trigger.repeats, trigger.dateComponents.hour == refresh.hour,
               trigger.dateComponents.minute == refresh.minute { return }
            let request = UNNotificationRequest(identifier: dailyCalendarIdentifier,
                                                content: content(for: .calendarDailyRefresh),
                                                trigger: UNCalendarNotificationTrigger(dateMatching: refresh.time, repeats: true))
            do { try await center.add(request) }
            catch {
                log.error("Couldn’t schedule the daily calendar wallpaper update: \(error.localizedDescription, privacy: .public)")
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
        content.title = title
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
