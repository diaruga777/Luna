import AppIntents

enum ReminderImportSource: String, AppEnum {
    case text, list

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder Input"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .text: "Text", .list: "List"
    ]
}

struct ImportLunaRemindersIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Reminders"
    static let description = IntentDescription(
        "Create a list from reminder titles or add them to an existing list. Returns the list."
    )

    @Parameter(title: "Input", default: .text) var source: ReminderImportSource
    @Parameter(title: "Text") var text: String?
    @Parameter(title: "Separator", default: ",") var separator: String
    @Parameter(title: "Titles") var titles: [String]?
    @Parameter(title: "New List Name") var name: String?
    @Parameter(title: "Add to Existing List", description: "Use this list instead of creating a new one.")
    var list: ReminderListEntity?
    @Parameter(title: "Notify", default: true) var notify: Bool

    static var parameterSummary: some ParameterSummary {
        Switch(\.$source) {
            Case(.list) {
                Summary("Import reminders from \(\.$source) \(\.$titles)") {
                    \.$name
                    \.$list
                    \.$notify
                }
            }
            DefaultCase() {
                Summary("Import reminders from \(\.$source) \(\.$text)") {
                    \.$separator
                    \.$name
                    \.$list
                    \.$notify
                }
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ReminderListEntity> {
        let batch: ReminderImport
        switch source {
        case .text: batch = try ReminderImport(text: text ?? "", separator: separator)
        case .list: batch = try ReminderImport(titles: titles ?? [])
        }
        let store = ReminderStore.shared
        try await store.requireAccess()
        let destination = try store.importReminders(batch, newListName: name, existingListID: list?.id, notify: notify)
        return .result(value: ReminderListEntity(destination))
    }
}
