import AppIntents
import EventKit
import ImageIO
import UIKit

struct ReminderWallpaperSettings: Codable, Equatable {
    enum Typeface: String, CaseIterable, Codable {
        case classic, system, rounded, monospaced

        var label: String {
            switch self {
            case .classic: return String(localized: "Classic")
            case .system: return String(localized: "System")
            case .rounded: return String(localized: "Rounded")
            case .monospaced: return String(localized: "Monospaced")
            }
        }

        func font(_ size: CGFloat, weight: UIFont.Weight, heading: Bool = false) -> UIFont {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            let design: UIFontDescriptor.SystemDesign
            switch self {
            case .classic: design = heading ? .serif : .default
            case .system: design = .default
            case .rounded: design = .rounded
            case .monospaced: design = .monospaced
            }
            return font.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? font
        }
    }

    enum TextSize: Int, Codable {
        case small = 16, medium = 19, large = 23, extraLarge = 27
    }

    enum Order: String, Codable {
        case automatic, due, priority, newest, oldest, title

        init(_ order: ReminderOrder) {
            self = Self(rawValue: order.rawValue) ?? .automatic
        }

        var reminderOrder: ReminderOrder? { ReminderOrder(rawValue: rawValue) }

        func sorted(_ reminders: [EKReminder], now: Date) -> [EKReminder] {
            if let reminderOrder { return reminderOrder.sorted(reminders, now: now) }
            return reminders.sorted { left, right in
                let first = left.creationDate ?? .distantPast
                let second = right.creationDate ?? .distantPast
                return first == second ? left.calendarItemIdentifier < right.calendarItemIdentifier : first < second
            }
        }
    }

    enum ContentMode: String, CaseIterable, Codable {
        case reminders, note, scribble, calendar, wordOfDay

        // The standalone Scribble value is still used by existing shortcuts and saved settings.
        static let editorModes: [Self] = [.reminders, .calendar, .note, .wordOfDay]

        var label: String {
            switch self {
            case .reminders: return String(localized: "Reminders")
            case .note: return String(localized: "Note")
            case .scribble: return String(localized: "Scribble")
            case .calendar: return String(localized: "Calendar")
            case .wordOfDay: return String(localized: "Word of the Day")
            }
        }
    }

    enum NoteKind: String, CaseIterable, Codable, AppEnum {
        case text, scribble

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note Type"
        static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.text: "Text", .scribble: "Scribble"]

        var label: String {
            switch self {
            case .text: return String(localized: "Text")
            case .scribble: return String(localized: "Scribble")
            }
        }
    }

    enum NoteAlignment: String, CaseIterable, Codable {
        case left, center, right

        var label: String {
            switch self {
            case .left: return String(localized: "Left")
            case .center: return String(localized: "Center")
            case .right: return String(localized: "Right")
            }
        }

        var textAlignment: NSTextAlignment {
            switch self {
            case .left: return .left
            case .center: return .center
            case .right: return .right
            }
        }
    }

    struct ContentFrame: Codable, Equatable {
        var borderColor: Color?
        var fillColor: Color?

        // Older frames stored switches and inherited their colors from the wallpaper.
        private var border: Bool?
        private var fill: Bool?

        init(borderColor: Color? = nil, fillColor: Color? = nil) {
            self.borderColor = borderColor
            self.fillColor = fillColor
        }

        mutating func migrateColors(border oldBorder: UIColor, fill oldFill: UIColor) {
            if border == true, borderColor == nil { borderColor = Color(oldBorder, preservesAlpha: true) }
            if fill == true, fillColor == nil { fillColor = Color(oldFill, preservesAlpha: true) }
            border = nil
            fill = nil
        }
    }

    struct Gradient: Codable, Equatable {
        var start = CGPoint.zero
        var end = CGPoint(x: 0.45, y: 1)

        func points(in frame: CGRect) -> (start: CGPoint, end: CGPoint) {
            func point(_ value: CGPoint) -> CGPoint {
                CGPoint(x: frame.minX + value.x * frame.width, y: frame.minY + value.y * frame.height)
            }
            return (point(start), point(end))
        }
    }

    enum Bullet: String, CaseIterable, Codable {
        case dot, dash, diamond, square, none

        var label: String {
            switch self {
            case .dot: return String(localized: "Dot")
            case .dash: return String(localized: "Dash")
            case .diamond: return String(localized: "Diamond")
            case .square: return String(localized: "Square")
            case .none: return String(localized: "None")
            }
        }

        var symbol: String {
            switch self {
            case .dot: return "•"
            case .dash: return "–"
            case .diamond: return "◆"
            case .square: return "▪"
            case .none: return ""
            }
        }

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            // Existing wallpapers used a hollow checklist symbol or a plain row.
            self = value == "plain" ? .none : Self(rawValue: value) ?? .dot
        }
    }

    enum Background: String, CaseIterable, Codable {
        case solid, gradient, photo

        var label: String {
            switch self {
            case .solid: return String(localized: "Solid")
            case .gradient: return String(localized: "Gradient")
            case .photo: return String(localized: "Photo")
            }
        }
    }

    enum Metadata: String, CaseIterable, Codable {
        case dueDate, alerts, location, priority, notes

        var toggleTitle: String {
            switch self {
            case .dueDate: return String(localized: "Show Due Date")
            case .alerts: return String(localized: "Show Alert Times")
            case .location: return String(localized: "Show Location Alerts")
            case .priority: return String(localized: "Show Priority")
            case .notes: return String(localized: "Show Notes")
            }
        }
    }

    enum MetadataPlacement: String, CaseIterable, Codable {
        case below, trailing

        var label: String {
            switch self {
            case .below: return String(localized: "Below")
            case .trailing: return String(localized: "On the Right")
            }
        }
    }

    struct Color: Codable, Hashable {
        private let red: CGFloat
        private let green: CGFloat
        private let blue: CGFloat
        private let alpha: CGFloat?

        init(_ color: UIColor) {
            self.init(color, preservesAlpha: false)
        }

        init(_ color: UIColor, preservesAlpha: Bool) {
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 1
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = preservesAlpha && alpha != 1 ? alpha : nil
        }

        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha ?? 1) }
    }

    struct Crop: Codable, Equatable {
        static let zoomRange: ClosedRange<CGFloat> = 1...4
        var zoom: CGFloat = 1
        var x: CGFloat = 0.5
        var y: CGFloat = 0.5

        func imageRect(for image: CGSize, in frame: CGRect) -> CGRect {
            let scale = max(frame.width / image.width, frame.height / image.height) * zoom
            let width = image.width * scale
            let height = image.height * scale
            return CGRect(x: frame.minX - (width - frame.width) * x,
                          y: frame.minY - (height - frame.height) * y, width: width, height: height)
        }

        mutating func magnify(by scale: CGFloat, around point: CGPoint, image: CGSize, in frame: CGRect) {
            let before = imageRect(for: image, in: frame)
            zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom * scale))
            let after = imageRect(for: image, in: frame)
            let x = after.minX + (point.x - before.minX) * after.width / before.width
            let y = after.minY + (point.y - before.minY) * after.height / before.height
            pan(by: CGPoint(x: point.x - x, y: point.y - y), image: image, in: frame)
        }

        mutating func pan(by translation: CGPoint, image: CGSize, in frame: CGRect) {
            let rect = imageRect(for: image, in: frame)
            if rect.width > frame.width {
                x = min(1, max(0, x - translation.x / (rect.width - frame.width)))
            }
            if rect.height > frame.height {
                y = min(1, max(0, y - translation.y / (rect.height - frame.height)))
            }
        }
    }

    static let defaultDueTodayAccent = Color(UIColor(red: 1, green: 0.55, blue: 0.56, alpha: 1))
    static let rowRange = 1...16
    private static let key = "reminders.wallpaper"

    var listID: String?
    var order: Order?
    var rowLimit = 8
    var typeface = Typeface.classic
    var textSize = TextSize.medium
    private var customTextSize: CGFloat?
    static let fontSizeRange: ClosedRange<CGFloat> = 12...34

    var fontSize: CGFloat {
        get { customTextSize ?? CGFloat(textSize.rawValue) }
        set { customTextSize = newValue }
    }
    var rowStyle = Bullet.dot
    var showHeading = true
    var showDividers = true
    var textColor = Color(UIColor(white: 0.96, alpha: 1))
    var accentColor = Color(RemindersStyle.mint)
    var background = Background.gradient
    var firstColor = Color(RemindersStyle.night)
    var secondColor = Color(RemindersStyle.deepTeal)
    var photoShade: CGFloat = 0.35
    var crop = Crop()
    var metadata: Set<Metadata> = []
    var metadataPlacement: MetadataPlacement?

    // Optional stored fields preserve wallpaper settings saved by earlier releases.
    var textOpacity: CGFloat?
    var accentOpacity: CGFloat?
    private var dueTodayHighlight: Bool?
    private var dueTodayColor: Color?
    var gradient: Gradient?
    var contentMode: ContentMode?
    var noteKind: NoteKind?
    enum DailyDivider: String, Codable, CaseIterable {
        case straight, diamond, dots

        var label: String {
            switch self {
            case .straight: String(localized: "Straight")
            case .diamond: String(localized: "Diamond")
            case .dots: String(localized: "Dots")
            }
        }
    }

    var dailyDivider: DailyDivider?
    var dailyHeaderSize: CGFloat?
    private var customHeaderColor: Color?
    var dailyHeaderColor: Color {
        get { customHeaderColor ?? Color(RemindersStyle.mint) }
        set { customHeaderColor = newValue }
    }
    var headerSize: CGFloat { dailyHeaderSize ?? 42 }
    var dailyBlurb: DailyWallpaperBlurb.Settings?
    var noteText: String?
    var noteAlignment: NoteAlignment?
    var noteFrame: ContentFrame?
    var scribbleFrame: ContentFrame?
    var tintScribble: Bool?
    var scribbleColor: Color?
    var scribbleOpacity: CGFloat?
    var calendar: CalendarWallpaperSettings?

    var mode: ContentMode { contentMode == .scribble ? .note : (contentMode ?? .reminders) }
    var resolvedNoteKind: NoteKind { noteKind ?? (contentMode == .scribble ? .scribble : .text) }
    var textInk: UIColor { textColor.uiColor.withAlphaComponent(textOpacity ?? 1) }
    var scribbleInk: UIColor? {
        scribbleColor?.uiColor.withAlphaComponent(scribbleOpacity ?? 1) ?? (tintScribble == true ? textInk : nil)
    }
    var accentInk: UIColor { accentColor.uiColor.withAlphaComponent(accentOpacity ?? 1) }

    var highlightDueToday: Bool {
        get { dueTodayHighlight ?? true }
        set { dueTodayHighlight = newValue }
    }

    var dueTodayAccentColor: Color {
        get { dueTodayColor ?? Self.defaultDueTodayAccent }
        set { dueTodayColor = newValue }
    }

    func sortOrder(fallback: ReminderOrder) -> Order { order ?? Order(fallback) }

    @MainActor
    static func select(_ mode: ContentMode) throws {
        var settings = load() ?? Self()
        settings.noteKind = settings.resolvedNoteKind
        settings.contentMode = mode
        try save(settings)
        ReminderChangeNotifications.wallpaperDidChange()
    }

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        guard var settings = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if settings.scribbleColor == nil, settings.tintScribble == true {
            settings.scribbleColor = settings.textColor
            settings.scribbleOpacity = settings.textOpacity
        }
        settings.tintScribble = nil
        let border = settings.accentInk
        let fill = settings.textColor.uiColor.withAlphaComponent(0.15)
        settings.noteFrame?.migrateColors(border: border, fill: fill)
        settings.scribbleFrame?.migrateColors(border: border, fill: fill)
        return settings
    }

    static func save(_ settings: Self?, to defaults: UserDefaults = .standard) throws {
        defaults.set(try settings.map { try JSONEncoder().encode($0) }, forKey: key)
    }
}

enum ReminderWallpaperPhoto {
    static func load() -> UIImage? {
        UIImage(contentsOfFile: file.path)
    }

    static func save(_ data: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func downsample(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return downsample(source)
    }

    static func downsample(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Wallpaper", directoryHint: .isDirectory)
    }

    private static var file: URL { folder.appending(path: "Background.jpg") }
}

extension ReminderWallpaperSettings.ContentMode: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Wallpaper Type"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .reminders: "Reminders", .note: "Note", .scribble: "Scribble", .calendar: "Calendar", .wordOfDay: "Word of the Day"
    ]
}
