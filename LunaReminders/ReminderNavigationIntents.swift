import AppIntents
import UIKit

@MainActor
enum ReminderIntentNavigation {
    static func home(resetNavigation: Bool = true) throws -> RemindersHomeViewController {
        let scenes = UIApplication.shared.connectedScenes
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
        guard let home = (scene?.delegate as? RemindersSceneDelegate)?.remindersHome(resetNavigation: resetNavigation) else {
            throw ReminderProblem.workspaceUnavailable
        }
        return home
    }
}

enum LunaReminderView: String, AppEnum {
    case today, scheduled, all, flagged, urgent, completed

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder View"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .today: "Today", .scheduled: "Scheduled", .all: "All",
        .flagged: "Flagged", .urgent: "Urgent", .completed: "Completed"
    ]

    var scope: ReminderScope {
        switch self {
        case .today: .today
        case .scheduled: .scheduled
        case .all: .all
        case .flagged: .flagged
        case .urgent: .urgent
        case .completed: .completed
        }
    }
}

struct OpenLunaReminderViewIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Reminder View"
    static let description = IntentDescription("Open Today, Scheduled, All, Flagged, Urgent, or Completed.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "View") var view: LunaReminderView

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$view) in Luna Reminders")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ReminderStore.shared.requireAccess()
        try ReminderIntentNavigation.home().open(view.scope)
        return .result()
    }
}

struct SearchInLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Search in Reminders"
    static let description = IntentDescription("Open Luna Reminders with matching reminders.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Search") var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search reminders for \(\.$query)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ReminderStore.shared.requireAccess()
        try ReminderIntentNavigation.home().open(.all, searching: query)
        return .result()
    }
}

struct ShowLunaQuickReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Quick Reminder"
    static let description = IntentDescription("Open a compact composer in Luna Reminders with optional text and list.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Title") var text: String?
    @Parameter(title: "List") var list: ReminderListEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Show quick reminder") {
            \.$text
            \.$list
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        try await store.requireAccess()
        if let list { _ = try store.list(id: list.id) }
        try ReminderIntentNavigation.home(resetNavigation: false).quickReminder(text: text, listID: list?.id, compact: true)
        return .result()
    }
}
