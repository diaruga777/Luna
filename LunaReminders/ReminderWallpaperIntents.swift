import AppIntents
import UIKit

struct GenerateConfiguredWallpaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Wallpaper"
    static let description = IntentDescription("Make a Lock Screen wallpaper using the selected type and your saved wallpaper settings.")

    @Parameter(title: "Type", default: .reminders, supportedValues: [.reminders, .note, .calendar, .wordOfDay])
    var wallpaperType: ReminderWallpaperSettings.ContentMode
    @Parameter(title: "Note Type", default: .text) var noteKind: ReminderWallpaperSettings.NoteKind
    @Parameter(title: "Text", description: "Leave blank to use the saved note.") var text: String?
    @Parameter(title: "Image", description: "Leave blank to use the saved scribble.", supportedContentTypes: [.image])
    var image: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Switch(\.$wallpaperType) {
            Case(.note) {
                Switch(\.$noteKind) {
                    Case(.scribble) {
                        Summary("Make a \(\.$wallpaperType) wallpaper with \(\.$noteKind)") { \.$image }
                    }
                    DefaultCase() {
                        Summary("Make a \(\.$wallpaperType) wallpaper with \(\.$noteKind)") { \.$text }
                    }
                }
            }
            Case(.scribble) {
                Summary("Make a \(\.$wallpaperType) wallpaper") { \.$image }
            }
            DefaultCase() {
                Summary("Make a \(\.$wallpaperType) wallpaper")
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let settings = ReminderWallpaperSettings.load() ?? .init()
        let png: Data
        switch (wallpaperType, noteKind) {
        case (.reminders, _):
            png = try await ReminderWallpaper.generateReminders(settings: settings, store: .shared)
        case (.note, .text):
            png = try ReminderWallpaper.make(.text(text ?? settings.noteText ?? ""), settings: settings)
        case (.scribble, _), (.note, .scribble):
            let scribble: WallpaperScribble
            if let image {
                let source = try WallpaperNoteImage.loadSource(fileURL: image.fileURL) { image.data }
                scribble = WallpaperScribble(source)
            } else {
                guard let saved = WallpaperScribble.load() else { throw ReminderProblem.invalidNoteImage }
                scribble = saved
            }
            png = try ReminderWallpaper.make(.scribble(scribble), settings: settings)
        case (.calendar, _):
            png = try ReminderWallpaper.generateCalendar(settings: settings)
        case (.wordOfDay, _):
            let blurb = try await DailyWallpaperBlurb.text(for: settings.dailyBlurb ?? .init())
            png = try ReminderWallpaper.make(.daily(blurb), settings: settings)
        }
        return .result(value: IntentFile(data: png, filename: "Luna Wallpaper.png", type: .png))
    }
}

struct CreateScribbleCanvasIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Scribble Canvas"
    static let description = IntentDescription("Make a square PNG sized for your device’s wallpaper. Draw on it, then choose it in Scribble.")

    @Parameter(title: "Color", description: "A hex color such as #FFFFFF.", default: "#FFFFFF")
    var color: String

    static var parameterSummary: some ParameterSummary {
        Summary("Create a scribble canvas in \(\.$color)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let hex = color.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = hex.first == "#" ? String(hex.dropFirst()) : hex
        guard digits.utf8.count == 6, digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let rgb = UInt32(digits, radix: 16) else {
            throw ReminderProblem.invalidCanvasColor
        }
        let fill = UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        let png = try ReminderWallpaper.scribbleCanvas(pixels: ReminderWallpaper.portraitPixels(for: ReminderWallpaper.deviceScreen),
                                                       color: fill)
        return .result(value: IntentFile(data: png, filename: "Scribble Canvas.png", type: .png))
    }
}
