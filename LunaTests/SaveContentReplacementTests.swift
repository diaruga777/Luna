//
//  SaveContentReplacementTests.swift
//  LunaTests
//
//  A recovery file for a save that landed READY with the wrong content runs
//  the ordinary kind handler against a row that already holds something
//  (`claudedocs/llm-handoff.md`). These pin what each handler must do with
//  what is already there: the product tracker keeps its past, and the media
//  save lets go of the file it should never have kept.
//

import LunaHTMLClassification
import LunaModels
import LunaPriceCompare
import LunaStorage
import XCTest
@testable import LunaPriceUI

@MainActor
final class SaveContentReplacementTests: XCTestCase {

    private var directory: URL!
    private var snapshotDirectory: URL?
    private var store: SavesStore!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaveContentReplacementTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = SavesStore(containerURL: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        if let snapshotDirectory { try? FileManager.default.removeItem(at: snapshotDirectory) }
        super.tearDown()
    }

    // MARK: - Product

    /// Re-reading the page of a save that already tracks a product corrects the
    /// tracker instead of starting a new one: the seller's recorded prices and
    /// the alert baseline stand, and the name and current price are the page's.
    func testReplacingAReadyTrackerKeepsItsSellerAndItsHistory() async throws {
        let pageURL = URL(string: "https://shop-a.example/p/1")!
        let ingestor = ProductTrackerIngestor()
        ingestor.comparisonStarter = ForbiddenComparisonStarter(
            reason: "correcting a tracker is not a new save")
        ingestor.snapshotStore = .temporary(directory: &snapshotDirectory)
        ingestor.artworkLoader = StubArtworkLoader(data: nil)
        let refreshed = expectation(description: "the tracker refresh ran")
        let refresher = StubTrackerRefresher()
        refresher.onRefresh = { refreshed.fulfill() }
        ingestor.refresher = refresher

        let item = store.add(urlString: pageURL.absoluteString)
        var tracker = PriceTracker(
            productName: "Acme Accessory Cable", firstStoreURL: pageURL.absoluteString,
            price: Decimal(string: "95")!, currency: "USD",
            now: Date(timeIntervalSince1970: 1_700_000_000))
        tracker.recordPriceSample(
            Decimal(string: "95")!, currency: "USD", urlString: pageURL.absoluteString,
            at: Date(timeIntervalSince1970: 1_700_000_000))
        tracker.setAlertThresholdFraction(0.2)
        store.savePriceTracker(tracker, for: item.id)

        await ingestor.ingest(
            try XCTUnwrap(store.item(withID: item.id)), url: pageURL,
            product: ProductInfo(
                name: "Acme Widget", priceAmount: Decimal(string: "60")!, priceCurrency: "USD",
                imageURL: nil, brand: "Acme", productID: "0012345678905"),
            store: store)
        await fulfillment(of: [refreshed], timeout: 5)

        let saved = try XCTUnwrap(store.item(withID: item.id)?.priceTracker)
        XCTAssertEqual(store.items().count, 1, "no second tracker for the same save")
        XCTAssertEqual(saved.productName, "Acme Widget")
        XCTAssertEqual(saved.brand, "Acme")
        XCTAssertEqual(saved.stores.count, 1)
        XCTAssertEqual(saved.stores.first?.lastPrice, Decimal(string: "60"))
        XCTAssertEqual(
            saved.stores.first?.priceHistory.count, 2,
            "the old observation stands beside the corrected one")
        XCTAssertEqual(
            saved.initialPrice, Decimal(string: "95"), "the alert baseline does not move")
        XCTAssertEqual(saved.alertThresholdFraction, 0.2)
    }

    // MARK: - Media




}
