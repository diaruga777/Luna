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
        Summary("Open \(\.$view) in Live Widget Wallpapers")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ReminderStore.shared.requireAccess()
        try ReminderIntentNavigation.home().open(view.scope)
        return .result()
    }
}
