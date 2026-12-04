import Foundation
import OSLog
import UserNotifications

@MainActor
enum ReminderChangeNotifications {
    enum Operation: String {
        case created, edited, completed, reopened, moved, deleted
        case listCreated, listEdited, listDeleted, defaultListChanged, sectionChanged, groupChanged, smartListChanged
    }

    nonisolated static let title = "Luna.reminders.changed"
    static let didCommit = Notification.Name("LunaRemindersDidCommit")
    private static let key = "reminders.changeNotifications"
    private static var enablement = UUID()
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Automations")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static func setEnabled(_ enabled: Bool) async throws {
        guard enabled != isEnabled else { return }
        if enabled { try await requestNotificationAccess() }
        UserDefaults.standard.set(enabled, forKey: key)
        enablement = UUID()
        if !enabled {
            let disabledSession = enablement
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            guard enablement == disabledSession else { return }
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter {
                $0.request.content.title == title
            }.map(\.request.identifier))
        }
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
        let content = UNMutableNotificationContent()
        content.title = title
        content.interruptionLevel = .passive
        content.threadIdentifier = "luna.changes"
        content.userInfo = ["app": "reminders", "operation": operation.rawValue]
        let request = UNNotificationRequest(identifier: "luna.reminders.changed.\(UUID())", content: content, trigger: nil)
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
