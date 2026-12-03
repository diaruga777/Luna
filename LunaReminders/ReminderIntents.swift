import AppIntents
import CoreLocation
import UniformTypeIdentifiers

struct ReminderListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder List"
    static let defaultQuery = ReminderListQuery()

    let id: String
    let name: String
    let account: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(account)")
    }
}

struct ReminderListQuery: EntityStringQuery {
    @MainActor
    private func availableLists() -> [ReminderListEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return ReminderStore.shared.lists.filter(\.allowsContentModifications).map {
            ReminderListEntity(id: $0.calendarIdentifier, name: $0.title, account: $0.source.title)
        }
    }

    func entities(for identifiers: [String]) async throws -> [ReminderListEntity] {
        await availableLists().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ReminderListEntity] {
        await availableLists().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ReminderListEntity] { await availableLists() }
}

enum LocationTrigger: String, AppEnum {
    case arriving, leaving

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Location Trigger"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .arriving: "Arriving",
        .leaving: "Leaving"
    ]

    var proximity: ReminderProximity { self == .arriving ? .arriving : .leaving }
}

enum RepeatTrigger: String, AppEnum {
    case daily, weekly, monthly, yearly, weekdays, weekends, biweekly

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Repeat"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .daily: "Daily", .weekly: "Weekly", .monthly: "Monthly", .yearly: "Yearly",
        .weekdays: "Weekdays", .weekends: "Weekends", .biweekly: "Every 2 Weeks"
    ]

    var reminderRepeat: ReminderRepeat {
        switch self {
        case .daily: return .daily
        case .weekly: return .weekly
        case .monthly: return .monthly
        case .yearly: return .yearly
        case .weekdays: return .weekdays
        case .weekends: return .weekends
        case .biweekly: return .biweekly
        }
    }
}

struct CreateLunaReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Reminder"
    static let description = IntentDescription(
        "Add a reminder to the default list or a list you choose. Optionally alert at a time, when arriving, or when leaving."
    )
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: "What would you like to remember?")
    var text: String

    @Parameter(title: "List")
    var list: ReminderListEntity?

    @Parameter(title: "Alert Time")
    var alertTime: Date?

    @Parameter(title: "Early Alert in Minutes", description: "How many minutes before the alert time to send an extra alert.")
    var earlyAlertMinutes: Int?

    @Parameter(title: "Repeat")
    var repeatFrequency: RepeatTrigger?

    @Parameter(title: "Location")
    var location: CLPlacemark?

    @Parameter(title: "Location Trigger")
    var locationTrigger: LocationTrigger?

    @Parameter(title: "Radius in Metres")
    var radius: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Create reminder \(\.$text)") {
            \.$list
            \.$alertTime
            \.$earlyAlertMinutes
            \.$repeatFrequency
            \.$location
            \.$locationTrigger
            \.$radius
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReminderProblem.emptyText }
        if repeatFrequency != nil, alertTime == nil { throw ReminderProblem.repeatNeedsDate }
        if earlyAlertMinutes != nil, alertTime == nil { throw ReminderProblem.earlyAlertNeedsTime }
        let coordinate = location?.location?.coordinate
        if coordinate == nil, location != nil || locationTrigger != nil || radius != nil {
            throw ReminderProblem.missingPlace
        }
        if let radius, radius < 0 { throw ReminderProblem.invalidRadius }

        let store = ReminderStore.shared
        try await store.requireAccess()
        var draft = ReminderDraft(title: text, listID: list?.id,
                                  due: alertTime.map { ReminderDue(date: $0, includesTime: true) },
                                  repeatChoice: repeatFrequency?.reminderRepeat,
                                  earlyAlert: earlyAlertMinutes.map(ReminderEarlyAlert.minutesBefore))
        if let coordinate {
            let name = location?.name ?? String(localized: "Selected location")
            draft.location = ReminderLocation(place: ReminderPlace(address: name, coordinate: coordinate),
                                              proximity: locationTrigger?.proximity ?? .arriving,
                                              radius: Double(radius ?? 200))
        }
        try store.save(draft)
        return .result()
    }
}

struct GenerateReminderWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Generate Reminder Wallpaper"
    static let description = IntentDescription(
        "Make a Lock Screen PNG using the wallpaper settings in Luna Reminders."
    )
    static let openAppWhenRun = false

    @Parameter(title: "List Name", description: "Used until you save wallpaper settings in Luna Reminders.")
    var listName: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Generate reminder wallpaper") { \.$listName }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let png = try await ReminderWallpaper.make(listName: listName, store: .shared)
        return .result(value: IntentFile(data: png, filename: "Luna Reminders.png", type: .png))
    }
}

struct RemindersShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateLunaReminderIntent(),
                    phrases: ["Create a reminder in \(.applicationName)", "Add a task in \(.applicationName)"],
                    shortTitle: "Create Reminder", systemImageName: "plus.circle")
        AppShortcut(intent: GenerateReminderWallpaperIntent(),
                    phrases: ["Make a reminder wallpaper in \(.applicationName)"],
                    shortTitle: "Reminder Wallpaper", systemImageName: "photo")
    }
}
