//
//  CardKindStyleTests.swift
//  LunaTests
//

import LunaDesignSystem
import LunaModels
import LunaStorage
import XCTest
@testable import Luna

/// How a card PRESENTS its content is a property of what it shows; how big it
/// is is not.
///
/// Presentation values — edge fade and in-card paging —
/// stay per-kind. A deck-level value would force the one deck that mixes
/// kinds to pick a single answer for all of them: the central app would
/// dissolve every media card's video edges over the reader's 28pt fade and
/// preview it as a still, while the same download in the Downloader is
/// hard-clipped and plays under the finger.
///
/// Geometry goes the other way: every kind shares one card frame. A per-kind
/// `fit`/`topOverflow` would make an article card, a video card, and a
/// product card three different rectangles at three different centers in one
/// deck, so paging between kinds would resize and re-center the card
/// underneath the transition. The geometry test is that no kind can state
/// its own frame.
@MainActor
final class CardKindStyleTests: XCTestCase {

    private var installed: (CardKindPresenting?, CardKindPresenting?, CardKindPresenting?)!

    override func setUp() {
        super.setUp()
        installed = (CardKindPresenters.article, CardKindPresenters.media,
                     CardKindPresenters.product)
        SavesStore.shared.seedForTesting(items: [], contents: [:])
    }

    override func tearDown() {
        SavesStore.shared.seedForTesting(items: [], contents: [:])
        (CardKindPresenters.article, CardKindPresenters.media,
         CardKindPresenters.product) = installed
        super.tearDown()
    }


    // MARK: - The point: one deck, one frame, two presentations

    func testEveryCardPagesFromItsNonControlSurfaceByDefault() {
        XCTAssertTrue(
            CardCarouselCardStyle().pagesOnInCardSwipes,
            "a card kind only opts out by reserving a specific control rectangle")
    }



    func testAProductCardScrollsInsideTheOneCardFrameAndPages() throws {
        CardKindPresenters.product = ProductCardPresenter()
        var item = SavedItem(urlString: "https://shop.example/widget")
        item.priceTracker = PriceTracker(
            productName: "Widget",
            firstStoreURL: "https://shop.example/widget",
            price: 10,
            currency: "USD")

        let style = try style(for: item)
        XCTAssertEqual(style.contentEdgeFadeHeight, 0)
        XCTAssertTrue(style.pagesOnInCardSwipes, "nothing in the editor scrubs")
    }

    // MARK: -

    private func style(for item: SavedItem) throws -> CardCarouselCardStyle {
        try XCTUnwrap(CardKindPresenters.presenter(for: item)).cardStyle(for: item)
    }

}
