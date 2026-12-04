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
        case wallpaperChanged, sortOrderChanged, externalChange, calendarChanged
    }

    nonisolated static let title = "Luna.reminders.changed"
    static let threadIdentifier = "luna.changes"
    static let didCommit = Notification.Name("LunaRemindersDidCommit")
    private static let identifierPrefix = "luna.reminders.changed."
    private static let key = "reminders.changeNotifications"
    @TaskLocal static var isIntentMutation = false
    private static var enablement = UUID()
    private static var wallpaperUpdate: Task<Void, Never>?
    private static var externalCheck: Task<Void, Never>?
    private static var calendarCheck: Task<Void, Never>?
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
    private static var wallpaperSnapshot: WallpaperSnapshot?
    private static var needsBaseline = true

    private struct WallpaperSnapshot {
        struct Presentation: Equatable {
            let listID: String?
            let heading: String?
            let rows: [ReminderWallpaper.Row]
            let total: Int
        }

        let presentation: Presentation
        let knownReminderIDs: Set<String>

        @MainActor
        static func load(comparingTo previous: Self?) async throws -> (snapshot: Self, changed: Bool) {
            let store = ReminderStore.shared
            let settings = ReminderWallpaperSettings.load() ?? .init()
            let calendar = try? store.list(id: settings.listID)
            // Include completed reminders and other lists so reopening or moving a known reminder still triggers.
            let reminders = try await store.reminders()
            let knownReminderIDs = Set(reminders.map(\.calendarItemIdentifier))
            let listReminders = reminders.filter {
                !$0.isCompleted && $0.calendar.calendarIdentifier == calendar?.calendarIdentifier
            }
            let order = settings.sortOrder(fallback: store.reminderOrder)
            let now = Date.now

            func presentation(for reminders: [EKReminder]) -> Presentation {
                let list = ReminderWallpaper.List(heading: calendar?.title ?? "", reminders: reminders)
                let rows = list.rows(using: settings, order: order, now: now).prefix(max(0, settings.rowLimit))
                return Presentation(listID: calendar?.calendarIdentifier,
                                    heading: settings.showHeading && settings.listID != nil ? calendar?.title : nil,
                                    rows: Array(rows), total: reminders.count)
            }

            let current = presentation(for: listReminders)
            let snapshot = Self(presentation: current, knownReminderIDs: knownReminderIDs)
            guard let previous, previous.presentation != current else { return (snapshot, false) }
            // Ignore newly discovered reminders before applying the wallpaper's row limit.
            let knownReminders = listReminders.filter { previous.knownReminderIDs.contains($0.calendarItemIdentifier) }
            let comparable = knownReminders.count == listReminders.count ? current : presentation(for: knownReminders)
            return (snapshot, previous.presentation != comparable)
        }
    }
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Automations")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static func setEnabled(_ enabled: Bool) async throws {
        guard enabled != isEnabled else { return }
        if enabled { try await requestNotificationAccess() }
        UserDefaults.standard.set(enabled, forKey: key)
        enablement = UUID()
        if enabled {
            checkForExternalChanges()
        } else {
            wallpaperUpdate?.cancel()
            externalCheck?.cancel()
            calendarCheck?.cancel()
            CalendarWallpaperRefresh.schedule(at: nil)
            UserDefaults.standard.removeObject(forKey: calendarSnapshotKey)
            wallpaperSnapshot = nil
            needsBaseline = true
            let disabledSession = enablement
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            guard enablement == disabledSession else { return }
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter {
                $0.request.identifier.hasPrefix(identifierPrefix)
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

    static func requestNotificationAccess() async throws {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            return
        case .notDetermined:
            guard try await center.requestAuthorization(options: [.alert, .provisional]) else {
                throw ReminderProblem.notificationsDenied
            }
        default:
            throw ReminderProblem.notificationsDenied
        }
    }

    static func committed(_ operation: Operation) {
        NotificationCenter.default.post(name: didCommit, object: nil)
        if operation == .completed {
            Task { await ReminderCompletionNotifications.shared.refresh() }
        }
        guard isEnabled else { return }
        needsBaseline = true
        checkForExternalChanges()
        if !isIntentMutation { post(operation) }
    }

    static func wallpaperDidChange() {
        guard isEnabled else { return }
        needsBaseline = true
        checkForExternalChanges()
        wallpaperUpdate?.cancel()
        let settings = ReminderWallpaperSettings.load() ?? .init()
        guard settings.mode != .calendar || CalendarWallpaperStore.authorization == .fullAccess else { return }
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
                let (snapshot, changed) = try await WallpaperSnapshot.load(comparingTo: wallpaperSnapshot)
                guard !Task.isCancelled else { return }
                wallpaperSnapshot = snapshot
                if changed && !needsBaseline { post(.externalChange) }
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
            style.extendBarLabels = nil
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

    private static func post(_ operation: Operation) {
        let session = enablement
        Task {
            guard enablement == session else { return }
            await deliver(operation)
        }
    }

    @discardableResult
    private static func deliver(_ operation: Operation) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.interruptionLevel = .passive
        content.threadIdentifier = threadIdentifier
        content.userInfo = ["app": "reminders", "operation": operation.rawValue]
        let request = UNNotificationRequest(identifier: identifierPrefix + UUID().uuidString, content: content, trigger: nil)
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
