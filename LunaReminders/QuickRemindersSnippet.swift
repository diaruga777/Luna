import AppIntents
import SwiftUI

struct ShowLastWallpaperRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick Show Reminders"
    static let description = IntentDescription("Show a reminder list and check off reminders in Shortcuts.")

    @Parameter(title: "List", description: "Uses your default reminders list when left blank.")
    var list: ReminderListEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Quick show reminders") { \.$list }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let snippet = QuickRemindersSnippetIntent()
        snippet.listID = try store.list(id: list?.id).calendarIdentifier
        return .result(snippetIntent: snippet)
    }
}

struct QuickRemindersSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Quick Reminders"
    static let isDiscoverable = false

    @Parameter(title: "List Identifier") var listID: String

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        try await ReminderStore.shared.requireAccess()
        // Shortcuts can render the remote view with light traits over a dark glass container.
        let style = ReminderWallpaper.deviceScreen.traitCollection.userInterfaceStyle
        let rows = try await Self.rows(listID: listID)
        let view = QuickRemindersSnippet(rows: rows)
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
        var visible = store.reminderOrder.sorted(incomplete, now: now).filter {
            pending[$0.calendarItemIdentifier] == nil
        }
        for (id, completion) in pending.sorted(by: { $0.value.position < $1.value.position }) {
            if let reminder = try? store.reminder(id: id), reminder.calendar.calendarIdentifier == listID {
                visible.insert(reminder, at: min(completion.position, visible.count))
            }
        }
        return visible.prefix(50).enumerated().map { position, reminder in
            let id = reminder.calendarItemIdentifier
            return .init(id: id, title: reminder.title ?? "", listID: listID, position: position,
                         undoToken: pending[id]?.token, canComplete: list.allowsContentModifications)
        }
    }
}

struct SetQuickReminderCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Off Quick Reminder"
    static let isDiscoverable = false

    @Parameter(title: "Reminder Identifier") var reminderID: String
    @Parameter(title: "List Identifier") var listID: String
    @Parameter(title: "Row Position") var position: Int
    @Parameter(title: "Undo Token") var undoToken: String?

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

    init(row: QuickRemindersSnippet.Row) {
        reminderID = row.id
        listID = row.listID
        position = row.position
        undoToken = row.undoToken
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
            if try store.undoCompletion(id, completion: completion.undo) {
                Self.pending[id] = nil
            }
        } else {
            if let completion = Self.pending[id], completion.expires > .now { return .result() }
            guard let undo = try await store.completeWithUndo(id) else { return .result() }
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

        var completed: Bool { undoToken != nil }
    }

    let rows: [Row]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No reminders to complete.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            }
            ForEach(rows) { row in
                HStack(spacing: 9) {
                    Button(intent: SetQuickReminderCompletionIntent(row: row)) {
                        Image(systemName: ReminderCompletionPresentation.symbol(row.completed))
                            .font(.system(size: 21))
                            .contentTransition(.opacity)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(uiColor: RemindersStyle.accent))
                    .disabled(!row.canComplete)
                    .accessibilityLabel(row.completed ? Text("Undo completion") : Text("Mark Complete"))
                    .accessibilityValue(Text(verbatim: row.title))

                    Text(verbatim: row.title)
                        .font(.body)
                        .foregroundStyle(row.completed ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .animation(animation(duration: ReminderCompletionPresentation.animationDuration), value: row.completed)
                .transition(.modifier(active: RowClip(fraction: 0), identity: RowClip(fraction: 1)))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(animation(duration: ReminderCompletionPresentation.collapseDuration), value: rows.map(\.id))
    }

    private func animation(duration: TimeInterval) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }

    private struct RowClip: ViewModifier, Animatable {
        var fraction: CGFloat

        var animatableData: CGFloat {
            get { fraction }
            set { fraction = newValue }
        }

        func body(content: Content) -> some View {
            content.mask {
                Rectangle().scaleEffect(x: 1, y: fraction, anchor: .top)
            }
        }
    }
}
