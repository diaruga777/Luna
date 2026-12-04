import AlarmKit
import EventKit
import OSLog
import SwiftUI

@MainActor
enum ReminderAlarms {
    private struct Metadata: AlarmMetadata {}
    private static let manager = AlarmManager.shared
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Alarms")

    static func schedule(id: UUID = UUID(), title: String, due: ReminderDue?) async throws -> UUID {
        guard let due, due.includesTime, due.date > .now else { throw ReminderProblem.urgentNeedsFutureTime }
        if manager.authorizationState == .notDetermined { _ = try await manager.requestAuthorization() }
        guard manager.authorizationState == .authorized else { throw ReminderProblem.alarmsDenied }

        let label = LocalizedStringResource(stringLiteral: title)
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = .init(title: label)
        } else {
            alert = .init(title: label, stopButton: AlarmButton(text: "Stop", textColor: .white,
                                                               systemImageName: "stop.fill"))
        }
        let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert),
                                         metadata: Metadata(), tintColor: Color.teal)
        _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(due.date), attributes: attributes))
        return id
    }

    static func cancel(_ id: UUID?) {
        guard let id else { return }
        do {
            if try manager.alarms.contains(where: { $0.id == id }) { try manager.cancel(id: id) }
        } catch {
            log.error("Couldn’t cancel reminder alarm: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func cancelInactiveReminders(in store: ReminderStore) {
        guard ReminderStore.authorization == .fullAccess,
              manager.authorizationState == .authorized,
              let alarms = try? manager.alarms, !alarms.isEmpty else { return }
        let scheduled = Set(alarms.map(\.id))
        for (reminderID, alarmID) in ReminderDetailsStore.shared.alarmIDs where scheduled.contains(alarmID) {
            if (try? store.reminder(id: reminderID).isCompleted) != false { cancel(alarmID) }
        }
    }

    static func reopen(id: UUID, reminderID: String, title: String, due: ReminderDue?) async {
        guard let due, due.date > .now, manager.authorizationState == .authorized else { return }
        do {
            _ = try await schedule(id: id, title: title, due: due)
            let current = try? ReminderStore.shared.reminder(id: reminderID)
            if current?.isCompleted != false || ReminderDetailsStore.shared.details(for: reminderID).alarmID != id {
                cancel(id)
            }
        } catch { log.error("Couldn’t restore reminder alarm: \(error.localizedDescription, privacy: .public)") }
    }
}
