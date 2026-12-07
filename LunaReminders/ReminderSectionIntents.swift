import AppIntents

struct ReminderSectionEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Section"
    static let defaultQuery = ReminderSectionQuery()

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "List") var list: ReminderListEntity

    init(_ section: ReminderSection, list: ReminderListEntity) {
        id = section.id
        name = section.name
        self.list = list
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(list.name)")
    }
}

struct ReminderSectionQuery: EntityStringQuery {
    @MainActor
    private func availableSections() -> [ReminderSectionEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return ReminderStore.shared.lists.flatMap { calendar in
            let list = ReminderListEntity(calendar)
            return ReminderSections.items(in: list.id).map { ReminderSectionEntity($0, list: list) }
        }
    }

    func entities(for identifiers: [String]) async throws -> [ReminderSectionEntity] {
        await availableSections().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ReminderSectionEntity] {
        await availableSections().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ReminderSectionEntity] { await availableSections() }
}

struct CreateLunaReminderSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Reminder Section"
    static let description = IntentDescription("Organize a reminder list with a new section.")
    @Parameter(title: "Name") var name: String
    @Parameter(title: "List") var list: ReminderListEntity
    @Parameter(title: "Notify", default: true) var notify: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Create section \(\.$name) in \(\.$list)") { \.$notify }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ReminderSectionEntity> {
        let store = ReminderStore.shared
        try await store.requireAccess()
        let calendar = try store.list(id: list.id)
        let section = try ReminderSections.save(name: name, in: list.id, notify: notify)
        return .result(value: ReminderSectionEntity(section, list: ReminderListEntity(calendar)))
    }
}

struct DeleteLunaReminderSectionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Reminder Sections"
    static let description = IntentDescription("Remove sections and keep their reminders in the same lists.")
    @Parameter(title: "Sections") var sections: [ReminderSectionEntity]
    @Parameter(title: "Notify", default: true) var notify: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Delete \(\.$sections)") { \.$notify }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await ReminderStore.shared.requireAccess()
        let selections = Dictionary(grouping: sections, by: { $0.list.id }).mapValues { Set($0.map(\.id)) }
        try ReminderSections.delete(selections, notify: notify)
        return .result()
    }
}
