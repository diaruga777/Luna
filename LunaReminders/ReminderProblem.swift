import Foundation

enum ReminderProblem: LocalizedError {
    case permission, calendarPermission, notificationsDenied, noDefaultList, missingList, fetchFailed
    case emptyText, textTooLong, invalidNoteImage, wallpaperFailed, photoFailed, invalidCanvasColor

    case readOnly, emptyListName, noAccount, invalidLink, placeNotFound, missingPlace, invalidRadius, missingAlertDate
    case repeatNeedsDate, missingReminder, earlyAlertNeedsTime, invalidEarlyAlert, invalidRepeatInterval, invalidRepeatDays, invalidRepeatEnd
    case emptyGroupName, missingGroup, workspaceUnavailable, urgentNeedsFutureTime, alarmsDenied
    case emptyReminderTitle, emptySectionName, missingSection
    case currentLocationUnavailable, noCapturedText, textCaptureFailed, shortcutOpenFailed

    var errorDescription: String? {
        switch self {
        case .readOnly: return String(localized: "This reminder list is read-only.")
        case .emptyListName: return String(localized: "Enter a list name.")
        case .noAccount: return String(localized: "There’s no account available for new reminder lists.")
        case .invalidLink: return String(localized: "Enter a link that starts with https:// or http://.")
        case .placeNotFound: return String(localized: "Choose a valid location on the map.")
        case .missingPlace: return String(localized: "Choose a location for the alert.")
        case .missingAlertDate: return String(localized: "Choose a date for the alert.")
        case .invalidRadius: return String(localized: "Enter a radius of zero or more metres.")
        case .repeatNeedsDate: return String(localized: "Add a due date to repeat this reminder.")
        case .invalidRepeatInterval: return String(localized: "Enter a positive number between repeats.")
        case .invalidRepeatDays: return String(localized: "Enter days from 1 to 31, separated by commas. Use -1 for the last day.")
        case .invalidRepeatEnd: return String(localized: "Choose an end date on or after the due date, or enter a positive number of occurrences.")
        case .earlyAlertNeedsTime: return String(localized: "Set a date and time for an early alert.")
        case .invalidEarlyAlert: return String(localized: "Choose a valid number of minutes before the due time.")
        case .missingReminder: return String(localized: "That reminder could not be found.")
        case .urgentNeedsFutureTime: return String(localized: "Choose a future date and time for the urgent alarm.")
        case .alarmsDenied: return String(localized: "Allow alarms for Live Widget Wallpapers in Settings, then try again.")
        case .workspaceUnavailable: return String(localized: "Open Live Widget Wallpapers and try again.")
        case .emptyGroupName: return String(localized: "Enter a group name.")
        case .missingGroup: return String(localized: "That group could not be found.")
        case .emptySectionName: return String(localized: "Enter a section name.")
        case .missingSection: return String(localized: "That section could not be found.")
        case .currentLocationUnavailable: return String(localized: "Couldn’t get your current location.")
        case .noCapturedText: return String(localized: "Couldn’t find readable text in the image.")
        case .textCaptureFailed: return String(localized: "Couldn’t read the image.")
        case .shortcutOpenFailed: return String(localized: "Couldn’t open the shortcut. Check that Shortcuts is installed and try again.")
        case .emptyReminderTitle: return String(localized: "Enter some reminder text.")
        case .permission: return String(localized: "Allow Reminders access in Settings to use your lists.")
        case .calendarPermission: return String(localized: "Allow Calendar access in Live Widget Wallpapers to use your events.")
        case .notificationsDenied: return String(localized: "Allow notifications for Live Widget Wallpapers in Settings, then try again.")
        case .noDefaultList: return String(localized: "Choose a list, or set a default list in Settings.")
        case .missingList: return String(localized: "That reminder list could not be found.")
        case .fetchFailed: return String(localized: "Couldn’t load your reminders. Try again.")
        case .emptyText: return String(localized: "Enter some text for the wallpaper.")
        case .textTooLong: return String(localized: "This note is too long to fit. Shorten it and try again.")
        case .invalidNoteImage: return String(localized: "Choose an image that contains your note.")
        case .photoFailed: return String(localized: "Couldn’t open the wallpaper background photo.")
        case .invalidCanvasColor: return String(localized: "Use a six-digit hex color, such as #FFFFFF.")
        case .wallpaperFailed: return String(localized: "Couldn’t make the wallpaper.")
        }
    }
}
