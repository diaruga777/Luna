import AppIntents
import EventKit
import WidgetKit

struct WidgetReminderList: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder List"
    static let defaultQuery = WidgetReminderListQuery()

    static let defaultList = Self(id: "default", name: String(localized: "Default List"), account: nil)

    let id: String
    let name: String
    let account: String?

    var displayRepresentation: DisplayRepresentation {
        if let account { return DisplayRepresentation(title: "\(name)", subtitle: "\(account)") }
        return DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetReminderListQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetReminderList] {
        await lists().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WidgetReminderList] { await lists() }

    func defaultResult() async -> WidgetReminderList? { .defaultList }

    @MainActor
    private func lists() -> [WidgetReminderList] {
        guard ReminderEventKit.authorization == .fullAccess else { return [.defaultList] }
        return [.defaultList] + EKEventStore().calendars(for: .reminder)
            .map { WidgetReminderList(id: $0.calendarIdentifier, name: $0.title, account: $0.source.title) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct ChooseWidgetReminderList: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Reminder List"
    static let description = IntentDescription("Choose a list to show on your Home Screen.")

    @Parameter(title: "List") var list: WidgetReminderList?
}

struct ReminderWidgetRow: Identifiable {
    let id: String
    let title: String
    var dueDate: Date?
    var repeats = false
    var hold: ReminderWidgetInfo.Completion?
}

struct ReminderWidgetEntry: TimelineEntry {
    var date: Date = .now
    var listID: String?
    var title = String(localized: "Reminders")
    var rows: [ReminderWidgetRow] = []
    var count = 0
    var canComplete = false
    var message: LocalizedStringResource = "All caught up"
}

struct ReminderWidgetProvider: AppIntentTimelineProvider {
    private static let refreshInterval: TimeInterval = 30 * 60

    func placeholder(in context: Context) -> ReminderWidgetEntry {
        ReminderWidgetEntry(rows: [
            .init(id: "preview-1", title: String(localized: "Pick up groceries")),
            .init(id: "preview-2", title: String(localized: "Call the vet")),
            .init(id: "preview-3", title: String(localized: "Water the plants"), repeats: true),
            .init(id: "preview-4", title: String(localized: "Book a table")),
            .init(id: "preview-5", title: String(localized: "Return library books")),
            .init(id: "preview-6", title: String(localized: "Pack a lunch"))
        ], count: 6)
    }

    func snapshot(for configuration: ChooseWidgetReminderList, in context: Context) async -> ReminderWidgetEntry {
        if context.isPreview { return placeholder(in: context) }
        return await entries(for: configuration.list?.id)[0]
    }

    func timeline(for configuration: ChooseWidgetReminderList, in context: Context) async -> Timeline<ReminderWidgetEntry> {
        let entries = await entries(for: configuration.list?.id)
        let policy: TimelineReloadPolicy = entries.count > 1
            ? .atEnd
            : .after(entries[0].date.addingTimeInterval(Self.refreshInterval))
        return Timeline(entries: entries, policy: policy)
    }

    @MainActor
    private func entries(for selectedID: String?) async -> [ReminderWidgetEntry] {
        guard ReminderEventKit.authorization == .fullAccess else {
            return [ReminderWidgetEntry(message: "Allow Reminders access in Luna")]
        }
        let store = EKEventStore()
        let lists = store.calendars(for: .reminder)
        let preferences = ReminderWidgetInfo.preferences
        let list: EKCalendar?
        if let selectedID, selectedID != WidgetReminderList.defaultList.id {
            list = lists.first { $0.calendarIdentifier == selectedID }
        } else {
            let preferred = preferences?.string(forKey: ReminderWidgetInfo.defaultListKey)
            list = lists.first { $0.calendarIdentifier == preferred && $0.allowsContentModifications }
                ?? store.defaultCalendarForNewReminders() ?? lists.first
        }
        guard let list else { return [ReminderWidgetEntry(message: "Choose a reminder list")] }
        let listID = list.calendarIdentifier

        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        guard let reminders = await ReminderEventKit.fetch(predicate, from: store) else {
            return [ReminderWidgetEntry(listID: listID, title: list.title, message: "Couldn’t load reminders")]
        }
        let now = Date.now
        let sort = preferences?.string(forKey: ReminderWidgetInfo.orderKey).flatMap(ReminderOrder.init) ?? .automatic
        let incomplete = sort.sorted(reminders, now: now).map { row(for: $0) }
        let held = ReminderWidgetInfo.completions.compactMap { id, hold -> ReminderWidgetRow? in
            guard hold.listID == listID, hold.expires > now,
                  let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
                  reminder.calendar.calendarIdentifier == listID, hold.undo.matches(reminder, in: store) else { return nil }
            return row(for: reminder, hold: hold)
        }.sorted { ($0.hold?.row ?? 0, $0.id) < ($1.hold?.row ?? 0, $1.id) }
        let dates = [now] + Set(held.compactMap { $0.hold?.expires }).sorted()
        return dates.map { date in
            let visibleHolds = held.filter { ($0.hold?.expires ?? date) > date }
            let heldIDs = Set(visibleHolds.map(\.id))
            var rows = incomplete.filter { !heldIDs.contains($0.id) }
            let remaining = rows.count
            for item in visibleHolds {
                guard let hold = item.hold else { continue }
                rows.insert(item, at: min(max(0, hold.row), rows.count))
            }
            return ReminderWidgetEntry(date: date, listID: listID, title: list.title,
                                       rows: rows, count: remaining,
                                       canComplete: list.allowsContentModifications)
        }
    }

    @MainActor
    private func row(for reminder: EKReminder, hold: ReminderWidgetInfo.Completion? = nil) -> ReminderWidgetRow {
        ReminderWidgetRow(id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
                          dueDate: ReminderDue(reminder.dueDateComponents)?.date,
                          repeats: reminder.hasRecurrenceRules, hold: hold)
    }
}
