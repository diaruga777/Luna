import AppIntents
import EventKit
import OSLog

struct SetWidgetReminderCompletion: AppIntent {
    static let title: LocalizedStringResource = "Set Reminder Completion"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor private static var performing = Set<String>()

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
    @Parameter(title: "Scheduled Date") var dueDate: Date?
    @Parameter(title: "Completion Time") var completionDate: Date?

    init() {}

    init(reminderID: String, listID: String, row: Int, dueDate: Date? = nil, completionDate: Date?) {
        self.reminderID = reminderID
        self.listID = listID
        self.row = row
        self.dueDate = dueDate
        self.completionDate = completionDate
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard ReminderEventKit.authorization == .fullAccess, Self.performing.insert(reminderID).inserted else {
            return .result()
        }
        defer { Self.performing.remove(reminderID) }

        do {
            #if REMINDERS_WIDGET
            let eventStore = EKEventStore()
            let item = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
            #else
            let store = ReminderStore.shared
            let item = try? store.reminder(id: reminderID)
            #endif
            guard let item, item.calendar.calendarIdentifier == listID,
                  item.calendar.allowsContentModifications else { return .result() }

            if let completionDate {
                guard let hold = ReminderWidgetInfo.completions[reminderID], hold.stamp == completionDate else { return .result() }
                #if REMINDERS_WIDGET
                guard hold.undo.matches(item, in: eventStore) else { return .result() }
                if hold.undo.recurrence != nil {
                    guard try ReminderEventKit.undoRecurrence(hold.undo, for: item, in: eventStore) else { return .result() }
                } else {
                    try ReminderEventKit.commitCompletion(false, for: [item], in: eventStore)
                }
                #else
                guard try store.undoCompletion(reminderID, completion: hold.undo) else { return .result() }
                #endif
                ReminderWidgetInfo.record(nil, for: reminderID)
            } else {
                guard !item.isCompleted, ReminderDue(item.dueDateComponents)?.date == dueDate else { return .result() }
                #if REMINDERS_WIDGET
                let undo = try await ReminderEventKit.completeWithUndo(item, in: eventStore) {
                    try ReminderEventKit.commitCompletion(true, for: [item], in: eventStore)
                }
                #else
                let undo = try await store.completeWithUndo(reminderID)
                #endif
                ReminderWidgetInfo.record(undo.map { .init(row: row, listID: listID, undo: $0) }, for: reminderID)
            }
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
