import AppIntents
import SwiftUI

struct ShowLastWallpaperRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Reminder List"
    static let description = IntentDescription("Show a reminder list and check off reminders in Shortcuts.")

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
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let snippet = QuickRemindersSnippetIntent()
        snippet.listID = try store.list(id: list?.id).calendarIdentifier
        snippet.notify = notify
        return .result(snippetIntent: snippet)
    }
}

struct QuickRemindersSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Quick Reminders"
    static let isDiscoverable = false

    @Parameter(title: "List Identifier") var listID: String
    @Parameter(title: "Notify", default: true) var notify: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        try await ReminderStore.shared.requireAccess()
        // Shortcuts can render the remote view with light traits over a dark glass container.
        let style = ReminderWallpaper.deviceScreen.traitCollection.userInterfaceStyle
        let rows = try await Self.rows(listID: listID)
        let view = QuickRemindersSnippet(rows: rows, notify: notify)
            .environment(\.colorScheme, style == .dark ? .dark : .light)
        return .result(view: view)
    }

    @MainActor
    static func rows(listID: String, now: Date = .now) async throws -> [QuickRemindersSnippet.Row] {
        let store = ReminderStore.shared
        let list = try store.list(id: listID)
        let incomplete = try await store.incompleteReminders(in: list)
        let pending = SetQuickReminderCompletionIntent.pending.filter {
            $0.value.listID == listID && $0.value.expires > now
        }
        let order = store.reminderOrder
        var visible = order.sorted(incomplete, now: now).filter {
            pending[$0.calendarItemIdentifier] == nil
        }
        for (id, completion) in pending.sorted(by: { $0.value.position < $1.value.position }) {
            if let reminder = try? store.reminder(id: id), reminder.calendar.calendarIdentifier == listID {
                visible.insert(reminder, at: min(completion.position, visible.count))
            }
        }
        return visible.prefix(50).enumerated().map { position, reminder in
            let id = reminder.calendarItemIdentifier
            let above = position > 0 ? visible[position - 1] : nil
            let previousID = above.flatMap { other in
                pending[id] == nil && pending[other.calendarItemIdentifier] == nil && order.canMove(reminder, beside: other, now: now)
                    ? other.calendarItemIdentifier : nil
            }
            return .init(id: id, title: reminder.title ?? "", listID: listID, position: position,
                         undoToken: pending[id]?.token, canComplete: list.allowsContentModifications, previousID: previousID)
        }
    }
}

struct MoveQuickReminderUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Move Reminder Up"
    static let isDiscoverable = false

    @Parameter(title: "List Identifier") var listID: String
    @Parameter(title: "Reminder Identifier") var reminderID: String
    @Parameter(title: "Previous Reminder") var previousID: String
    @Parameter(title: "Notify", default: true) var notify: Bool

    init() {}

    init(row: QuickRemindersSnippet.Row, previousID: String, notify: Bool) {
        listID = row.listID
        reminderID = row.id
        self.previousID = previousID
        self.notify = notify
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let all = try await store.reminders()
        let order = store.reminderOrder
        let now = Date.now
        let items = order.sorted(all.filter { !$0.isCompleted && $0.calendar.calendarIdentifier == listID }, now: now)
        guard let index = items.firstIndex(where: { $0.calendarItemIdentifier == reminderID }), index > 0,
              items[index - 1].calendarItemIdentifier == previousID,
              order.move(reminderID, to: previousID, in: all, now: now) else { return .result() }
        ReminderChangeNotifications.committed(.sortOrderChanged, notify: notify)
        QuickRemindersSnippetIntent.reload()
        return .result()
    }
}

struct SetQuickReminderCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Off Quick Reminder"
    static let isDiscoverable = false

    @Parameter(title: "Reminder Identifier") var reminderID: String
    @Parameter(title: "List Identifier") var listID: String
    @Parameter(title: "Row Position") var position: Int
    @Parameter(title: "Undo Token") var undoToken: String?
    @Parameter(title: "Notify", default: true) var notify: Bool

    struct PendingCompletion {
        let listID: String
        let position: Int
        let token: String
        let undo: ReminderEventKit.CompletionUndo
        let expires: Date
    }

    @MainActor private(set) static var pending: [String: PendingCompletion] = [:]
    @MainActor private static var updating = Set<String>()

    init() {}

    init(row: QuickRemindersSnippet.Row, notify: Bool = true) {
        reminderID = row.id
        listID = row.listID
        position = row.position
        undoToken = row.undoToken
        self.notify = notify
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let id = reminderID
        guard Self.updating.insert(id).inserted else { return .result() }
        defer { Self.updating.remove(id) }

        let store = ReminderStore.shared
        try await store.requireAccess()
        guard let reminder = try? store.reminder(id: id), reminder.calendar.calendarIdentifier == listID else {
            return .result()
        }

        if let undoToken {
            guard let completion = Self.pending[id], completion.token == undoToken, completion.expires > .now else {
                return .result()
            }
            if try store.undoCompletion(id, completion: completion.undo, notify: notify) {
                Self.pending[id] = nil
            }
        } else {
            if let completion = Self.pending[id], completion.expires > .now { return .result() }
            guard let undo = try await store.completeWithUndo(id, notify: notify) else { return .result() }
            let interval = ReminderCompletionPresentation.undoInterval
            let completion = PendingCompletion(listID: listID, position: max(0, position), token: UUID().uuidString, undo: undo,
                                               expires: .now.addingTimeInterval(interval))
            Self.pending[id] = completion
            Task {
                try? await Task.sleep(for: .seconds(interval))
                guard Self.pending[id]?.token == completion.token else { return }
                Self.pending[id] = nil
                QuickRemindersSnippetIntent.reload()
            }
        }
        return .result()
    }
}

struct QuickRemindersSnippet: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let listID: String
        let position: Int
        let undoToken: String?
        let canComplete: Bool
        var previousID: String? = nil

        var completed: Bool { undoToken != nil }
    }

    let rows: [Row]
    let notify: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No reminders to complete.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            }
            ForEach(rows) { row in
                HStack {
                    Toggle(isOn: row.completed, intent: SetQuickReminderCompletionIntent(row: row, notify: notify)) {
                        Text(verbatim: row.title)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(QuickReminderToggleStyle())
                    .disabled(!row.canComplete)
                    .accessibilityLabel(row.completed ? Text("Undo completion") : Text("Mark Complete"))
                    .accessibilityValue(Text(verbatim: row.title))
                    Spacer(minLength: 0)
                    if let previousID = row.previousID {
                        Button(intent: MoveQuickReminderUpIntent(row: row, previousID: previousID, notify: notify)) {
                            Image(systemName: "arrow.up")
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Move Up"))
                        .accessibilityValue(Text(verbatim: row.title))
                    }
                }
                .padding(.vertical, 6)
                .transition(.identity)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transaction { transaction in
            // Shortcuts can supply an animated transaction while sizing the hosted snippet.
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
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
            .foregroundStyle(Color(uiColor: ReminderCompletionPresentation.markerColor(configuration.isOn)))

            configuration.label
                .foregroundStyle(configuration.isOn ? Color.secondary : Color.primary)
        }
    }
}
