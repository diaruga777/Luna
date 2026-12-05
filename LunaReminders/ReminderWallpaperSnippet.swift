import AppIntents
import SwiftUI

struct ShowLastWallpaperRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Last Wallpaper Reminders"
    static let description = IntentDescription("Show the last wallpaper’s reminders and check them off in place.")

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        try await ReminderStore.shared.requireAccess()
        return .result(snippetIntent: LastWallpaperRemindersSnippetIntent())
    }
}

struct LastWallpaperRemindersSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Wallpaper Reminders"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        try await ReminderStore.shared.requireAccess()
        // Shortcuts can render the remote view with light traits over a dark glass container.
        let style = ReminderWallpaper.deviceScreen.traitCollection.userInterfaceStyle
        let view = WallpaperRemindersSnippet(rows: Self.rows())
            .environment(\.colorScheme, style == .dark ? .dark : .light)
        return .result(view: view)
    }

    @MainActor
    static func rows(now: Date = .now) -> [WallpaperRemindersSnippet.Row] {
        ReminderWallpaper.lastSnippetReminders.compactMap { displayed in
            guard let reminder = try? ReminderStore.shared.reminder(id: displayed.id) else { return nil }
            let completion = displayed.completion
            let pending = completion.flatMap { $0.expires > now ? $0 : nil }
            // EventKit reuses the reminder ID for the next occurrence of a repeating reminder.
            if pending == nil, reminder.isCompleted || completion?.undo.recurrence != nil { return nil }
            return .init(id: displayed.id, title: displayed.title, generationID: displayed.generationID,
                         undoToken: pending?.token, canComplete: reminder.calendar.allowsContentModifications)
        }
    }
}

struct SetWallpaperSnippetCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Off Wallpaper Reminder"
    static let isDiscoverable = false

    @Parameter(title: "Reminder Identifier") var reminderID: String
    @Parameter(title: "Wallpaper Generation") var generationID: String?
    @Parameter(title: "Undo Token") var undoToken: String?

    @MainActor private static var updating = Set<String>()

    init() {}

    init(row: WallpaperRemindersSnippet.Row) {
        reminderID = row.id
        generationID = row.generationID
        undoToken = row.undoToken
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let id = reminderID
        let generation = generationID
        guard Self.updating.insert(id).inserted else { return .result() }
        defer { Self.updating.remove(id) }

        let store = ReminderStore.shared
        try await store.requireAccess()
        guard let row = ReminderWallpaper.lastSnippetReminders.first(where: {
            $0.id == id && $0.generationID == generation
        }) else { return .result() }

        if let undoToken {
            guard let completion = row.completion, completion.token == undoToken, completion.expires > .now else {
                return .result()
            }
            let undone = try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
                try store.undoCompletion(id, completion: completion.undo)
            }
            if undone {
                try ReminderWallpaper.recordCompletion(nil, for: id, generationID: generation)
            }
        } else {
            if let completion = row.completion, completion.expires > .now || completion.undo.recurrence != nil {
                return .result()
            }
            let undo = try await ReminderChangeNotifications.$isIntentMutation.withValue(true) {
                try await ReminderCompletionNotifications.shared.completeFromIntent {
                    try await store.completeWithUndo(id)
                }
            }
            guard let undo else { return .result() }
            let interval = ReminderCompletionPresentation.undoInterval
            let completion = ReminderWallpaper.Completion(token: UUID().uuidString, undo: undo,
                                                          expires: .now.addingTimeInterval(interval))
            try ReminderWallpaper.recordCompletion(completion, for: id, generationID: generation)
            Task {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled,
                      ReminderWallpaper.lastSnippetReminders.contains(where: { $0.completion?.token == completion.token }) else {
                    return
                }
                LastWallpaperRemindersSnippetIntent.reload()
            }
        }
        return .result()
    }
}

struct WallpaperRemindersSnippet: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let generationID: String?
        let undoToken: String?
        let canComplete: Bool

        var completed: Bool { undoToken != nil }
    }

    let rows: [Row]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No wallpaper reminders to complete.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            }
            ForEach(rows) { row in
                HStack(spacing: 9) {
                    Button(intent: SetWallpaperSnippetCompletionIntent(row: row)) {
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
