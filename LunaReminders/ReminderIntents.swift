import AppIntents
import UniformTypeIdentifiers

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

struct RemindersShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GenerateReminderWallpaperIntent(),
                    phrases: ["Make a reminder wallpaper in \(.applicationName)"],
                    shortTitle: "Reminder Wallpaper", systemImageName: "list.bullet")
        AppShortcut(intent: GenerateTextWallpaperIntent(),
                    phrases: ["Make a text wallpaper in \(.applicationName)"],
                    shortTitle: "Text Wallpaper", systemImageName: "text.alignleft")
        AppShortcut(intent: GenerateImageWallpaperIntent(),
                    phrases: ["Make an image wallpaper in \(.applicationName)"],
                    shortTitle: "Image Wallpaper", systemImageName: "photo")
    }
}
