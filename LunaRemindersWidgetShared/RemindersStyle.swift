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
}

enum ReminderCompletionPresentation {
    static let undoInterval: TimeInterval = 3
    static let animationDuration: TimeInterval = 0.18
    static let collapseDuration: TimeInterval = 0.14

    static func markerColor(_ completed: Bool) -> UIColor {
        completed ? RemindersStyle.accent : .systemGray3
    }

    static func symbol(_ completed: Bool) -> String {
        completed ? "checkmark.circle.fill" : "circle"
    }
}
