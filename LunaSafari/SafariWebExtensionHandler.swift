//
//  SafariWebExtensionHandler.swift
//  LunaSafari
//

import LunaAppConfig
import LunaModels
import LunaPriceCompare
import LunaStorage
import LunaURLClassification
import SafariServices

/// The Safari extension’s native plugin message adapter.
protocol SafariPluginMessaging: AnyObject {
    /// Whether this host offers plugins at all — `buttonContext`'s
    /// `supportsPlugins` field.
    var supportsPlugins: Bool { get }
    /// Handles one `plugins.*` message, completing `context` itself (directly
    /// or from a Task) when it returns `true`. `false` means this handler did
    /// not recognize `type` — the caller then answers `{"error":"unsupported"}`.
    func handle(type: String, message: [String: Any]?, context: NSExtensionContext) -> Bool
}

/// Receives native messages from the extension's JavaScript. It stores the active
/// Safari URL for the SaveLink intent, answers the button-visibility and
/// paywall-unlock questions the scripts ask, stores already-unlocked article HTML
/// so the app can render it without a re-fetch.
///
/// Every branch here is an ADAPTER: parse the message, call shared package code,
/// serialize the answer. No extraction, classification, or parsing logic lives in
/// this file — see the "Where the work runs" section of
/// `claudedocs/safari-extension.md`.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {

    private static let appGroupID = AppConfig.appGroupID
    private static let suggestionModeKey = "safariSuggestionMode"
    /// The annoyance layer's cookie auto-decline off switch, written by the two
    /// ARTICLE apps' Settings (`SafariSuggestionSettings.cookieAutoDeclineKey`,
    /// pinned by `SafariAnnoyanceGateContractTests`). Absent means ON — answering
    /// "necessary cookies only" is the shipped behavior, and a user who never
    /// opened Settings has written nothing.
    private static let cookieAutoDeclineKey = "safariCookieAutoDeclineEnabled"

    func beginRequest(with context: NSExtensionContext) {
        let surface = Self.host.storageIdentifier
        let scheme = Self.hostScheme
        LunaSetupStatusStore.shared.recordSafariExtensionRun(for: Self.host)
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        var payload: [String: Any] = ["ok": true]

        switch message?["type"] as? String {
        case "buttonMode", "buttonContext":
            payload["mode"] = UserDefaults(suiteName: Self.appGroupID)?
                .string(forKey: Self.suggestionModeKey) ?? "all"
            payload["scheme"] = scheme
            // Which app's chrome the page renders. The setup confirmation belongs
            // to the app, not to any page kind, so it takes the app's own identity
            // colour. A pill never asks this — it takes the colour of the kind it
            // saves (see `KIND_TINTS` in content.js).
            payload["surface"] = surface
            payload["supportsArticles"] = true
            payload["supportsProducts"] = true
            payload["supportsPlugins"] = SafariPluginMessages.handler?.supportsPlugins ?? false
            // Rides the context the content script already asks for, so the
            // celebration decision costs no extra round trip. The script
            // suppresses its pill for the confirmation's lifetime.
            payload["celebrateSetup"] = LunaSetupStatusStore.shared
                .shouldCelebrateSafariSetup(for: Self.host)
            payload["appName"] = LunaSetupStatusStore.shared
                .safariSetupTapAppName(for: Self.host) ?? Self.hostDisplayName
        case "annoyanceSettings":
            payload["cookieAutoDecline"] = UserDefaults(suiteName: Self.appGroupID)?
                .object(forKey: Self.cookieAutoDeclineKey) as? Bool ?? true
        case "setupCelebrationShown":
            // Written when the overlay renders, not when the decision is made: a
            // context request whose page never showed one must stay eligible.
            LunaSetupStatusStore.shared.recordSafariCelebrationShown(for: Self.host)
        case "bypassEnabled":
            // On-device unlocking is article handling. Only article-capable hosts
            // (Reader and the central app) enable the Referer ruleset and the
            // in-page reveal; the receiving Luna surface decides how to present
            // the captured article.
            payload["enabled"] = SafariPluginMessages.handler == nil
        case "saveContent":
            // The content script hands over the already-unlocked article HTML. The
            // app renders it as prefetched content instead of re-fetching a page
            // that would re-lock outside Safari.
            if let urlString = message?["url"] as? String, urlString.hasPrefix("http"),
               let html = message?["html"] as? String {
                SafariContentStore.record(urlString, html: html)
            }
        case "productSnapshot":
            guard SafariPluginMessages.handler == nil else { break }
            // Passive product-page data. It is persisted (Feature 1: seeds a
            // tracker's history at save time) and answered against the
            // app-written tracker rows and snapshot tables (Feature 3: the
            // "Was $X" history pill) in the same round trip — one page-side
            // extraction, one message. This never saves anything: nothing here
            // schedules a refresh or writes a save row.
            if let snapshot = message?["snapshot"] as? [String: Any] {
                let now = Date()
                ProductSnapshotStore.shared.record(payload: snapshot, now: now)
                if let record = ProductSnapshotStore.makeSnapshot(fromPayload: snapshot, now: now) {
                    let answer = SharedProductMatching.historyAnswer(forPageSnapshot: record)
                    payload["isTracked"] = answer.isTracked
                    payload["hasHistory"] = answer.hasHistory
                    payload["amount"] = answer.amount
                    payload["currency"] = answer.currency
                    payload["day"] = answer.day
                }
            }
        case "comparableSellers":
            guard SafariPluginMessages.handler == nil else { break }
            // "Is this cheaper somewhere else, right now?" Asked once per product
            // page, after `productSnapshot` has already recorded it. This is a
            // second round trip, not a rider on the first, because the answer may
            // take seconds (a live fan-out) while the history pill's does not — a
            // page should not wait to learn what it already knows. Completes from
            // a Task — see `comparableSellers(…)`.
            comparableSellers(message: message, context: context)
            return
        case let type? where type.hasPrefix("plugins."):
            // Every `plugins.*` message goes through the per-target seam:
            // a real answer from the central host
            // (`SafariPluginMessages+Luna.swift`), or nothing from the other
            // three (`SafariPluginMessages+None.swift`, `handler == nil`).
            if let handler = SafariPluginMessages.handler,
               handler.handle(type: type, message: message, context: context) {
                return
            }
            payload["error"] = "unsupported"
        default:
            if let urlString = message?["url"] as? String, urlString.hasPrefix("http") {
                SafariURLStore.record(urlString)
                SafariRecentHistoryStore.shared.record(urlString)
            }
        }

        complete(context, with: payload)
    }

    private func complete(_ context: NSExtensionContext, with payload: [String: Any]) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: payload]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    /// Asks the price service to look for comparable offers.
    private func comparableSellers(message: [String: Any]?, context: NSExtensionContext) {
        guard let snapshot = message?["snapshot"] as? [String: Any],
              let record = ProductSnapshotStore.makeSnapshot(fromPayload: snapshot, now: Date())
        else {
            complete(context, with: ComparableSellerFinder.messagePayload(for: nil))
            return
        }
        Task {
            let answer = await ComparableSellerFinder.answer(forPageSnapshot: record)
            self.complete(context, with: ComparableSellerFinder.messagePayload(for: answer))
        }
    }

    /// Fallback name for the "Return to …" button when no app stamped one at its
    /// setup tap. `scripts/update_safari_extension_branding.sh` rewrites this
    /// extension's own display name to its host app's at build time, so it
    /// already reads "Luna Reader", "Luna Price Tracker", and so on.
    private static var hostDisplayName: String {
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? ""
        return name.isEmpty ? "Luna" : name
    }

    /// This extension's containing app. An extension's bundle id is its host
    /// app's id plus `.safari`, which `LunaApp` resolves the same way from
    /// inside any other Luna extension. Its `storageIdentifier` is the surface
    /// name the App-Group setup keys are built from, so the two halves of the
    /// Safari hand-off meet by construction.
    private static let host = LunaApp.detect(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// The URL scheme this extension's page buttons deep-link into. Always the
    /// containing app's own scheme — an extension may only hand content to the
    /// app it is embedded in.
    private static let hostScheme = LunaDeepLink.appScheme(
        forBundleIdentifier: Bundle.main.bundleIdentifier) ?? LunaDeepLink.lunaScheme
}
