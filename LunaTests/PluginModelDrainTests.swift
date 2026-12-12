//
//  PluginModelDrainTests.swift
//  LunaTests
//

@testable import Luna
import LunaHTMLClassification
import LunaIngest
import LunaModels
import LunaPluginKit
import LunaSaves
import LunaStorage
import LunaURLClassification
import XCTest

// MARK: - Fakes


private final class FakeIngestorArticleHandling: IngestorArticleHandling {
    private(set) var persistedContent: ArticleContent?
    private(set) var persistedURL: URL?
    func persistArticle(
        _ content: ArticleContent, html: String, for item: SavedItem, url: URL, store: SavesStore
    ) async {
        persistedContent = content
        persistedURL = url
    }
    func ingestDocument(_ item: SavedItem, store: SavesStore) async {}
    func backfillMissingWebArchives(store: SavesStore) {}
    func backfillMissingThumbnails(store: SavesStore) {}
    func preloadPasteboard(content: ArticleContent, sourceURL: URL) {}
    func doubleSaveDestinationIDs() -> [String] { [] }
    func sendToDestination(_ item: SavedItem, destinationID: String) async {}
    func isDestinationConfigured(_ destinationID: String) -> Bool { false }
}

private final class FakeIngestorProductHandling: IngestorProductHandling {
    private(set) var ingestedProduct: ProductInfo?
    func ingestProductTracker(_ item: SavedItem, url: URL, product: ProductInfo, store: SavesStore) async {
        ingestedProduct = product
    }
}


private final class FakeArticleAdopter: ArticleModelAdopting {
    var next: PluginAdoptedOutcome = .article(
        ArticleContent(title: "A page", blocks: [
            .init(kind: .paragraph, text: String(repeating: "x", count: 20), links: []),
        ]), sourceHTML: "<p>x</p>")
    func adopt(
        _ model: ArticleModel, url: URL, page: CapturedPage, pluginID: String
    ) async -> PluginAdoptedOutcome { next }
}

private final class FakeProductAdopter: ProductModelAdopting {
    var next: PluginAdoptedOutcome?
    func adopt(_ model: ProductModel, url: URL, pluginID: String) async -> PluginAdoptedOutcome {
        next ?? .declined
    }
}

/// Swaps the three handler slots for the duration of one test and restores
/// them, the `IngestorKindHandlers` twin of `PluginAdopterScope`.
private struct IngestorHandlerScope {
    private let article: IngestorArticleHandling?
    private let product: IngestorProductHandling?

    init() {
        article = IngestorKindHandlers.article
        product = IngestorKindHandlers.product
    }

    func restore() {
        IngestorKindHandlers.article = article
        IngestorKindHandlers.product = product
    }
}

/// What `PluginModelDrain` does with a Safari plugin walk's hand-off
/// (`claudedocs/plans/plugin-platform.md` §13.1): adopts the Model, maps the
/// result onto `Outcome`, and reaches the SAME `IngestorKindHandlers`/
/// `SavesIngestor` path a same-process save would.
@MainActor
final class PluginModelDrainTests: XCTestCase {

    private var directory: URL!
    private var store: SavesStore!
    private var ingestor: SavesIngestor!
    private var adopterScope = PluginAdopterScope()
    private var handlerScope = IngestorHandlerScope()

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = SavesStore(containerURL: directory)
        ingestor = SavesIngestor(store: store)
        adopterScope = PluginAdopterScope()
        handlerScope = IngestorHandlerScope()
        PluginModelAdopters.article = nil
        PluginModelAdopters.product = nil
    }

    override func tearDown() {
        adopterScope.restore()
        handlerScope.restore()
        store = nil
        ingestor = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func productInfoBuilder(_ model: ProductModel, _ imageURL: URL?) -> ProductInfo {
        ProductInfo(
            name: model.name, priceAmount: model.price.amount,
            priceCurrency: model.price.currency, imageURL: imageURL ?? model.imageURL,
            brand: model.brand, productID: model.productID,
            identifiers: ProductIdentifiers(), sellers: [])
    }

    private func row(kind: String, extra: String, pluginID: String = "app.luna.test", originalURL: String? = nil) -> PendingPluginModel {
        PendingPluginModel(
            urlString: "https://example.com/p/abc",
            modelJSON: #"{"kind":"\#(kind)",\#(extra)}"#,
            pluginID: pluginID, originalURLString: originalURL)
    }

    // MARK: - Media



    // MARK: - Article

    func testAnArticleModelReachesTheArticleHandler() async {
        let articleAdopter = FakeArticleAdopter()
        PluginModelAdopters.article = articleAdopter
        let article = FakeIngestorArticleHandling()
        IngestorKindHandlers.article = article

        let queued = row(kind: "article", extra: #""title":"A page","html":"<p>x</p>""#)
        await PluginModelDrain.adopt(
            queued, productInfoBuilder: productInfoBuilder, store: store, ingestor: ingestor)

        XCTAssertEqual(article.persistedContent?.title, "A page")
        let saved = store.itemsByURL(urlString: "https://example.com/p/abc")
        XCTAssertEqual(saved?.pluginID, "app.luna.test")
    }

    // MARK: - Product

    func testAProductModelUsesTheInjectedProductInfoBuilder() async {
        let productAdopter = FakeProductAdopter()
        let model = ProductModel(name: "A Thing", price: PluginPrice(amount: 12.5, currency: "aud"))
        productAdopter.next = .product(model, imageURL: URL(string: "https://cdn.test/p.jpg"))
        PluginModelAdopters.product = productAdopter
        let product = FakeIngestorProductHandling()
        IngestorKindHandlers.product = product

        let queued = row(
            kind: "product",
            extra: #""name":"A Thing","price":{"amount":"12.5","currency":"aud"}"#)
        await PluginModelDrain.adopt(
            queued, productInfoBuilder: productInfoBuilder, store: store, ingestor: ingestor)

        XCTAssertEqual(product.ingestedProduct?.name, "A Thing")
        XCTAssertEqual(product.ingestedProduct?.imageURL, URL(string: "https://cdn.test/p.jpg"))
    }

    // MARK: - Decline / failure mapping

    func testADeclinedOrFailedAdoptionMapsToNoOutcome() {
        XCTAssertNil(PluginOutcomeMapping.outcome(from: .declined, productInfo: productInfoBuilder))
        XCTAssertNil(PluginOutcomeMapping.outcome(from: .failed(nil), productInfo: productInfoBuilder))
    }

    // MARK: - run() drains the whole queue

    func testRunTakesEveryQueuedRowAndClearsTheStore() async {
        let article = FakeIngestorArticleHandling()
        IngestorKindHandlers.article = article

        let pending = PendingPluginModelStore(saves: store)
        pending.put(row(kind: "article", extra: #""title":"Saved text","html":"<p>Saved text.</p>""#))
        PluginModelAdopters.article = FakeArticleAdopter()

        PluginModelDrain.run(
            productInfoBuilder: productInfoBuilder,
            pendingStore: pending, store: store, ingestor: ingestor)

        let deadline = Date().addingTimeInterval(5)
        while article.persistedContent == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(article.persistedContent)
        XCTAssertTrue(pending.peek().isEmpty, "a drained row must not be handled twice")
    }

    // MARK: - Returning to Safari






    // MARK: - Deep link

    func testThePluginModelLinkIsRecognizedOnlyByItsOwnHost() {
        let link = URL(string: "luna://pluginmodel")!
        XCTAssertTrue(LunaDeepLink.isPluginModelLink(link))
        XCTAssertFalse(LunaDeepLink.isPluginModelLink(URL(string: "luna://resolvedmedia")!))
    }

}

private extension SavesStore {
    /// Looks an item up by its exact URL string — the drain reserves under the
    /// row's own `urlString`, so this is the one thing every test here needs.
    func itemsByURL(urlString: String) -> SavedItem? {
        items().first { $0.urlString == urlString }
    }
}
