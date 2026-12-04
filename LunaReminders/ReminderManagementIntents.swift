import AppIntents
import EventKit
import UIKit

struct LunaReminderEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder"
    static let defaultQuery = LunaReminderQuery()

    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Notes") var notes: String?
    @Property(title: "List") var list: ReminderListEntity
    @Property(title: "Section") var section: ReminderSectionEntity?
    @Property(title: "Due Date") var dueDate: Date?
    @Property(title: "Is Completed") var isCompleted: Bool
    @Property(title: "Is Flagged") var isFlagged: Bool
    @Property(title: "Is Urgent") var isUrgent: Bool
    @Property(title: "Priority") var priority: Int
    @Property(title: "Tags") var tags: [String]
    @Property(title: "URL") var url: URL?

    @MainActor
    init(_ reminder: EKReminder) {
        id = reminder.calendarItemIdentifier
        title = reminder.title ?? ""
        notes = reminder.notes
        list = ReminderListEntity(reminder.calendar)
        dueDate = ReminderDue(reminder.dueDateComponents)?.date
        isCompleted = reminder.isCompleted
        let details = ReminderDetailsStore.shared.details(for: id)
        isFlagged = details.isFlagged
        isUrgent = details.alarmID != nil
        tags = details.tags
        if let id = details.sectionID, let item = try? ReminderSections.section(id: id, in: list.id) {
            section = ReminderSectionEntity(item, list: list)
        }
        priority = reminder.priority
        url = reminder.url
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(list.name)")
    }
}

struct LunaReminderQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [LunaReminderEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return identifiers.compactMap { id in
            (try? ReminderStore.shared.reminder(id: id)).map(LunaReminderEntity.init)
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [LunaReminderEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return try await ReminderStore.shared.reminders().filter {
            ($0.title ?? "").localizedStandardContains(string)
        }.map(LunaReminderEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [LunaReminderEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        let reminders = try await ReminderStore.shared.reminders().filter { !$0.isCompleted }
        return ReminderStore.shared.reminderOrder.sorted(reminders).prefix(25).map(LunaReminderEntity.init)
    }
}

struct FindLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Reminders"
    static let description = IntentDescription("Find reminders by text, list, completion, or flag.")

    @Parameter(title: "Text") var text: String?
    @Parameter(title: "List") var list: ReminderListEntity?
    @Parameter(title: "Is Completed") var isCompleted: Bool?
    @Parameter(title: "Is Flagged") var isFlagged: Bool?
    @Parameter(title: "Due On or After") var dueAfter: Date?
    @Parameter(title: "Due Before") var dueBefore: Date?
    @Parameter(title: "Tag") var tag: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Find reminders") {
            \.$text
            \.$list
            \.$isCompleted
            \.$isFlagged
            \.$dueAfter
            \.$dueBefore
            \.$tag
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[LunaReminderEntity]> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let calendar = try list.map { try store.list(id: $0.id) }
        let search = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let results = try await store.reminders(in: calendar).filter { reminder in
            if let isCompleted, reminder.isCompleted != isCompleted { return false }
            let details = ReminderDetailsStore.shared.details(for: reminder.calendarItemIdentifier)
            if let isFlagged, details.isFlagged != isFlagged { return false }
            if let tag, !details.tags.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) {
                return false
            }
            let due = ReminderDue(reminder.dueDateComponents)?.date
            if let dueAfter, due.map({ $0 >= dueAfter }) != true { return false }
            if let dueBefore, due.map({ $0 < dueBefore }) != true { return false }
            return search.isEmpty || (reminder.title ?? "").localizedStandardContains(search)
                || (reminder.notes ?? "").localizedStandardContains(search)
                || details.tags.contains { $0.localizedStandardContains(search) }
        }
        return .result(value: store.reminderOrder.sorted(results).map(LunaReminderEntity.init))
    }
}

struct GetLunaReminderListsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Reminder Lists"
    static let description = IntentDescription("Get the reminder lists available in Luna.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ReminderListEntity]> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        return .result(value: store.lists.map(ReminderListEntity.init))
    }
}

struct CreateLunaReminderListIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Reminder List"
    static let description = IntentDescription("Create a list and return it for use in another action.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    @Parameter(title: "List Name") var name: String
    @Parameter(title: "List Type", default: .standard) var kind: ReminderListKind
    @Parameter(title: "Parent Group") var group: ReminderGroupEntity?
    @Parameter(title: "Open When Run", default: false) var openWhenRun: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Create list \(\.$name) with type \(\.$kind)") {
            \.$group
            \.$openWhenRun
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ReminderListEntity> {
        if openWhenRun, systemContext.currentMode.canContinueInForeground {
            try await continueInForeground(alwaysConfirm: false)
        }
        let home = openWhenRun ? try ReminderIntentNavigation.home() : nil
        let store = ReminderStore.shared
        try await store.requireAccess()
        let parent = try group.map { try ReminderGroups.group(id: $0.id) }
        let list = try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            let list = try store.saveList(name: name, color: RemindersStyle.deepTeal.cgColor,
                                          profile: ReminderListProfile(kind: kind))
            if let parent {
                try ReminderGroups.addList(list.calendarIdentifier, to: parent)
            }
            return list
        }
        home?.open(.list(list.calendarIdentifier))
        return .result(value: ReminderListEntity(list))
    }
}

enum LunaReminderPriority: String, AppEnum {
    case none, low, medium, high

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Priority"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .none: "None", .low: "Low", .medium: "Medium", .high: "High"
    ]

    var eventKitValue: Int {
        switch self {
        case .none: 0
        case .low: 9
        case .medium: 5
        case .high: 1
        }
    }
}

enum LunaReminderDetail: String, AppEnum {
    case title, notes, dueDate, priority, completed, flagged, list, tags, url, section, urgent

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Detail"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .title: "Title", .notes: "Notes", .dueDate: "Due Date", .priority: "Priority",
        .completed: "Is Completed", .flagged: "Is Flagged", .list: "List", .tags: "Tags",
        .url: "URL", .section: "Section", .urgent: "Urgent Alarm"
    ]
}

struct EditLunaReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Edit Reminder"
    static let description = IntentDescription("Update a reminder’s details, schedule, or list.")

    @Parameter(title: "Reminder") var reminder: LunaReminderEntity
    @Parameter(title: "Title") var titleText: String?
    @Parameter(title: "Notes") var notes: String?
    @Parameter(title: "Move to List") var list: ReminderListEntity?
    @Parameter(title: "Section") var section: ReminderSectionEntity?
    @Parameter(title: "Clear Section", default: false) var clearSection: Bool
    @Parameter(title: "Due Date") var dueDate: Date?
    @Parameter(title: "Clear Due Date", default: false) var clearDueDate: Bool
    @Parameter(title: "URL") var url: URL?
    @Parameter(title: "Flagged") var flagged: Bool?
    @Parameter(title: "Urgent Alarm") var urgent: Bool?
    @Parameter(title: "Tags") var tags: [String]?
    @Parameter(title: "Priority") var priority: LunaReminderPriority?

    // Older shortcuts can still update several fields in one action.
    @Parameter(title: "Detail") var detail: LunaReminderDetail?
    @Parameter(title: "Completed", default: true) var completed: Bool

    static var parameterSummary: some ParameterSummary {
        Switch(\.$detail) {
            Case(.title) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$titleText)")
            }
            Case(.notes) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$notes)")
            }
            Case(.dueDate) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$dueDate)") {
                    \.$clearDueDate
                }
            }
            Case(.priority) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$priority)")
            }
            Case(.completed) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$completed)")
            }
            Case(.flagged) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$flagged)")
            }
            Case(.list) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$list)")
            }
            Case(.tags) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$tags)")
            }
            Case(.url) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$url)")
            }
            Case(.section) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$section)") {
                    \.$clearSection
                }
            }
            Case(.urgent) {
                Summary("Set \(\.$detail) of \(\.$reminder) to \(\.$urgent)")
            }
            DefaultCase() {
                Summary("Set \(\.$detail) of \(\.$reminder)") {
                    \.$titleText
                    \.$notes
                    \.$list
                    \.$section
                    \.$clearSection
                    \.$dueDate
                    \.$clearDueDate
                    \.$url
                    \.$flagged
                    \.$urgent
                    \.$tags
                    \.$priority
                }
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LunaReminderEntity> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        if detail == .completed {
            try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
                try store.setCompletion(reminder.id, completed: completed)
            }
            return .result(value: LunaReminderEntity(try store.reminder(id: reminder.id)))
        }

        let titleText = selected(.title, titleText)
        let notes = selected(.notes, notes)
        let dueDate = selected(.dueDate, dueDate)
        let clearDueDate = selected(.dueDate, clearDueDate) ?? false
        let priority = selected(.priority, priority)
        let flagged = selected(.flagged, flagged)
        let list = selected(.list, list)
        let tags = selected(.tags, tags)
        let url = selected(.url, url)
        let section = selected(.section, section)
        let clearSection = selected(.section, clearSection) ?? false
        let urgent = selected(.urgent, urgent)

        let current = try store.reminder(id: reminder.id)
        let detailsStore = ReminderDetailsStore.shared
        let previousDetails = detailsStore.details(for: reminder.id)
        var details = previousDetails
        if let flagged { details.isFlagged = flagged }
        if let tags { details.tags = ReminderDetails.tags(from: tags.joined(separator: ",")) }

        let currentListID = current.calendar.calendarIdentifier
        let targetListID = list?.id ?? section?.list.id ?? currentListID
        if let section, !clearSection {
            _ = try ReminderSections.section(id: section.id, in: targetListID)
            details.sectionID = section.id
        } else if clearSection || targetListID != currentListID {
            details.sectionID = nil
        }

        let updateSchedule = clearDueDate || dueDate != nil
        let currentDue = ReminderDue(current.dueDateComponents)
        let chosenDue = clearDueDate ? nil : dueDate.map { ReminderDue(date: $0, includesTime: true) }
        let nextDue = updateSchedule ? chosenDue : currentDue
        let previousAlarm = details.alarmID
        var newAlarm: UUID?
        if urgent == false || (clearDueDate && urgent != true) {
            details.alarmID = nil
        } else if urgent == true || previousAlarm != nil {
            if current.isCompleted {
                details.alarmID = previousAlarm ?? UUID()
            } else if previousAlarm == nil || updateSchedule || (titleText != nil && nextDue?.date ?? .distantPast > .now) {
                newAlarm = try await ReminderAlarms.schedule(title: titleText ?? current.title ?? "", due: nextDue)
                details.alarmID = newAlarm
            }
        }
        var savedAlarm = false
        defer { if !savedAlarm { ReminderAlarms.cancel(newAlarm) } }

        let updateReminder = titleText != nil || notes != nil || targetListID != currentListID || url != nil
            || priority != nil || updateSchedule
        let updated: EKReminder
        if updateReminder {
            let draft = ReminderDraft(title: titleText ?? current.title ?? "", notes: notes ?? current.notes ?? "",
                                      link: url ?? current.url, listID: targetListID,
                                      due: chosenDue, repeatChoice: clearDueDate ? ReminderRepeat.never : nil,
                                      priority: priority?.eventKitValue ?? current.priority)
            updated = try store.save(draft, editing: reminder.id, updateDue: updateSchedule,
                                     updateLocation: false, notify: false)
        } else {
            updated = current
        }
        var changedDetails = false
        // A committed EventKit edit still needs a refresh if saving Luna's metadata fails.
        defer {
            if updateReminder || changedDetails {
                ReminderChangeNotifications.$isIntentMutation.withValue(true) {
                    ReminderChangeNotifications.committed(.edited)
                }
            }
        }
        let id = updated.calendarItemIdentifier
        if id != reminder.id || details != previousDetails {
            try detailsStore.save(details, id: id, replacing: reminder.id)
            changedDetails = true
        }
        savedAlarm = true
        if previousAlarm != details.alarmID { ReminderAlarms.cancel(previousAlarm) }
        return .result(value: LunaReminderEntity(updated))
    }

    private func selected<Value>(_ field: LunaReminderDetail, _ value: Value?) -> Value? {
        detail == nil || detail == field ? value : nil
    }
}

struct SetLunaReminderCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Reminder Completion"
    static let description = IntentDescription("Complete a reminder or move it back to your active reminders.")

    @Parameter(title: "Reminder") var reminder: LunaReminderEntity
    @Parameter(title: "Completed", default: true) var completed: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$reminder) completion to \(\.$completed)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        try await store.requireAccess()
        try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            try store.setCompletion(reminder.id, completed: completed)
        }
        return .result()
    }
}

struct MoveLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Move Reminders"
    static let description = IntentDescription("Move reminders to a different list.")
    @Parameter(title: "Reminders") var reminders: [LunaReminderEntity]
    @Parameter(title: "List") var list: ReminderListEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Move \(\.$reminders) to \(\.$list)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        try await store.requireAccess()
        try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            try store.moveReminders(reminders.map(\.id), to: list.id)
        }
        return .result()
    }
}

struct RemoveLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove Reminders"
    static let description = IntentDescription("Delete one or more reminders returned by another action.")
    @Parameter(title: "Reminders") var reminders: [LunaReminderEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("Remove \(\.$reminders)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard !reminders.isEmpty else { return .result() }
        let store = ReminderStore.shared
        try await store.requireAccess()
        try await requestConfirmation(dialog: "Delete \(reminders.count) reminders?")
        try store.deleteReminders(reminders.map(\.id))
        return .result()
    }
}

struct OpenLunaReminderListIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Reminder List"
    static let description = IntentDescription("Show a reminder list in Luna.")
    @Parameter(title: "List") var target: ReminderListEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        try await store.requireAccess()
        _ = try store.list(id: target.id)
        try ReminderIntentNavigation.home().open(.list(target.id))
        return .result()
    }
}

struct RenameLunaReminderListIntent: AppIntent {
    static let title: LocalizedStringResource = "Edit Reminder List"
    static let description = IntentDescription("Change a reminder list’s name.")
    @Parameter(title: "List") var list: ReminderListEntity
    @Parameter(title: "Name") var name: String?
    @Parameter(title: "List Type") var kind: ReminderListKind?

    static var parameterSummary: some ParameterSummary {
        Summary("Edit \(\.$list)") {
            \.$name
            \.$kind
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ReminderListEntity> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let current = try store.list(id: list.id)
        var profile = ReminderListProfiles.profile(for: list.id)
        if let kind { profile.kind = kind }
        let renamed = try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            try store.saveList(name: name ?? current.title, color: current.cgColor ?? RemindersStyle.deepTeal.cgColor,
                               editing: list.id, profile: profile)
        }
        return .result(value: ReminderListEntity(renamed))
    }
}

struct DeleteLunaReminderListsIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Reminder Lists"
    static let description = IntentDescription("Delete lists and their reminders.")
    @Parameter(title: "Lists") var lists: [ReminderListEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("Delete \(\.$lists)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard !lists.isEmpty else { return .result() }
        let store = ReminderStore.shared
        try await store.requireAccess()
        try await requestConfirmation(dialog: "Delete \(lists.count) lists and all their reminders?")
        try await store.deleteLists(lists.map(\.id))
        return .result()
    }
}
