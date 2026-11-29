//
//  ShareSurfaceDriverTests.swift
//  LunaTests
//

import LunaShareSurface
import LunaMediaDownload
import LunaPriceCompare
import LunaPriceUI
import LunaReaderUI
import LunaStorage
import LunaIngest
import LunaHTMLClassification
import LunaModels
import UIKit
import XCTest
@testable import Luna

/// Drives the host-agnostic `ShareSurfaceDriver` (the extracted share/action-extension
/// ingest+present flow) with a FAKE `ExtensionHost`, so the whole "Outcome →
/// persistence + presentation" flow is asserted without the untestable
/// `NSExtensionContext` harness. Locks in the bug-3 (price UI in the extension) and
/// bug-4 (a non-downloadable platform post via the share extension persists its
/// classification, not just a bare URL) unifications.
/// Stands in for the shared ingest pipeline: `body` replaces the real
/// fetch/classify legs, so a test can hand the driver any `IngestResult` (and
/// record diagnostics from inside the pipeline the way a real leg does).
struct StubShareIngest: ShareIngestProcessing {
    let body: (IngestInput) async -> IngestResult

    func process(_ input: IngestInput) async -> IngestResult { await body(input) }
}

/// The gate for a test that is not exercising the per-app content gate at all.
struct AlwaysSupportedSurfaceGate: ShareSurfaceGating {
    func decision(for outcome: Outcome) -> SurfaceSupport.Decision { .supported }
}

/// One decision, whatever the outcome — for asserting what the driver does on
/// the far side of the gate.
struct FixedDecisionSurfaceGate: ShareSurfaceGating {
    let fixed: SurfaceSupport.Decision

    init(_ fixed: SurfaceSupport.Decision) { self.fixed = fixed }

    func decision(for outcome: Outcome) -> SurfaceSupport.Decision { fixed }
}

/// The real per-app gate, pinned to a named app instead of `Bundle.main`.
struct PinnedAppSurfaceGate: ShareSurfaceGating {
    let currentApp: LunaApp

    func decision(for outcome: Outcome) -> SurfaceSupport.Decision {
        SurfaceSupport.evaluate(owner: outcome.owningApp, current: currentApp)
    }
}

@MainActor
final class ShareSurfaceDriverTests: LegacyURLBehaviorTestCase {

    /// Records everything the driver asked the host to do, so the per-surface
    /// presentation can be asserted in isolation.
    final class FakeExtensionHost: ExtensionHost {
        var readerMode: ExtensionReaderMode?

        private(set) var presented: [UIViewController] = []
        private(set) var confirmedSaved = false
        private(set) var completedSilently = false
        private(set) var autoDownloadedURL: String?
        private(set) var error: String?

        init(isActionExtension: Bool) {
            // Mirrors `ShareViewController.readerMode`: action ext opens a reader, the
            // zero-UI share ext saves silently (nil).
            self.readerMode = isActionExtension ? .reader : nil
        }

        /// Fired for every presentation. The article leg is prepared
        /// asynchronously (the reader is handed over finished), so its test waits
        /// on this rather than reading `presented` on the next line.
        var onPresent: ((UIViewController) -> Void)?

        func presentModally(_ viewController: UIViewController) {
            presented.append(viewController)
            onPresent?(viewController)
        }
        func confirmSavedThenComplete() { confirmedSaved = true }
        func completeSilently() { completedSilently = true }
        func autoDownloadThenComplete(urlString: String) { autoDownloadedURL = urlString }
        func failOrComplete(_ message: String) { error = message }
        func openURL(_ url: URL) {}
    }

    private var scratch: URL!
    private var store: SavesStore!

    override func setUp() {
        super.setUp()
        // The driver reaches kind presentation through `ShareKindPresenters`;
        // register the production-shaped presenters explicitly (the test bundle
        // may hold its own framework copies, so no entry-class registration is
        // visible here).
        ShareKindPresenterTestSupport.registerAll()
        // No fan-out unless a test asks for one. The test host is the central
        // Luna app, so `ProductKindComposition.install()` has already put the
        // LIVE runner in place — leaving it there would put real retailer
        // traffic behind an assertion about presentation.
        SellerComparisonRunner.installed = nil
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareSurfaceDriver-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        store = SavesStore(containerURL: scratch)
    }

    override func tearDown() {
        SellerComparisonRunner.installed = nil
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private func url(_ string: String) -> URL {
        guard let url = URL(string: string) else { fatalError("bad test URL: \(string)") }
        return url
    }

    /// Seeds an item for `urlString` and returns the driver + host wired to the test
    /// store (no live pipeline — `present` is called directly with a fixed Outcome).
    /// The surface gate is pinned to `.supported` — these tests exercise the per-
    /// outcome presentation/persistence logic, not the per-app content gate
    /// (see `ShareSurfaceDriverSurfaceTests` for that).
    private func makeDriver(isActionExtension: Bool) -> (ShareSurfaceDriver, FakeExtensionHost) {
        let host = FakeExtensionHost(isActionExtension: isActionExtension)
        let driver = ShareSurfaceDriver(
            host: host, store: store, surfaceGate: AlwaysSupportedSurfaceGate())
        return (driver, host)
    }

    private func sampleContent() -> ArticleContent {
        ArticleContent(title: "T", blocks: [.init(kind: .paragraph, text: "x", links: [])])
    }

    private func sampleProduct() -> ProductInfo {
        ProductInfo(name: "Widget", priceAmount: 42, priceCurrency: "USD",
                    imageURL: nil, brand: nil, productID: nil)
    }

    // MARK: - Bug 4: a non-downloadable platform post via the share extension
    // persists its classification

    /// The zero-UI share extension, given a `.social` outcome for a platform
    /// `MediaDownloadablePlatform` doesn't support (Bluesky), must PERSIST the
    /// classification (platform + item id) to the shared store — not drop it to a
    /// bare URL the main app has to re-classify. Before the fix, a non-downloadable
    /// post routed straight to auto-download and saved only the plain URL.
    func testShareExtensionPersistsNonDownloadablePlatformClassification() {
        let urlString = "https://bsky.app/profile/someone/post/123"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: false)

        driver.present(.social(.bluesky, itemID: "123"), url: url(urlString))

        let saved = store.item(forURLString: urlString)
        XCTAssertEqual(saved?.platform, .bluesky,
                       "the share extension must persist the platform classification")
        XCTAssertEqual(saved?.platformItemID, "123")
        XCTAssertEqual(saved?.state, .ready, "a classified post is a complete save")
        XCTAssertEqual(host.autoDownloadedURL, urlString,
                       "a non-downloadable platform still takes the (no-op) auto-download/confirm path")
    }

    /// A downloadable social post in the share extension persists its platform +
    /// item id and opens the same explicit media-download UI as the action extension.
    func testShareExtensionPresentsDownloadUIForSocialMedia() {
        let urlString = "https://x.com/jack/status/20"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: false)

        driver.present(.social(.x, itemID: "20"), url: url(urlString))

        let saved = store.item(forURLString: urlString)
        XCTAssertEqual(saved?.contentPlatform, .x)
        XCTAssertEqual(saved?.platformItemID, "20")
        XCTAssertTrue(host.presented.first is SavedNonTextualViewController)
        XCTAssertNil(host.autoDownloadedURL)
    }

    /// TikTok is a video platform but is not a social post. Its identity must
    /// survive extension presentation so it receives the download UI.
    func testShareExtensionPresentsDownloadUIForTikTokVideo() {
        let urlString = "https://www.tiktok.com/@u/video/7212345678901234567"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: false)

        driver.present(.video(.tiktok, itemID: "7212345678901234567"), url: url(urlString))

        XCTAssertEqual(store.item(forURLString: urlString)?.contentPlatform, .tiktok)
        XCTAssertTrue(host.presented.first is SavedNonTextualViewController)
        XCTAssertNil(host.autoDownloadedURL)
    }

    /// YouTube is not a special extension embed/poster case. It follows the same
    /// shared video outcome into the extension's normal media playback controls.
    func testBothExtensionsPresentStandardDownloadUIForYouTubeVideo() {
        let urlString = "https://youtu.be/dQw4w9WgXcQ?t=30"

        for isActionExtension in [false, true] {
            if let existing = store.item(forURLString: urlString) {
                store.delete(existing)
            }
            _ = store.add(urlString: urlString)
            let (driver, host) = makeDriver(isActionExtension: isActionExtension)

            driver.present(
                .video(.youtube, itemID: "dQw4w9WgXcQ"),
                url: url(urlString))

            let saved = store.item(forURLString: urlString)
            XCTAssertEqual(saved?.contentPlatform, .youtube)
            XCTAssertEqual(saved?.platformItemID, "dQw4w9WgXcQ")
            XCTAssertTrue(host.presented.first is SavedNonTextualViewController)
            XCTAssertFalse(host.presented.contains { $0 is ShareReaderViewController })
            XCTAssertNil(host.autoDownloadedURL)
        }
    }

    /// The action extension shows the saved-non-textual screen for a video (the reader
    /// VC must never see a video) AND persists the classification.
    func testActionExtensionVideoShowsSavedNonTextualAndPersists() {
        let urlString = "https://www.tiktok.com/@u/video/7212345678901234567"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: true)

        driver.present(.video(.tiktok, itemID: "7212345678901234567"), url: url(urlString))

        XCTAssertTrue(host.presented.first is SavedNonTextualViewController,
                      "action ext shows the saved-non-textual screen for a video")
        XCTAssertFalse(host.presented.contains { $0 is ShareReaderViewController },
                       "a video must NEVER reach the article reader")
        XCTAssertEqual(store.item(forURLString: urlString)?.platformItemID, "7212345678901234567")
    }

    // MARK: - Bug 3: the action extension presents the price-tracking UI

    /// A `.product` outcome must PRESENT the same price-tracking editor the main app
    /// shows (within the extension host), not just save silently. The tracker is
    /// persisted and the editor is presented.
    func testActionExtensionProductPresentsPriceEditor() {
        let urlString = "https://www.amazon.com/dp/B0ACME1234"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: true)

        driver.present(.product(sampleProduct(), html: "<html></html>"), url: url(urlString))

        XCTAssertTrue(host.presented.first is PriceTrackingViewController,
                      "the extension must present the price-tracking editor for a product")
        XCTAssertNotNil(store.item(forURLString: urlString)?.priceTracker,
                        "the tracker is persisted before presenting the editor")
    }

    /// The zero-UI share extension ALSO presents the price editor (same unified flow).
    func testShareExtensionProductPresentsPriceEditor() {
        let urlString = "https://www.amazon.com/dp/B0ACME1234"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: false)

        driver.present(.product(sampleProduct(), html: "<html></html>"), url: url(urlString))

        XCTAssertTrue(host.presented.first is PriceTrackingViewController)
        XCTAssertNotNil(store.item(forURLString: urlString)?.priceTracker)
    }

    /// **Nobody waits for the fan-out.** The editor opens on the one seller the
    /// user was looking at, immediately, and the run goes out behind it — a
    /// share sheet held open for half a minute of other people's web servers is
    /// a share sheet that looks broken. What the editor carries instead is the
    /// pending marker, which is where its "checking for other sellers" row and
    /// the app's resume-after-death both come from.
    func testProductEditorOpensImmediatelyAndLeavesTheFanOutRunning() async {
        let urlString = "https://www.amazon.com/dp/B0ACME1234"
        _ = store.add(urlString: urlString)
        let (driver, host) = makeDriver(isActionExtension: true)
        let landed = expectation(description: "seller attached")
        let (releaseResults, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let runner = StubSellerFanOutRunner(results: [
            ComparableSellerResult(
                sellerID: "target", sellerName: "Target", domain: "target.example",
                url: URL(string: "https://target.example/p/1")!, price: 38, currency: "USD",
                productName: "Widget", identifiers: ProductIdentifiers(),
                imageURL: nil, confidence: .gtin, source: .directory),
        ])
        runner.beforeResults = { for await _ in releaseResults {} }
        runner.afterEachResult = { landed.fulfill() }
        SellerComparisonRunner.installed = runner

        driver.present(.product(sampleProduct(), html: "<html></html>"), url: url(urlString))

        XCTAssertTrue(
            host.presented.first is PriceTrackingViewController,
            "the editor is up before the fan-out has said anything")
        XCTAssertNotNil(
            store.item(forURLString: urlString)?.priceTracker?.pendingComparison,
            "and the list has something to show a waiting row from")
        release.finish()
        await fulfillment(of: [landed], timeout: 5)
    }

    func testGoogleShoppingProductPersistsSellerURLsAsTrackerStores() {
        let googleURL = url("https://www.google.com/search?q=mova+v50+complete+vs+ultr&udm=28&shopmd=1")
        _ = store.add(urlString: googleURL.absoluteString)
        let (driver, host) = makeDriver(isActionExtension: false)
        let product = ProductInfo(
            name: "Mova V50 Ultra Robotic Vacuum and Mop",
            priceAmount: 1098,
            priceCurrency: "AUD",
            imageURL: nil,
            brand: nil,
            productID: nil,
            sellers: [
                ProductSellerInfo(
                    url: url("https://www.amazon.com.au/MOVA-V50-Ultra-Auto-Empty-Robot/dp/B0F1234567"),
                    price: ProductPrice(amount: 1099, currency: "AUD")),
                ProductSellerInfo(
                    url: url("https://www.harveynorman.com.au/mova-v50-ultra-robotic-vacuum-and-mop.html"),
                    price: ProductPrice(amount: 1098, currency: "AUD")),
                ProductSellerInfo(
                    url: url("https://au.mova-tech.com/products/mova-v50-ultra-robot-vacuum"),
                    price: ProductPrice(amount: 1099, currency: "AUD")),
            ])

        driver.present(.product(product, html: "<html></html>"), url: googleURL)

        XCTAssertTrue(host.presented.first is PriceTrackingViewController)
        let tracker = store.items().first?.priceTracker
        XCTAssertEqual(tracker?.stores.map(\.urlString), [
            "https://www.amazon.com.au/MOVA-V50-Ultra-Auto-Empty-Robot/dp/B0F1234567",
            "https://www.harveynorman.com.au/mova-v50-ultra-robotic-vacuum-and-mop.html",
            "https://au.mova-tech.com/products/mova-v50-ultra-robot-vacuum",
        ])
        XCTAssertEqual(tracker?.stores.map(\.lastPrice), [1099, 1098, 1099])
        XCTAssertEqual(tracker?.initialPrice, 1098)
        XCTAssertFalse(tracker?.stores.contains { $0.urlString.contains("google.com") } ?? true)
    }

    // MARK: - Article / failure parity

    /// The action extension presents the in-sheet reader for an article and persists
    /// the content; the share extension completes with no UI.
    ///
    /// What it presents is the FINISHED reader, never a loading screen: the
    /// article is prepared behind the host's own spinner, so the surface
    /// never shows a second loading state.
    func testArticlePresentationDiffersByHostButPersistsBoth() {
        let urlString = "https://example.com/story"

        _ = store.add(urlString: urlString)
        let (actionDriver, actionHost) = makeDriver(isActionExtension: true)
        let presentedReader = expectation(description: "reader presented")
        actionHost.onPresent = { _ in presentedReader.fulfill() }
        actionDriver.present(.article(sampleContent(), html: "<html></html>"), url: url(urlString))
        wait(for: [presentedReader], timeout: 5)
        XCTAssertTrue(actionHost.presented.first is ReaderViewController,
                      "action ext opens the in-sheet reader for an article")
        XCTAssertFalse(actionHost.presented.contains { $0 is ShareReaderViewController },
                       "no intermediate loading screen between the spinner and the article")

        // Fresh store item for the share-extension leg.
        store.delete(store.item(forURLString: urlString)!)
        _ = store.add(urlString: urlString)
        let (shareDriver, shareHost) = makeDriver(isActionExtension: false)
        shareDriver.present(.article(sampleContent(), html: "<html></html>"), url: url(urlString))
        XCTAssertTrue(shareHost.completedSilently, "share ext must show no UI for an article")
        XCTAssertFalse(shareHost.confirmedSaved)
        XCTAssertTrue(shareHost.presented.isEmpty)
    }

    func testFailedResharePreservesAnAlreadyReadableSave() {
        let urlString = "https://example.com/resolved"
        let item = store.add(urlString: urlString)
        let content = sampleContent()
        XCTAssertEqual(store.saveContent(content, for: item).state, .ready)

        let (driver, host) = makeDriver(isActionExtension: true)
        driver.present(.failed(.notReadable), url: url(urlString))

        XCTAssertEqual(store.item(withID: item.id)?.state, .ready)
        XCTAssertNil(SaveFailureStore.shared.record(for: item.id))
        XCTAssertTrue(host.presented.contains { $0 is RescueFailureViewController })
    }

    func testUnclassifiedIngestKeepsBothExtensionsOpenWithARescueCard() async {
        let previousPolicy = URLBehaviorPolicy.pluginsOnly
        let previousStage = IngestPipeline.pluginStage
        URLBehaviorPolicy.pluginsOnly = true
        IngestPipeline.pluginStage = nil
        defer {
            URLBehaviorPolicy.pluginsOnly = previousPolicy
            IngestPipeline.pluginStage = previousStage
        }
        for isActionExtension in [false, true] {
            let address = url("https://example.test/unclassified-\(isActionExtension)")
            let item = store.add(urlString: address.absoluteString)
            let (driver, host) = makeDriver(isActionExtension: isActionExtension)
            await driver.ingestAndPresent(originalURL: address)

            XCTAssertEqual(store.item(withID: item.id)?.state, .failed)
            XCTAssertEqual(SaveFailureStore.shared.record(for: item.id)?.reason, .unclassified)
            XCTAssertTrue(host.presented.contains { $0 is RescueFailureViewController })
            XCTAssertFalse(host.confirmedSaved)
            XCTAssertFalse(host.completedSilently)
            store.delete(item)
        }
    }

    func testUnclassifiedResharePreservesAnExistingPluginLock() {
        let address = url("https://example.test/locked")
        let item = store.add(urlString: address.absoluteString)
        store.markPluginLocked(item.id, pluginID: "app.luna.web", title: "Waiting")
        let (driver, host) = makeDriver(isActionExtension: false)
        driver.present(.failed(.unclassified), url: address)

        XCTAssertEqual(store.item(withID: item.id)?.isPluginLocked, true)
        XCTAssertNil(SaveFailureStore.shared.record(for: item.id))
        XCTAssertFalse(host.confirmedSaved)
    }

    func testFailedKeepsBothExtensionsOpenWithARescueCard() {
        let urlString = "https://example.com/dead"

        _ = store.add(urlString: urlString)
        let (actionDriver, actionHost) = makeDriver(isActionExtension: true)
        actionDriver.present(.failed(nil), url: url(urlString))
        XCTAssertTrue(actionHost.presented.contains { $0 is RescueFailureViewController },
                      "action ext presents the rescue hand-off card on failure")
        XCTAssertFalse(actionHost.confirmedSaved, "never a misleading Saved on failure")
        XCTAssertFalse(actionHost.completedSilently)
        XCTAssertEqual(store.item(forURLString: urlString)?.state, .failed)

        store.delete(store.item(forURLString: urlString)!)
        _ = store.add(urlString: urlString)
        let (shareDriver, shareHost) = makeDriver(isActionExtension: false)
        shareDriver.present(.failed(nil), url: url(urlString))
        XCTAssertFalse(shareHost.completedSilently)
        XCTAssertFalse(shareHost.confirmedSaved)
        XCTAssertTrue(shareHost.presented.contains { $0 is RescueFailureViewController })
        XCTAssertEqual(store.item(forURLString: urlString)?.state, .failed)
    }
}
