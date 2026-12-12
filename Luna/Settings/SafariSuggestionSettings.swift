//
//  SafariSuggestionSettings.swift
//  Luna
//

import LunaStorage
import Foundation
import LunaModels

/// When the Safari extension shows its "Read in Luna" button. Stored in the
/// App Group so the extension's native handler can read it: the extension and
/// app share no framework, so the handler reads the raw `rawValue` string
/// under `SafariSuggestionSettings.key`. Defaults to `.all`.
enum SafariSuggestionMode: String, CaseIterable {
    /// Never show the button.
    case never
    /// Show on every article page.
    case all
    /// Show only on pages the extension detects as paywalled ("locked").
    case onlyLocked

    var displayName: String {
        switch self {
        case .never: return L10n.string("Common_never")
        case .all: return L10n.string("Settings_safariSuggestion_allArticlesOption")
        case .onlyLocked: return L10n.string("Settings_safariSuggestion_onlyLockedOption")
        }
    }
}

enum SafariSuggestionSettings {
    /// App Group key the extension's native handler reads (raw `SafariSuggestionMode`).
    static let key = "safariSuggestionMode"

    /// App Group key for the extension’s cookie auto-decline.
    static let cookieAutoDeclineKey = "safariCookieAutoDeclineEnabled"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SavesStore.appGroupID) ?? .standard
    }

    static var mode: SafariSuggestionMode {
        get { defaults.string(forKey: key).flatMap(SafariSuggestionMode.init(rawValue:)) ?? .all }
        set { defaults.set(newValue.rawValue, forKey: key) }
    }

    /// Whether the Safari extension answers a site's cookie question for the
    /// user ("necessary cookies only" / reject-all, never accept). Off leaves
    /// the dialog on screen and untouched — the pre-paint hide reverts too, so
    /// the user answers it themselves. The rest of the annoyance layer
    /// (newsletter popovers, app-install nags, scroll recovery) is unaffected.
    static var cookieAutoDeclineEnabled: Bool {
        get { defaults.object(forKey: cookieAutoDeclineKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: cookieAutoDeclineKey) }
    }
}
