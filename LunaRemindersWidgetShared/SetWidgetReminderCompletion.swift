import AppIntents
import EventKit
import OSLog

struct SetWidgetReminderCompletion: AppIntent {
    static let title: LocalizedStringResource = "Set Reminder Completion"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    #if !REMINDERS_WIDGET
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    #endif

    @Parameter(title: "Reminder") var reminderID: String
    @Parameter(title: "List") var listID: String
    @Parameter(title: "Position") var row: Int
    @Parameter(title: "Completed") var completed: Bool
    @Parameter(title: "Completion Time") var completionDate: Date?

    init() {}

    init(reminderID: String, listID: String, row: Int, completionDate: Date?) {
        self.reminderID = reminderID
        self.listID = listID
        self.row = row
        self.completed = completionDate == nil
        self.completionDate = completionDate
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard ReminderEventKit.authorization == .fullAccess else { return .result() }

        do {
            #if REMINDERS_WIDGET
            let eventStore = EKEventStore()
            let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
            #else
            let store = ReminderStore.shared
            let reminder = try? store.reminder(id: reminderID)
            #endif
            guard let reminder, reminder.calendar.calendarIdentifier == listID,
                  reminder.calendar.allowsContentModifications, reminder.isCompleted != completed else { return .result() }
            if !completed {
                guard let completionDate, completionDate == reminder.completionDate,
                      ReminderWidgetInfo.completions[reminderID]?.stamp == completionDate else { return .result() }
            }

            #if REMINDERS_WIDGET
            try ReminderEventKit.commitCompletion(completed, for: [reminder], in: eventStore)
            let stamp = (eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder)?.completionDate
            #else
            try store.setCompletion(reminderID, completed: completed)
            let stamp = try? store.reminder(id: reminderID).completionDate
            #endif
            let hold = completed ? stamp.map { ReminderWidgetInfo.Completion(row: row, listID: listID, stamp: $0) } : nil
            ReminderWidgetInfo.record(hold, for: reminderID)
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Widgets")
                .error("Couldn’t update reminder: \(error.localizedDescription, privacy: .public)")
        }
        return .result()
    }
}

#if !REMINDERS_WIDGET
// Preserve the app-process route on iOS 26, before allowedExecutionTargets.
@available(iOSApplicationExtension, unavailable)
extension SetWidgetReminderCompletion: ForegroundContinuableIntent {}
#endif
