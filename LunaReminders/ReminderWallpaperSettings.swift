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

    enum TextSize: Int, CaseIterable, Codable {
        case small = 16, medium = 19, large = 23, extraLarge = 27

        var label: String {
            switch self {
            case .small: return String(localized: "Small")
            case .medium: return String(localized: "Medium")
            case .large: return String(localized: "Large")
            case .extraLarge: return String(localized: "Extra Large")
            }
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

        var label: String {
            switch self {
            case .dueDate: return String(localized: "Due Date")
            case .alerts: return String(localized: "Alert Times")
            case .location: return String(localized: "Location Alerts")
            case .priority: return String(localized: "Priority")
            case .notes: return String(localized: "Notes")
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

    struct Color: Codable, Equatable {
        private let red: CGFloat
        private let green: CGFloat
        private let blue: CGFloat

        init(_ color: UIColor) {
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            self.red = red
            self.green = green
            self.blue = blue
        }

        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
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

    static let rowRange = 1...16
    private static let key = "reminders.wallpaper"

    var listID: String?
    var order: ReminderOrder?
    var rowLimit = 8
    var typeface = Typeface.classic
    var textSize = TextSize.medium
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

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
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

    static func prepare(from url: URL) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.9)
    }

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "Wallpaper", directoryHint: .isDirectory)
            .appending(path: "Background.jpg")
    }
}
