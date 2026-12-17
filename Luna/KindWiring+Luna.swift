//
//  KindWiring+Luna.swift
//  Luna
//
//  Per-app composition root. It registers the per-kind processors, ingestor
//  handlers, and UI/lifecycle seams this app's target links. Each app target
//  compiles exactly one `KindWiring` variant — the synchronized group excludes
//  the others by membership exception — so the registries and the static
//  lifecycle API below mirror this app's own link set.
//

import LunaBundledPlugins
import LunaAppConfig
import LunaDesignSystem
import LunaIngest
import LunaMailAccount
import LunaPluginExport
import LunaPluginIngest
import LunaPluginTransport
import LunaPluginUI
import LunaPluginKit
import LunaModels
import LunaPriceUI
import LunaReaderUI
import LunaSaves
import LunaSavesUI
import LunaSend
import LunaSocialUI
import LunaStorage
import UIKit

enum KindWiring {
    /// Migration only — onboarding stores nothing (see
    /// `OnboardingLegacyDemoSweeping`).
    private static let legacyOnboardingDemoSave: any OnboardingLegacyDemoSweeping =
        BundledLunaArticle.LegacySweep()

    /// Only registrations needed to construct the saved-card hierarchy.
    @MainActor
    static func installPresentation() {
        #if DEBUG
        AppOnboardingStore.shared.resetIfRequested()
        // Staged mode's catalogs follow the same rule as the kind packs: a
        // kind's stages live with that kind, and this app installs the ones
        // for the kinds it links (`claudedocs/staging.md`). This is a no-op
        // unless the app launches with `-LunaStage`.
        SharedStageCatalog.install()
        ArticleStageCatalog.install()
        EmailStageCatalog.install()
        ProductStageCatalog.install()
        PluginStageCatalog.install()
        #endif
        ArticleKindComposition.install()
        CardKindPresenters.article = ArticleCardPresenter()
        ProductKindComposition.install()
        CardKindPresenters.product = ProductCardPresenter()
        ArticleShellWiring.installPresentation()
    }

    @MainActor
    static func install(installPlugins: (@MainActor () -> Void)? = nil) {
        // The Luna file intake seam. Every root installs a witness, so a
        // `.luna` file reaching a surface is always accounted for; the
        // recovery and plugin surfaces each install their own half.
        LunaFileIntake.recoveryHandler = RecoveryFileIntake()
        LunaFileIntake.pluginHandler = PluginDraftFileIntake(
            presenter: AppPluginDraftReviewRoute(), launcher: LLMLauncher.shared)

        if let installPlugins { installPlugins() } else { installFullPluginComposition() }
        installPluginRecoveryRoute()
        // A destination plugin's "Auto-send" row opens the app shell's
        // per-capture-source screen, which LunaPluginUI cannot see.
        PluginDestinationAutoSend.presenter = PluginAutoSendRoute()
        // The double save's Kindle setup step, replaced after
        // `ArticleShellWiring.install`. Kindle is a PLUGIN here, and the Swift
        // screen writes `KindleSendSettings.kindleAddress`, which reaches the
        // plugin only at the next launch's migration — so an address typed
        // there left the destination unconfigured for the rest of the session.
        DoubleSaveSettingsSupport.kindleSetupLauncher = PluginKindleSetupRoute()

        // The app-shell half of each kind installs from the same files each
        // single-kind app uses (`ArticleShellWiring` and its siblings), so the
        // central app can't drift from the app that specializes in that kind.
        ArticleShellWiring.install()
        ProductShellWiring.install()
        TranscriptionShellWiring.install()
        // A Luna email carrying a price tracker shows its graph as an image —
        // the one seam that needs an article-app capability (email) and a
        // product-app one (the graph) at once, so it belongs to neither leg.
        EmailShareCenter.priceGraphSnapshot = TrackerEmailGraphRenderer()
    }

    @MainActor private static var didMigrateTransport = false

    @MainActor
    static func installAsync() async {
        await PluginPlatformComposition.installAsync(
            processKind: .app,
            bundledPluginsBundle: LunaBundledPluginsBundle.bundle,
            additionalBridges: {
                PluginUIComposition.bridges(processKind: .app, scheduler: $0)
                    + PluginTransportComposition.bridges(processKind: .app, scheduler: $0)
                    + PluginExportComposition.bridges(processKind: .app, scheduler: $0)
            })
        await Task.detached(priority: .utility) {
            PluginTransportComposition.install()
            PluginExportComposition.migrateLegacySettings()
        }.value
        didMigrateTransport = true
        installPluginAppWitnesses(migrateLegacySettings: false)
        install(installPlugins: {})
    }

    /// The plugin platform's full composition for this app: the runtime plus
    /// every bridge tier `Luna` links (UI, transport, export) and the two
    /// app-only witnesses that ride on top of it. `install()` calls this once
    /// at launch; `PluginPlatformBootTests.tearDown` calls it again after a
    /// test installs a bare platform of its own, so the suites that run after
    /// it find the shipped composition rather than one missing `luna.ui`,
    /// `luna.browser`, `luna.settings` and every export/transport bridge.
    @MainActor
    static func installFullPluginComposition() {
        PluginPlatformComposition.install(
            processKind: .app,
            bundledPluginsBundle: LunaBundledPluginsBundle.bundle,
            additionalBridges: {
                PluginUIComposition.bridges(processKind: .app, scheduler: $0)
                    + PluginTransportComposition.bridges(processKind: .app, scheduler: $0)
                    + PluginExportComposition.bridges(processKind: .app, scheduler: $0)
            })
        installPluginAppWitnesses()
    }

    @MainActor
    private static func installPluginAppWitnesses(migrateLegacySettings: Bool = true) {
        PluginUIComposition.installAppWitnesses()
        PluginDetailScreen.accessoryRecovery = { id in
            guard id == PluginTransportComposition.xteinkPluginID,
                  let center = PluginTransportComposition.centers?.existingCenter(pluginID: id),
                  await center.needsAccessoryAccess() else { return nil }
            return UIAction(title: L10n.string("Settings_xteink_reconnect")) { _ in
                Task { @MainActor in await offerXteinkRecovery(requested: true) }
            }
        }
        // The export tier reads the runtime the call above built, so it comes
        // after it. It also retires the Swift destinations its plugins take
        // over — `KindleDestination` is the Kindle plugin's now.
        PluginExportComposition.install(
            recipientPicker: PluginMailRecipientPrompt(),
            migrateLegacySettings: migrateLegacySettings)
    }

    /// The failed card's "Create Plugin…". The request starts from what this
    /// save already knows — the URL, why it failed, and which plugins claim the
    /// host — so the user describes the site rather than retyping it.
    @MainActor
    private static func installPluginRecoveryRoute() {
        FailedSavePluginRecovery.present = { itemID, url, presenter in
            let matched = PluginPlatformServices.invoker?
                .matchedPlugins(forHost: url.host ?? "").map(\.id) ?? []
            let failure = SaveFailureReason.rescueSentence(
                SaveFailureStore.shared.record(for: itemID)?.reason, attempted: .article)
            let screen = PluginCreateViewController(
                prefill: PluginCreateViewController.prefill(
                    url: url, failure: failure, matchedPluginIDs: matched),
                launcher: LLMLauncher.shared)
            if let navigation = presenter.navigationController {
                navigation.pushViewController(screen, animated: true)
            } else {
                presenter.present(
                    UINavigationController(rootViewController: screen), animated: true)
            }
        }
    }

    /// Where an arriving plugin draft is read: the deck's own navigation stack
    /// when there is one, else a modal over whatever is frontmost.
    private final class AppPluginDraftReviewRoute: PluginDraftReviewPresenting {
        @MainActor
        func presentPluginDraftReview(_ screen: PluginDraftReviewViewController) {
            guard let presenter = PluginExportTopPresenter.current() else { return }
            if let navigation = presenter.navigationController {
                navigation.pushViewController(screen, animated: true)
            } else {
                presenter.present(
                    UINavigationController(rootViewController: screen), animated: true)
            }
        }

        @MainActor
        func dismissPluginDraftReview(_ screen: PluginDraftReviewViewController) {
            if let navigation = screen.navigationController,
               navigation.viewControllers.first !== screen {
                navigation.popViewController(animated: true)
            } else {
                screen.dismiss(animated: true)
            }
        }
    }

    /// The Kindle plugin's own settings screen, where its address lives.
    /// A removed plugin has no native setup fallback in core Luna.
    private struct PluginKindleSetupRoute: KindleSetupPresenting {
        @MainActor
        func presentKindleSetup(from presenter: UIViewController) {
            guard EmailAccountStore.shared.isConfigured else {
                EmailAndKindleSettingsScreen.pushForAccountSetup(from: presenter)
                return
            }
            guard let catalog = PluginPlatformServices.catalog,
                  let listing = catalog.listing(pluginID: KindlePlugin.pluginID)
            else {
                return
            }
            presenter.navigationController?.pushViewController(
                PluginDetailScreen(
                    listing: listing, catalog: catalog,
                    settingsStore: PluginPlatformServices.settings ?? NullPluginSettingsStore(),
                    invoker: PluginPlatformServices.invoker),
                animated: true)
        }
    }

    /// The per-capture-source auto-send screen for a destination plugin.
    private struct PluginAutoSendRoute: PluginDestinationAutoSendPresenting {
        @MainActor
        func presentAutoSend(
            destinationID: String, displayName: String, from presenter: UIViewController
        ) {
            presenter.navigationController?.pushViewController(
                AutoSendBySourceScreen(
                    destinationID: destinationID, destinationName: displayName),
                animated: true)
        }
    }

    /// `luna.mail`'s recipient picker, for a plugin message that named none.
    ///
    /// The picker reports only a SEND. A cancel just dismisses it, so the
    /// dismissal is what reports the cancel — otherwise the plugin's promise
    /// would never settle.
    private final class PluginMailRecipientPrompt: PluginMailRecipientPicking {
        @MainActor
        func pickMailRecipients(subject: String) async -> [String]? {
            guard let presenter = PluginExportTopPresenter.current() else { return nil }
            let answered = OneAnswer()
            return await withCheckedContinuation { continuation in
                let picker = RecipientPickerViewController { emails in
                    guard answered.claim() else { return }
                    continuation.resume(returning: emails.isEmpty ? nil : emails)
                }
                let navigation = UINavigationController(rootViewController: picker)
                presenter.present(navigation, animated: true)
                Task { @MainActor in
                    while navigation.presentingViewController != nil {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                    guard answered.claim() else { return }
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Lets exactly one of two racing paths resume a continuation.
    @MainActor
    private final class OneAnswer {
        private var taken = false
        func claim() -> Bool {
            guard !taken else { return false }
            taken = true
            return true
        }
    }

    /// The tracker email's hero image, drawn by the product module's snapshot
    /// renderer.
    private struct TrackerEmailGraphRenderer: PriceGraphEmailRendering {
        @MainActor
        func jpegData(for tracker: PriceTracker) -> Data? {
            PriceGraphEmailSnapshot.jpegData(for: tracker)
        }
    }

    // MARK: - Root UI shape

    /// The all-kinds card deck, wrapped in the window-level audio mini-player
    /// host. Read-aloud is an article-app feature; the bar floats above the
    /// bottom safe area, survives every push and pop, and hides while idle.
    static func makeRootViewController() -> UIViewController {
        let content: UIViewController = ArticleCardsViewController()
        let nav = UINavigationController(rootViewController: content)
        return MiniPlayerHostViewController(content: nav)
    }

    static func mainNavigationController(of root: UIViewController) -> UINavigationController? {
        if let host = root as? MiniPlayerHostViewController {
            return host.contentNavigationController
        }
        return root as? UINavigationController
    }

    @MainActor
    static func openPriceTrackerAddSeller(
        itemID: UUID, navigationController: UINavigationController
    ) {
        ProductShellWiring.openAddSeller(
            itemID: itemID, navigationController: navigationController)
    }

    static func settingsCategories() -> [SettingsCategory] {
        [
            SettingsCategory(title: L10n.string("Common_reader"), symbol: "textformat.size") { ReaderSettingsScreen() },
            SettingsCategory(title: L10n.string("Common_audio"), symbol: "headphones") { AudioSettingsScreen() },
            SettingsCategory(
                title: L10n.string("Common_email"),
                symbol: "envelope",
                detail: {
                    EmailAccountStore.shared.authenticationIssue == nil
                        ? nil : L10n.string("Common_signInRequired")
                }
            ) { EmailAndKindleSettingsScreen() },
            PluginsSettingsCategory.make(),
        ]
    }

    // MARK: - Lifecycle (called by AppDelegate/SceneDelegate at fixed points)

    /// Drains what the Safari content script queued through
    /// `plugins.queueModel` (`claudedocs/plans/plugin-platform.md` §13.1).
    static func drainPendingPluginModels() {
        PluginModelDrain.run(
            productInfoBuilder: PluginProductInfoBuilder.make(from:imageURL:))
    }

    /// Drains Safari's bounded plugin-recovery case and opens the create
    /// screen on it. The App-Group row is consumed only after this app route
    /// lands; if opening Luna fails, Safari keeps its ordinary save path and
    /// the case remains available for a later launch.
    @MainActor
    static func openPendingPluginRecoveryCase(caseID: UUID) {
        guard let handoff = PluginRecoveryHandoffStore.shared.take(caseID: caseID),
              let url = URL(string: handoff.validationURL),
              let presenter = PluginExportTopPresenter.current()
        else { return }
        let screen = PluginCreateViewController(
            prefill: PluginCreateViewController.prefill(
                url: url, failure: handoff.recoveryCase.failureReason,
                matchedPluginIDs: handoff.recoveryCase.matchingPlugins.map(\.id)),
            launcher: LLMLauncher.shared)
        if let navigation = presenter.navigationController {
            navigation.pushViewController(screen, animated: true)
        } else {
            presenter.present(UINavigationController(rootViewController: screen), animated: true)
        }
    }

    /// The extension's LLM hand-off, arriving as `<scheme>://llm?item=…` when
    /// the extension's own open was refused.
    @MainActor
    static func openLLMHandoff(itemID: UUID) {
        LLMHandoffResume.open(itemID: itemID)
    }

    @MainActor
    static func appDidLaunch() {
        legacyOnboardingDemoSave.sweepLegacyDemoSave()
        ArticleShellWiring.appDidLaunch()
        Task { @MainActor in PluginUnlockFlow.resumeCompleted() }
        ProductShellWiring.appDidLaunch()
        TranscriptionShellWiring.appDidLaunch()
        restoreBluetooth()
    }

    @MainActor
    static func restoreBluetooth() {
        // Xteink is a bundled PLUGIN in this app: `xteink.js` owns the
        // rendezvous sweep, the transfer and the settings screen, and its
        // `luna.bluetooth` center opens the standing connect a short wake
        // window needs. Keep the legacy Swift central dormant.
        if !didMigrateTransport {
            PluginTransportComposition.install()
            didMigrateTransport = true
        }
        PluginTransportComposition.appDidLaunch()
    }

    @MainActor private static var offeredXteinkRecovery = false

    /// Ask only in an active scene. Bluetooth restoration launches must
    /// never interrupt the user or wait for the system picker.
    @MainActor
    static func offerXteinkRecovery(requested: Bool = false) async {
        let id = PluginTransportComposition.xteinkPluginID
        guard requested || !offeredXteinkRecovery,
              let center = PluginTransportComposition.centers?.existingCenter(pluginID: id),
              await center.needsAccessoryAccess(),
              requested || !offeredXteinkRecovery, UIApplication.shared.applicationState == .active,
              let presenter = PluginTopPresenter.current(), presenter.viewIfLoaded?.window != nil,
              !(presenter is UIAlertController) else { return }
        offeredXteinkRecovery = true
        SharedDiagnosticLog.record("Saved reader has no iOS accessory authorization", category: "xteink")
        let alert = UIAlertController(
            title: L10n.string("Settings_xteink_reconnectTitle"),
            message: L10n.string("Settings_xteink_reconnectMessage"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.string("Common_notNow"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.string("Settings_xteink_pairConfirm"), style: .default) { _ in
            Task { @MainActor in
                do {
                    try await center.restoreAccessoryAccess(
                        displayName: L10n.string("Settings_xteink_pickerAccessoryName"))
                } catch {
                    SharedDiagnosticLog.record("Access recovery failed: \(error)", category: "xteink")
                    let failure = UIAlertController(
                        title: L10n.string("Settings_xteink_pairFailedTitle"),
                        message: L10n.string("Settings_xteink_reconnectFailed"), preferredStyle: .alert)
                    failure.addAction(UIAlertAction(title: L10n.string("Common_ok"), style: .default))
                    PluginTopPresenter.current()?.present(failure, animated: true)
                }
            }
        })
        presenter.present(alert, animated: true)
    }

    static func appDidEnterBackground() {
        ArticleShellWiring.appDidEnterBackground()
        ProductShellWiring.appDidEnterBackground()
    }

    static func sceneDidForeground() {
        // An extension can install a plugin while this app is suspended, so the
        // runtime re-reads the App-Group store when its change token moved.
        Task { @MainActor in PluginPlatformComposition.reloadIfStoreChanged() }
        Task { @MainActor in PluginUnlockFlow.resumeCompleted() }
        ArticleShellWiring.sceneDidForeground()
        drainPendingPluginModels()
        PluginTransportComposition.sceneDidForeground()
        TranscriptionShellWiring.sceneDidForeground()
    }

    static func savesDidChange() {
        TranscriptionShellWiring.savesDidChange()
    }

    static func wifiBecameAvailable() {
        ArticleShellWiring.resumeIncompletePreloads()
        // An ereader receives over local Wi-Fi, so joining a network is a
        // delivery opportunity for queued sends.
        ArticleShellWiring.retryPendingSends()
    }

    static func retryPendingArticleSends() {
        ArticleShellWiring.retryPendingSends()
    }

    /// Runs one price-refresh pass and returns the processed-tracker count.
    /// Non-nil only in product-handling apps; its presence is what arms the
    /// price-refresh BGTask registration/scheduling in AppDelegate.
    static let priceRefreshRunner: (any PriceRefreshRunning)? =
        ProductShellWiring.priceRefreshRunner

    #if DEBUG
    /// `-openArchive <url>` debug root: the interactive archive reader.
    static func debugArchiveReaderRoot(articleURL: URL) -> UIViewController? {
        ArticleShellWiring.debugArchiveReaderRoot(articleURL: articleURL)
    }
    #endif
}
