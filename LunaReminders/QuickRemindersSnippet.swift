import AppIntents
import SwiftUI

enum QuickReminderResult: String, AppEnum {
    case done = "Done"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder List Result"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .done: "Done"
    ]
}

struct ShowLastWallpaperRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Reminder List"
    static let description = IntentDescription("Check off reminders and return when you are done.")

    @Parameter(title: "List", description: "Uses your default reminders list when left blank.")
    var list: ReminderListEntity?

    @Parameter(title: "Notify", default: true) var notify: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Show reminder list") {
            \.$list
            \.$notify
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<QuickReminderResult> {
        let session = try await makeSession()
        let snippet = QuickRemindersSnippetIntent()
        snippet.sessionID = session.id
        let result = try await session.present {
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "Done", acceptAlternatives: [],
                                    denyLabel: "Cancel", denyAlternatives: []),
                snippetIntent: snippet
            )
        }
        return .result(value: result)
    }

    @MainActor
    func makeSession() async throws -> QuickReminderSession {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let calendar = try store.list(id: list?.id)
        let items = try await store.incompleteReminders(in: calendar)
        let rows = store.reminderOrder.sorted(items).prefix(50).map {
            QuickRemindersSnippet.Row(id: $0.calendarItemIdentifier, title: $0.title ?? "",
                                       canComplete: calendar.allowsContentModifications)
        }
        return QuickReminderSession(listID: calendar.calendarIdentifier, rows: rows,
                                    notify: notify)
    }
}

// Shortcuts performs the snippet again after each button tap. Keep one ordered
// snapshot per presentation so even recurring reminders stay in their original slot.
@MainActor
final class QuickReminderSession {
    private(set) static var active: [String: QuickReminderSession] = [:]
    private static var updating = Set<String>()
    let id = UUID().uuidString
    let listID: String
    let notify: Bool
    private(set) var rows: [QuickRemindersSnippet.Row]

    init(listID: String, rows: [QuickRemindersSnippet.Row], notify: Bool) {
        self.listID = listID
        self.rows = rows
        self.notify = notify
    }

    func present(_ confirm: @MainActor () async throws -> QuickReminderResult) async throws -> QuickReminderResult {
        Self.active[id] = self
        defer { Self.active[id] = nil }
        return try await confirm()
    }

    func toggle(_ reminderID: String, token: String?) async throws {
        guard let index = rows.firstIndex(where: { $0.id == reminderID }),
              rows[index].canComplete, rows[index].undoToken == token,
              Self.updating.insert(reminderID).inserted else { return }
        defer { Self.updating.remove(reminderID) }
        let store = ReminderStore.shared
        try await store.requireAccess()
        guard Self.active[id] != nil, let reminder = try? store.reminder(id: reminderID),
              reminder.calendar.calendarIdentifier == listID else { return }

        if let undo = rows[index].undo {
            if try store.undoCompletion(reminderID, completion: undo, notify: notify) {
                rows[index].undo = nil
                rows[index].undoToken = nil
            }
        } else if let undo = try await store.completeWithUndo(reminderID, notify: notify) {
            rows[index].undo = undo
            rows[index].undoToken = UUID().uuidString
        }
    }
}

struct QuickRemindersSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Quick Reminders"
    static let isDiscoverable = false

    @Parameter(title: "Session") var sessionID: String

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView & ReturnsValue<QuickReminderResult> {
        guard let session = QuickReminderSession.active[sessionID] else { throw CancellationError() }
        let view = QuickRemindersSnippet(rows: session.rows, sessionID: sessionID)
        return .result(value: QuickReminderResult.done, view: view)
    }
}

struct SetQuickReminderCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Off Quick Reminder"
    static let isDiscoverable = false

    @Parameter(title: "Session") var sessionID: String
    @Parameter(title: "Reminder Identifier") var reminderID: String
    @Parameter(title: "Undo Token") var undoToken: String?

    init() {}

    init(row: QuickRemindersSnippet.Row, sessionID: String) {
        reminderID = row.id
        self.sessionID = sessionID
        undoToken = row.undoToken
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await QuickReminderSession.active[sessionID]?.toggle(reminderID, token: undoToken)
        return .result()
    }
}

struct QuickRemindersSnippet: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let canComplete: Bool
        var undoToken: String?
        var undo: ReminderEventKit.CompletionUndo?
        var completed: Bool { undoToken != nil }
    }

    let rows: [Row]
    let sessionID: String

    var body: some View {
        checklist
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .padding(.leading, 14)
            .padding(.trailing, 22)
            .background {
                // Shortcuts may supply light view traits even over dark glass.
                if ReminderWallpaper.deviceScreen.traitCollection.userInterfaceStyle != .dark {
                    RoundedRectangle(cornerRadius: 20).fill(.black.opacity(0.72))
                }
            }
            .transaction {
                $0.disablesAnimations = true
                $0.animation = nil
            }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No reminders to complete.").padding(.vertical, 14)
            }
            ForEach(rows) { row in
                Toggle(isOn: row.completed, intent: SetQuickReminderCompletionIntent(row: row, sessionID: sessionID)) {
                    Text(verbatim: row.title)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(QuickReminderToggleStyle())
                .disabled(!row.canComplete)
                .accessibilityLabel(row.completed ? Text("Undo completion") : Text("Mark Complete"))
                .accessibilityValue(Text(verbatim: row.title))
                .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct QuickReminderToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 9) {
            Button {
                configuration.isOn.toggle()
            } label: {
                Image(systemName: ReminderCompletionPresentation.symbol(configuration.isOn))
                    .font(.system(size: 21))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            configuration.label
        }
    }
}
