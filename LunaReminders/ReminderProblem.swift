import Foundation

enum ReminderProblem: LocalizedError {
    case permission, notificationsDenied, noDefaultList, missingList, duplicateList, fetchFailed
    case emptyText, textTooLong, invalidNoteImage, wallpaperFailed, photoFailed

    var errorDescription: String? {
        switch self {
        case .permission: return String(localized: "Allow Reminders access in Settings to use your lists.")
        case .notificationsDenied: return String(localized: "Allow notifications for Luna Reminders in Settings, then try again.")
        case .noDefaultList: return String(localized: "Choose a list, or set a default list in Settings.")
        case .missingList: return String(localized: "That reminder list could not be found.")
        case .duplicateList: return String(localized: "More than one list has that name. Choose a list in Luna Reminders.")
        case .fetchFailed: return String(localized: "Couldn’t load your reminders. Try again.")
        case .emptyText: return String(localized: "Enter some text for the wallpaper.")
        case .textTooLong: return String(localized: "This note is too long to fit. Shorten it and try again.")
        case .invalidNoteImage: return String(localized: "Choose an image that contains your note.")
        case .photoFailed: return String(localized: "Couldn’t open the wallpaper background photo.")
        case .wallpaperFailed: return String(localized: "Couldn’t make the wallpaper.")
        }
    }
}
