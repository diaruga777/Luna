import AppIntents
import CoreLocation
import EventKit
import UniformTypeIdentifiers

struct ReminderListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder List"
    static let defaultQuery = ReminderListQuery()

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Account") var account: String
    @Property(title: "List Type") var kind: ReminderListKind

    @MainActor
    init(_ list: EKCalendar) {
        id = list.calendarIdentifier
        name = list.title
        account = list.source.title
        kind = ReminderListProfiles.profile(for: id).kind
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(account)")
    }
}

struct ReminderListQuery: EntityStringQuery {
    @MainActor
    private func availableLists() -> [ReminderListEntity] {
        guard ReminderStore.authorization == .fullAccess else { return [] }
        return ReminderStore.shared.lists.map(ReminderListEntity.init)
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

    @Parameter(title: "Section")
    var section: ReminderSectionEntity?

    @Parameter(title: "Notes")
    var notes: String?

    @Parameter(title: "URL")
    var url: URL?

    @Parameter(title: "Priority")
    var priority: LunaReminderPriority?

    @Parameter(title: "Flagged")
    var flagged: Bool?

    @Parameter(title: "Tags")
    var tags: [String]?

    @Parameter(title: "Photos", supportedContentTypes: [.image])
    var photos: [IntentFile]?

    @Parameter(title: "All Day", default: false)
    var allDay: Bool

    @Parameter(title: "Urgent Alarm")
    var urgent: Bool?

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
            \.$section
            \.$notes
            \.$url
            \.$priority
            \.$flagged
            \.$tags
            \.$photos
            \.$allDay
            \.$urgent
            \.$alertTime
            \.$earlyAlertMinutes
            \.$repeatFrequency
            \.$location
            \.$locationTrigger
            \.$radius
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LunaReminderEntity> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReminderProblem.emptyReminderTitle }
        if repeatFrequency != nil, alertTime == nil { throw ReminderProblem.repeatNeedsDate }
        if earlyAlertMinutes != nil, alertTime == nil || allDay { throw ReminderProblem.earlyAlertNeedsTime }
        let coordinate = location?.location?.coordinate
        if coordinate == nil, location != nil || locationTrigger != nil || radius != nil {
            throw ReminderProblem.missingPlace
        }
        if let radius, radius < 0 { throw ReminderProblem.invalidRadius }

        let store = ReminderStore.shared
        try await store.requireAccess()
        var listID = list?.id
        if let section {
            guard listID == nil || listID == section.list.id else { throw ReminderProblem.missingSection }
            _ = try ReminderSections.section(id: section.id, in: section.list.id)
            listID = section.list.id
        }
        var draft = ReminderDraft(title: text, notes: notes ?? "", link: url, listID: listID,
                                  due: alertTime.map { ReminderDue(date: $0, includesTime: !allDay) },
                                  repeatChoice: repeatFrequency?.reminderRepeat,
                                  earlyAlert: earlyAlertMinutes.map(ReminderEarlyAlert.minutesBefore),
                                  priority: priority?.eventKitValue ?? 0)
        if let coordinate {
            let name = location?.name ?? String(localized: "Selected location")
            draft.location = ReminderLocation(place: ReminderPlace(address: name, coordinate: coordinate),
                                              proximity: locationTrigger?.proximity ?? .arriving,
                                              radius: Double(radius ?? 200))
        }
        var details = ReminderDetails(isFlagged: flagged ?? false,
                                      tags: ReminderDetails.tags(from: (tags ?? []).joined(separator: ",")),
                                      sectionID: section?.id)
        var images: [UUID: Data] = [:]
        for photo in photos ?? [] {
            guard let image = ReminderPhoto.jpeg(from: photo.data) else { throw ReminderProblem.photoFailed }
            let id = UUID()
            images[id] = image
            details.photos.append(id)
        }

        let alarm = urgent == true ? try await ReminderAlarms.schedule(title: text, due: draft.due) : nil
        details.alarmID = alarm
        var savedAlarm = false
        defer { if !savedAlarm { ReminderAlarms.cancel(alarm) } }
        let reminder = try ReminderChangeNotifications.$isIntentMutation.withValue(true) {
            let reminder = try store.save(draft, notify: false)
            defer { ReminderChangeNotifications.committed(.created) }
            if !details.isEmpty {
                try ReminderDetailsStore.shared.save(details, id: reminder.calendarItemIdentifier, newPhotos: images)
                savedAlarm = true
            }
            return reminder
        }
        return .result(value: LunaReminderEntity(reminder))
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
        let png = try await ReminderWallpaper.generate(listName: listName, store: .shared)
        return .result(value: IntentFile(data: png, filename: "Luna Reminders.png", type: .png))
    }
}

struct GenerateTextWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Generate Text Wallpaper"
    static let description = IntentDescription("Fit a text note on a Lock Screen wallpaper.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: "What should the wallpaper say?")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Make a wallpaper with \(\.$text)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let png = try ReminderWallpaper.make(.text(text))
        return .result(value: IntentFile(data: png, filename: "Luna Text.png", type: .png))
    }
}

struct GenerateImageWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Generate Image Wallpaper"
    static let description = IntentDescription("Frame an image of a handwritten or drawn note for the Lock Screen.")
    static let openAppWhenRun = false

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Make a wallpaper with \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let note = try WallpaperNoteImage.load(fileURL: image.fileURL) { image.data }
        let png = try ReminderWallpaper.make(.image(note))
        return .result(value: IntentFile(data: png, filename: "Luna Note.png", type: .png))
    }
}

struct ClearReminderChangeNotificationsIntent: AppIntent {
    static let title: LocalizedStringResource = "Clear Reminder Change Notifications"
    static let description = IntentDescription("Clear change and completion notifications from Notification Center. Reminder alerts stay visible.")

    func perform() async throws -> some IntentResult {
        await ReminderChangeNotifications.clearDelivered()
        return .result()
    }
}

struct RemindersShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateLunaReminderIntent(),
                    phrases: ["Create a reminder in \(.applicationName)", "Add a task in \(.applicationName)"],
                    shortTitle: "Create Reminder", systemImageName: "plus.circle")
        AppShortcut(intent: GenerateReminderWallpaperIntent(),
                    phrases: ["Make a reminder wallpaper in \(.applicationName)"],
                    shortTitle: "Reminder Wallpaper", systemImageName: "list.bullet")
        AppShortcut(intent: GenerateTextWallpaperIntent(),
                    phrases: ["Make a text wallpaper in \(.applicationName)"],
                    shortTitle: "Text Wallpaper", systemImageName: "text.alignleft")
        AppShortcut(intent: GenerateImageWallpaperIntent(),
                    phrases: ["Make an image wallpaper in \(.applicationName)"],
                    shortTitle: "Image Wallpaper", systemImageName: "photo")
        AppShortcut(intent: ShowLunaQuickReminderIntent(),
                    phrases: ["Show quick reminder in \(.applicationName)"],
                    shortTitle: "Quick Reminder", systemImageName: "square.and.pencil")
        AppShortcut(intent: OpenLunaReminderViewIntent(),
                    phrases: ["Open \(\.$view) in \(.applicationName)"],
                    shortTitle: "Open View", systemImageName: "list.bullet")
    }
}
