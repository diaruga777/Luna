import AppIntents
import LunaModels
import LunaStorage
import XCTest
@testable import Luna

final class SavedItemAutomationTests: XCTestCase {
    func testSavedItemTypesUseStoredClassification() {
        var item = SavedItem(seed: "types", urlString: "https://example.com/item", title: "Item", dateAdded: Date())
        XCTAssertTrue(SavedItemKind.article.matches(item))
        item.documentType = "pdf"
        XCTAssertTrue(SavedItemKind.article.matches(item))
        item.platform = .tiktok
        XCTAssertTrue(SavedItemKind.media.matches(item))
        XCTAssertFalse(SavedItemKind.article.matches(item))
        item.state = .link
        XCTAssertTrue(SavedItemKind.link.matches(item))
        XCTAssertFalse(SavedItemKind.media.matches(item))
    }

    func testShoppingPricePreservesMissingValueAndCurrency() {
        let neverChecked = ShoppingItemPriceEntity(PriceTrackerStore(urlString: "https://shop.example/item", lastPrice: nil, currency: "AUD"))
        XCTAssertNil(neverChecked.price)
        XCTAssertNil(neverChecked.lastChecked)
        XCTAssertEqual(neverChecked.currency, "AUD")
        let date = Date(timeIntervalSince1970: 12345)
        let checked = ShoppingItemPriceEntity(PriceTrackerStore(urlString: "https://shop.example/item", lastPrice: Decimal(string: "19.95"), currency: "USD", lastRefreshed: date))
        XCTAssertEqual(checked.price, 19.95)
        XCTAssertEqual(checked.currency, "USD")
        XCTAssertEqual(checked.lastChecked, date)
        XCTAssertEqual(checked.storeURL, "https://shop.example/item")
    }

}
