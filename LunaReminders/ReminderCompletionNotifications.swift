import EventKit
import OSLog
import UserNotifications

@MainActor
final class ReminderCompletionNotifications {
    static let shared = ReminderCompletionNotifications(store: .shared)
    nonisolated static let title = "Luna.reminders.reminder.completed"

    private struct Completion: Codable, Hashable {
        let itemID: String
        let date: Date
    }

    private struct State: Codable {
        let id: UUID
        let enabledAt: Date
        var seen: Set<Completion> = []

        // Re-read recent completions so a delayed EventKit sync can arrive out of order.
        var scanStart: Date {
            guard let latest = seen.map(\.date).max() else { return enabledAt }
            return max(enabledAt, latest.addingTimeInterval(-24 * 60 * 60))
        }

        var notificationPrefix: String { "luna.reminders.completed.\(id.uuidString)." }
    }

    private let store: ReminderStore
    private let defaults: UserDefaults
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaReminders", category: "Automations")
    private let key = "reminders.completionNotifications"
    private var state: State?
    private var refreshing = false
    private var needsRefresh = false
    private var intentCompletionsInProgress = 0

    init(store: ReminderStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        if let data = defaults.data(forKey: key) { state = try? JSONDecoder().decode(State.self, from: data) }
    }

    var isEnabled: Bool { state != nil }

    func setEnabled(_ enabled: Bool) async throws {
        guard enabled != isEnabled else { return }
        if enabled {
            try await store.requireAccess()
            try await ReminderChangeNotifications.requestNotificationAccess()
            // EventKit records completion dates at whole-second precision.
            let start = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
            let existing = try await completions(since: start)
            guard !isEnabled else { return }
            try save(State(id: UUID(), enabledAt: start, seen: Set(existing)))
            Task { await refresh() }
        } else if let prefix = state?.notificationPrefix {
            try save(nil)
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            let delivered = await center.deliveredNotifications().map(\.request.identifier)
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.hasPrefix(prefix) })
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.hasPrefix(prefix) })
        }
    }

    func recordIntentCompletions(_ reminders: [EKReminder]) {
        recordIntentCompletions(reminders.compactMap { reminder in
            reminder.completionDate.map { Completion(itemID: reminder.calendarItemIdentifier, date: $0) }
        })
    }

    func completeFromIntent(_ complete: () async throws -> ReminderEventKit.CompletionUndo?) async throws
        -> ReminderEventKit.CompletionUndo? {
        // The completed occurrence of a repeating reminder gets a separate ID after the commit.
        // Hold notification scans until EventKit has returned that ID and it has been recorded.
        intentCompletionsInProgress += 1
        needsRefresh = true
        defer {
            intentCompletionsInProgress -= 1
            if intentCompletionsInProgress == 0 { Task { await refresh() } }
        }
        let undo = try await complete()
        if let undo, let recurrence = undo.recurrence {
            recordIntentCompletions([Completion(itemID: recurrence.historyID, date: undo.stamp)])
        }
        return undo
    }

    private func recordIntentCompletions(_ completions: [Completion]) {
        guard var nextState = state, !completions.isEmpty else { return }
        nextState.seen.formUnion(completions)
        do { try save(nextState) }
        catch { log.error("Couldn’t record Shortcut completions: \(error.localizedDescription, privacy: .public)") }
    }

    func refresh() async {
        needsRefresh = true
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        while needsRefresh, intentCompletionsInProgress == 0 {
            needsRefresh = false
            guard let state, ReminderStore.authorization == .fullAccess else { continue }
            do { try await notifyNewCompletions(for: state) }
            catch { log.error("Reminder completion check failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func notifyNewCompletions(for initialState: State) async throws {
        let authorization = await center.notificationSettings().authorizationStatus
        guard [.authorized, .provisional].contains(authorization), state?.id == initialState.id else { return }

        let completions = try await completions(since: initialState.scanStart).sorted { $0.date < $1.date }

        for completion in completions {
            guard intentCompletionsInProgress == 0, let currentState = state, currentState.id == initialState.id else { return }
            guard !currentState.seen.contains(completion) else { continue }
            let content = UNMutableNotificationContent()
            content.title = Self.title
            content.interruptionLevel = .passive
            content.threadIdentifier = ReminderChangeNotifications.threadIdentifier
            content.userInfo = ["itemID": completion.itemID, "kind": "reminder", "operation": "completed",
                                "app": "reminders", "date": completion.date.timeIntervalSince1970]
            let id = initialState.notificationPrefix + completion.itemID + "." + String(completion.date.timeIntervalSince1970)
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            guard var nextState = state, nextState.id == initialState.id else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                center.removeDeliveredNotifications(withIdentifiers: [id])
                return
            }
            nextState.seen.insert(completion)
            let scanStart = nextState.scanStart
            nextState.seen = nextState.seen.filter { $0.date >= scanStart }
            try save(nextState)
        }
    }

    private func completions(since start: Date) async throws -> [Completion] {
        let reminders = try await store.completedReminders(since: start)
        return reminders.compactMap { reminder in
            guard let date = reminder.completionDate, date >= start else { return nil }
            return Completion(itemID: reminder.calendarItemIdentifier, date: date)
        }
    }

    private func save(_ state: State?) throws {
        defaults.set(try state.map { try JSONEncoder().encode($0) }, forKey: key)
        self.state = state
    }
}
