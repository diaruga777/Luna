import AppIntents

struct LunaReminderSettingsEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminders Settings"
    static let defaultQuery = LunaReminderSettingsQuery()

    let id = "settings"
    @Property(title: "Default List") var defaultList: ReminderListEntity?
    @Property(title: "Sort Order") var sortOrder: ReminderOrder
    @Property(title: "Change Notifications") var changeNotifications: Bool
    @Property(title: "Completion Notifications") var completionNotifications: Bool

    @MainActor
    init() {
        defaultList = ReminderStore.shared.defaultList.map(ReminderListEntity.init)
        sortOrder = ReminderStore.shared.reminderOrder
        changeNotifications = ReminderChangeNotifications.isEnabled
        completionNotifications = ReminderCompletionNotifications.shared.isEnabled
    }

    var displayRepresentation: DisplayRepresentation { "Luna Reminders Settings" }
}

struct LunaReminderSettingsQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [LunaReminderSettingsEntity] {
        guard identifiers.contains("settings"), ReminderStore.authorization == .fullAccess else { return [] }
        return [LunaReminderSettingsEntity()]
    }
}

struct GetLunaReminderSettingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Reminders Settings"
    static let description = IntentDescription("Read Luna’s default list, sort order, and automation settings.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LunaReminderSettingsEntity> {
        try await ReminderStore.shared.requireAccess()
        return .result(value: LunaReminderSettingsEntity())
    }
}

struct ChangeLunaReminderSettingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Reminders Settings"
    static let description = IntentDescription("Change Luna’s default list, sort order, or automation settings.")

    @Parameter(title: "Default List") var defaultList: ReminderListEntity?
    @Parameter(title: "Use System Default List", default: false) var useSystemDefault: Bool
    @Parameter(title: "Sort Order") var sortOrder: ReminderOrder?
    @Parameter(title: "Change Notifications") var changeNotifications: Bool?
    @Parameter(title: "Completion Notifications") var completionNotifications: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Change reminders settings") {
            \.$defaultList
            \.$useSystemDefault
            \.$sortOrder
            \.$changeNotifications
            \.$completionNotifications
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LunaReminderSettingsEntity> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        if let defaultList, !useSystemDefault {
            guard try store.list(id: defaultList.id).allowsContentModifications else { throw ReminderProblem.readOnly }
        }

        if let completionNotifications { try await ReminderCompletionNotifications.shared.setEnabled(completionNotifications) }
        if let changeNotifications { try await ReminderChangeNotifications.setEnabled(changeNotifications) }
        ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            if let sortOrder { store.reminderOrder = sortOrder }
            if useSystemDefault { store.setDefaultList(nil) }
            else if let defaultList { store.setDefaultList(defaultList.id) }
        }
        return .result(value: LunaReminderSettingsEntity())
    }
}
