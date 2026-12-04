import EventKit
import Foundation
import OSLog
import UserNotifications

@MainActor
enum ReminderChangeNotifications {
    enum Operation: String {
        case created, edited, completed, reopened, moved, deleted
        case listCreated, listEdited, listDeleted, defaultListChanged, sectionChanged, groupChanged, smartListChanged
        case wallpaperChanged, sortOrderChanged, externalChange
    }

    nonisolated static let title = "Luna.reminders.changed"
    static let threadIdentifier = "luna.changes"
    static let didCommit = Notification.Name("LunaRemindersDidCommit")
    private static let identifierPrefix = "luna.reminders.changed."
    private static let key = "reminders.changeNotifications"
    private static var enablement = UUID()
    private static var wallpaperUpdate: Task<Void, Never>?
    private static var externalCheck: Task<Void, Never>?
    private static var wallpaperSnapshot: WallpaperSnapshot?
    private static var needsBaseline = true

    private struct WallpaperSnapshot: Equatable {
        let listID: String?
        let heading: String?
        let rows: [ReminderWallpaper.Row]
        let total: Int

        @MainActor
        static func load() async throws -> Self {
            let store = ReminderStore.shared
            let settings = ReminderWallpaperSettings.load() ?? .init()
            guard let calendar = try? store.list(id: settings.listID) else {
                return Self(listID: nil, heading: nil, rows: [], total: 0)
            }
            let reminders = try await store.incompleteReminders(in: calendar)
            let order = settings.order ?? store.reminderOrder
            let list = ReminderWallpaper.List(heading: calendar.title, reminders: reminders)
            let rows = list.rows(using: settings, order: order).prefix(max(0, settings.rowLimit))
            return Self(listID: calendar.calendarIdentifier,
                        heading: settings.showHeading && settings.listID != nil ? list.heading : nil,
                        rows: Array(rows), total: reminders.count)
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
        post(operation)
    }

    static func wallpaperDidChange() {
        guard isEnabled else { return }
        needsBaseline = true
        checkForExternalChanges()
        wallpaperUpdate?.cancel()
        wallpaperUpdate = Task {
            // Continuous color and slider updates should trigger one render when editing pauses.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            post(.wallpaperChanged)
        }
    }

    static func checkForExternalChanges() {
        guard isEnabled, ReminderStore.authorization == .fullAccess else { return }
        externalCheck?.cancel()
        externalCheck = Task {
            // EventKit also sends a change event for Luna's own commits. Those paths
            // already post a notification, so the next fetch establishes the new baseline.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                let snapshot = try await WallpaperSnapshot.load()
                guard !Task.isCancelled else { return }
                let changed = wallpaperSnapshot.map { $0 != snapshot } ?? false
                wallpaperSnapshot = snapshot
                if changed && !needsBaseline { post(.externalChange) }
                needsBaseline = false
            } catch {
                log.error("Couldn’t check for reminder changes: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func post(_ operation: Operation) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.interruptionLevel = .passive
        content.threadIdentifier = threadIdentifier
        content.userInfo = ["app": "reminders", "operation": operation.rawValue]
        let request = UNNotificationRequest(identifier: identifierPrefix + UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        let log = Self.log
        let session = enablement
        let id = request.identifier
        center.add(request) { error in
            if let error {
                log.error("Couldn’t post reminder change: \(error.localizedDescription, privacy: .public)")
            } else {
                Task { @MainActor in
                    guard enablement != session else { return }
                    center.removePendingNotificationRequests(withIdentifiers: [id])
                    center.removeDeliveredNotifications(withIdentifiers: [id])
                }
            }
        }
    }
}
