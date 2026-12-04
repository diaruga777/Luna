import Foundation

enum ReminderWidgetInfo {
    static let kind = "LunaReminders.List"
    private static let pendingKey = "reminders.widget.pendingCompletions"
    static let defaultListKey = "reminders.defaultListID"
    static let orderKey = "reminders.order"

    static var preferences: UserDefaults? {
        (Bundle.main.object(forInfoDictionaryKey: "LunaAppGroupID") as? String).flatMap(UserDefaults.init(suiteName:))
    }

    struct Completion: Codable {
        let row: Int
        let listID: String
        let undo: ReminderEventKit.CompletionUndo
        var stamp: Date { undo.stamp }
        var expires: Date { stamp.addingTimeInterval(ReminderCompletionPresentation.undoInterval) }
    }

    static var completions: [String: Completion] {
        guard let data = preferences?.data(forKey: pendingKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Completion].self, from: data)) ?? [:]
    }

    // Keep the completion stamp briefly after expiry so an archived widget can still undo
    // while WidgetKit is waiting to switch to the entry that removes the row.
    @MainActor
    static func record(_ completion: Completion?, for id: String) {
        let cutoff = Date.now.addingTimeInterval(-60 * 60)
        var recent = completions.filter { $0.value.stamp >= cutoff }
        recent[id] = completion
        if let data = try? JSONEncoder().encode(recent) { preferences?.set(data, forKey: pendingKey) }
    }

    static func url(listID: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = Bundle.main.object(forInfoDictionaryKey: "LunaRemindersURLScheme") as? String
        components.host = "list"
        if let listID { components.queryItems = [URLQueryItem(name: "id", value: listID)] }
        return components.url
    }
}
