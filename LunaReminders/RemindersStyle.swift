import UIKit

enum RemindersStyle {
    static let night = UIColor(red: 0.055, green: 0.125, blue: 0.14, alpha: 1)
    static let deepTeal = UIColor(red: 0.08, green: 0.24, blue: 0.24, alpha: 1)
    static let mint = UIColor(red: 0.69, green: 0.91, blue: 0.79, alpha: 1)
    static let accent = UIColor { traits in
        if traits.userInterfaceStyle == .dark { return mint }
        return UIColor(red: 0.09, green: 0.36, blue: 0.32, alpha: 1)
    }
    static let paper = UIColor { traits in
        if traits.userInterfaceStyle == .dark { return night }
        return UIColor(red: 0.95, green: 0.97, blue: 0.95, alpha: 1)
    }
    static let surface = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.085, green: 0.17, blue: 0.18, alpha: 1)
        }
        return UIColor(red: 0.99, green: 0.995, blue: 0.985, alpha: 1)
    }

    static func heading(_ size: CGFloat) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: .semibold)
        return font.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? font
    }

    static func listAccent(_ color: CGColor) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        guard UIColor(cgColor: color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil) else {
            return mint
        }
        return UIColor(hue: hue, saturation: min(saturation, 0.5), brightness: max(brightness, 0.83), alpha: 1)
    }

    static func completionSymbol(_ completed: Bool) -> String {
        completed ? "checkmark.circle.fill" : "circle"
    }
}
