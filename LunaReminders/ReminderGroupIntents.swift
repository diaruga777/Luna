import AppIntents

struct ReminderGroupEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Group"
    static let defaultQuery = ReminderGroupQuery()

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Lists") var lists: [ReminderListEntity]

    @MainActor
    init(_ group: ReminderGroup) {
        id = group.id
        name = group.name
        lists = group.listIDs.compactMap { id in
            (try? ReminderStore.shared.list(id: id)).map(ReminderListEntity.init)
        }
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ReminderGroupQuery: EntityStringQuery {
    @MainActor
    private func availableGroups() -> [ReminderGroupEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return ReminderGroups.all.map(ReminderGroupEntity.init)
    }

    func entities(for identifiers: [String]) async throws -> [ReminderGroupEntity] {
        await availableGroups().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ReminderGroupEntity] {
        await availableGroups().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ReminderGroupEntity] { await availableGroups() }
}

struct CreateLunaReminderGroupIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Reminder Group"
    static let description = IntentDescription("Group related reminder lists.")
    @Parameter(title: "Name") var name: String
    @Parameter(title: "Lists") var lists: [ReminderListEntity]?

    static var parameterSummary: some ParameterSummary {
        Summary("Create group \(\.$name)") { \.$lists }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ReminderGroupEntity> {
        try await ReminderStore.shared.requireAccess()
        let group = try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            try ReminderGroups.save(name: name, listIDs: lists?.map(\.id) ?? [])
        }
        return .result(value: ReminderGroupEntity(group))
    }
}

struct DeleteLunaReminderGroupsIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Reminder Groups"
    static let description = IntentDescription("Remove groups and keep their lists.")
    @Parameter(title: "Groups") var groups: [ReminderGroupEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("Delete \(\.$groups)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ReminderStore.shared.requireAccess()
        try ReminderGroups.delete(groups.map(\.id))
        return .result()
    }
}
