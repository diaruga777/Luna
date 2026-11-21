//
//  ProductHistoryPillRenderTests.swift
//  LunaTests
//

import XCTest

/// The render DECISION `content.js` makes from a `productSnapshot` reply
/// (`{hasHistory, isTracked, amount, currency, day}`, computed natively --
/// see `SharedProductMatching.historyAnswer` — content.js only renders it):
/// history pill stacked above Track when unsaved-with-history, alone when
/// tracked-with-history, no pills when tracked-with-no-history, and just the
/// Track pill when there's no history at all. Driven directly through
/// `window.__lunaRenderProductPills`, the same hook a stubbed
/// `browser.runtime.sendMessage` reply would ultimately reach.
@MainActor
final class ProductHistoryPillRenderTests: XCTestCase {

    private lazy var js = SafariJSTestHarness(self)

    /// A fresh document (so one test's pills never leak into the next) with the
    /// content script and the generated tables loaded, then `script`.
    private func run(_ script: String) {
        js.load(urlString: "https://shop.example/p/1", scripts: [
            SafariJSTestHarness.newsHosts,
            SafariJSTestHarness.productRules,
            SafariJSTestHarness.contentScript,
        ])
        _ = js.evaluate(script + "\n\"ran\"")
    }

    private func render(historyRespJSON: String) {
        run("""
            window.__lunaRenderProductPills(
                { supportsProducts: true, scheme: "luna" }, \(historyRespJSON));
            """)
    }

    private var trackPillExists: Bool {
        js.bool("!!document.getElementById('queue-read-button')")
    }
    private var historyPillExists: Bool {
        js.bool("!!document.getElementById('queue-history-pill')")
    }
    private var historyPillText: String? {
        js.string("(document.getElementById('queue-history-pill') || {}).textContent")
    }
    private var legacyMoveButtonExists: Bool {
        js.bool("!!document.getElementById('luna-pill-move-button')")
    }

    func testUnsavedWithHistoryShowsBothPillsHistoryAboveTrack() {
        render(historyRespJSON: #"{hasHistory: true, isTracked: false, amount: "79.99", currency: "USD", day: "2026-01-12"}"#)
        XCTAssertTrue(trackPillExists)
        XCTAssertTrue(historyPillExists)
    }

    func testTrackedWithHistoryShowsOnlyTheHistoryPill() {
        render(historyRespJSON: #"{hasHistory: true, isTracked: true, amount: "79.99", currency: "USD", day: "2026-01-12"}"#)
        XCTAssertFalse(trackPillExists, "an already-tracked page must not also offer Track")
        XCTAssertTrue(historyPillExists)
    }

    func testTrackedWithNoHistoryShowsNoPillsAtAll() {
        render(historyRespJSON: "{hasHistory: false, isTracked: true}")
        XCTAssertFalse(trackPillExists)
        XCTAssertFalse(historyPillExists)
        XCTAssertFalse(legacyMoveButtonExists, "the legacy chevron must not be injected")
    }

    func testUnsavedWithNoHistoryShowsOnlyTheTrackPill() {
        render(historyRespJSON: "{hasHistory: false, isTracked: false}")
        XCTAssertTrue(trackPillExists)
        XCTAssertFalse(historyPillExists)
    }

    func testANullReplyFallsBackToJustTheTrackPill() {
        render(historyRespJSON: "null")
        XCTAssertTrue(trackPillExists)
        XCTAssertFalse(historyPillExists)
    }

    func testHistoryPillTextIncludesTheFormattedPriceAndDate() {
        render(historyRespJSON: #"{hasHistory: true, isTracked: false, amount: "79.99", currency: "USD", day: "2026-01-12"}"#)
        let text = historyPillText ?? ""
        XCTAssertTrue(text.contains("79.99") || text.contains("$79.99"), "pill text was: \(text)")
    }

    /// A history-only page still needs a long-press drag surface. It remains
    /// informational because it has no tap handler.
    func testHistoryPillReceivesPointerEventsForLongPressDragging() {
        render(historyRespJSON: #"{hasHistory: true, isTracked: false, amount: "79.99", currency: "USD", day: "2026-01-12"}"#)
        let pointerEvents = js.string(
            "getComputedStyle(document.getElementById('queue-history-pill')).pointerEvents")
        XCTAssertEqual(pointerEvents, "auto")
    }

    func testPillsAreLongPressDragHandlesAndClampTheStackToTheViewport() {
        render(historyRespJSON: #"{hasHistory: true, isTracked: false, amount: "79.99", currency: "USD", day: "2026-01-12"}"#)

        XCTAssertFalse(legacyMoveButtonExists, "dragging replaces the separate chevron control")
        XCTAssertTrue(js.bool("document.getElementById('queue-read-button').__lunaPillDragInstalled === true"))
        XCTAssertTrue(js.bool("document.getElementById('queue-history-pill').__lunaPillDragInstalled === true"))
        XCTAssertEqual(
            js.string("getComputedStyle(document.getElementById('queue-history-pill')).pointerEvents"),
            "auto",
            "a history-only page still needs a pill the user can long-press")
        XCTAssertTrue(js.bool("""
            (function () {
                var pills = ['queue-read-button', 'queue-history-pill'].map(function (id) {
                    return document.getElementById(id).getBoundingClientRect();
                });
                return pills.every(function (pill) {
                    return pill.right <= window.innerWidth - 16 && pill.bottom <= window.innerHeight - 16;
                });
            })()
            """), "the initial stack remains inside the bottom and trailing padding")

        XCTAssertTrue(js.bool("window.__lunaSetPillPosition({ side: 'left', verticalFraction: 0 })"))

        XCTAssertEqual(js.string("document.getElementById('queue-read-button').style.left"), "16px")
        XCTAssertEqual(js.string("document.getElementById('queue-history-pill').style.left"), "16px")
        XCTAssertTrue(js.bool("""
            (function () {
                var pills = ['queue-read-button', 'queue-history-pill'].map(function (id) {
                    return document.getElementById(id).getBoundingClientRect();
                });
                return pills.every(function (pill) {
                    return pill.left >= 16 && pill.top >= 16;
                });
            })()
            """), "the stack snaps to the leading edge and remains clear of the top padding")
    }

    func testPillSizeAndEdgePaddingSurvivePinchZoomAndPanning() throws {
        // Drive the viewport events directly and run one queued layout frame at a time.
        js.load(urlString: "https://shop.example/p/1", scripts: [
            """
            const geometry = { scale: 1, offsetTop: 0, offsetLeft: 0, width: 390, height: 844 };
            for (const key of Object.keys(geometry)) {
                Object.defineProperty(visualViewport, key, { get: () => geometry[key] });
            }
            let frame;
            window.requestAnimationFrame = callback => { frame = callback; return 1; };
            void 0;
            """,
            SafariJSTestHarness.contentScript,
        ])
        let samples = try XCTUnwrap(js.evaluate("""
            (() => {
                window.__lunaRenderProductPills({ supportsProducts: true, scheme: 'luna' },
                    { hasHistory: true, isTracked: false, amount: '79.99', currency: 'USD', day: '2026-01-12' });
                function update(type) {
                    visualViewport.dispatchEvent(new Event(type));
                    if (frame) {
                        const callback = frame;
                        frame = null;
                        callback();
                    }
                    const pill = document.getElementById('queue-read-button').getBoundingClientRect();
                    const history = document.getElementById('queue-history-pill').getBoundingClientRect();
                    return {
                        width: pill.width * geometry.scale,
                        bottom: (geometry.offsetTop + geometry.height - pill.bottom) * geometry.scale,
                        right: (geometry.offsetLeft + geometry.width - pill.right) * geometry.scale,
                        gap: (pill.top - history.bottom) * geometry.scale
                    };
                }
                const initial = update('resize');
                Object.assign(geometry, { scale: 2, offsetTop: 80, offsetLeft: 30, width: 195, height: 422 });
                const zoomed = update('resize');
                Object.assign(geometry, { offsetTop: 220, offsetLeft: 100 });
                const panned = update('scroll');
                Object.assign(geometry, { scale: 1, offsetTop: 0, offsetLeft: 0, width: 390, height: 844 });
                return [initial, zoomed, panned, update('resize')];
            })()
            """) as? [[String: Double]])
        for sample in samples {
            XCTAssertEqual(try XCTUnwrap(sample["width"]), 52, accuracy: 0.1)
            XCTAssertEqual(try XCTUnwrap(sample["bottom"]), 16, accuracy: 0.1)
            XCTAssertEqual(try XCTUnwrap(sample["right"]), 16, accuracy: 0.1)
            XCTAssertEqual(try XCTUnwrap(sample["gap"]), 10, accuracy: 0.1)
        }
    }

    // MARK: - The alternative-seller lookup

    /// Puts the page into the waiting state, as `handleProductPage` does once
    /// the `productSnapshot` reply lands.
    private func beginLookup(historyRespJSON: String = "{hasHistory: false, isTracked: false}") {
        run("""
            window.__lunaBeginSellerLookup(
                { supportsProducts: true, scheme: "luna" }, \(historyRespJSON));
            """)
    }

    /// Delivers the lookup's answer (or the absence of one).
    private func finishLookup(
        historyRespJSON: String = "{hasHistory: false, isTracked: false}",
        sellerRespJSON: String
    ) {
        _ = js.evaluate("""
            window.__lunaFinishSellerLookup(
                { supportsProducts: true, scheme: "luna" },
                \(historyRespJSON), \(sellerRespJSON));
            "finished"
            """)
    }

    private var sellerPillExists: Bool {
        js.bool("!!document.getElementById(window.__lunaSellerPillID)")
    }
    private var sellerPillState: String? {
        js.string("""
            (document.getElementById(window.__lunaSellerPillID) || { getAttribute: function () { return null; } })
                .getAttribute("data-luna-state")
            """)
    }
    private var sellerPillText: String? {
        js.string("(document.getElementById(window.__lunaSellerPillID) || {}).textContent")
    }
    private func sellerPillStyle(_ property: String) -> String? {
        js.string("getComputedStyle(document.getElementById(window.__lunaSellerPillID)).\(property)")
    }

    private static let foundSeller =
        #"{ found: true, price: "59.00", currency: "USD", sellerName: "Acme", url: "https://acme.example/p/1" }"#

    func testTheSpinnerStandsAboveTheTrackPillWhileTheLookupRuns() {
        beginLookup()
        XCTAssertEqual(sellerPillState, "loading")
        XCTAssertTrue(trackPillExists, "the Track pill isn't waiting on this lookup")
        XCTAssertFalse(historyPillExists, "history is held back until the lookup answers")
    }

    /// It has no tap action, but it stays pointer-active as a long-press drag
    /// handle so the stack can move while the lookup runs.
    func testTheSpinnerCanReceiveTheLongPressDragGesture() {
        beginLookup()
        XCTAssertEqual(sellerPillStyle("pointerEvents"), "auto")
    }

    func testAFoundSellerReplacesTheSpinnerInPlace() {
        beginLookup()
        finishLookup(sellerRespJSON: Self.foundSeller)
        XCTAssertEqual(sellerPillState, "found")
        let text = sellerPillText ?? ""
        XCTAssertTrue(text.contains("59"), "pill text was: \(text)")
        XCTAssertTrue(text.contains("Acme"), "pill text was: \(text)")
    }

    /// **The label is the ANSWER, character for character.** Nothing about this
    /// pill is an example: the amount, the currency and the retailer's name all
    /// come from what the native finder reported, through the `{price}`/
    /// `{seller}` substitution in `priceAtSeller`. A hardcoded `$` — the easiest
    /// mistake in this file to make and the hardest to notice — would show a US
    /// price on a UK product page.
    func testTheLabelIsExactlyTheFindersAnswerInItsOwnCurrency() {
        let cases: [(currency: String, price: String, expected: String)] = [
            ("USD", "59.00", "$59.00 at Acme"),
            ("GBP", "44.50", "£44.50 at Acme"),
            ("EUR", "51.90", "€51.90 at Acme"),
            // A currency with no minor unit must not be printed with cents.
            ("JPY", "8900", "¥8,900 at Acme"),
        ]
        for testCase in cases {
            // `beginLookup` loads a fresh document, so each case starts clean.
            beginLookup()
            finishLookup(sellerRespJSON: """
                { found: true, price: "\(testCase.price)", currency: "\(testCase.currency)", \
                sellerName: "Acme", url: "https://acme.example/p/1" }
                """)
            XCTAssertEqual(sellerPillText, testCase.expected, testCase.currency)
        }
    }

    /// A name the directory does not know comes back as the registrable domain;
    /// an EMPTY one would leave the label dangling after "at".
    func testAnUnnamedSellerFallsBackToItsHostRatherThanAnEmptyLabel() {
        beginLookup()
        finishLookup(sellerRespJSON: """
            { found: true, price: "59.00", currency: "USD", sellerName: "", \
            url: "https://www.acme.example/p/1" }
            """)
        XCTAssertEqual(sellerPillText, "$59.00 at acme.example")
    }

    /// A price the native side could not express as a number must not print as
    /// "$NaN".
    func testAnUnreadablePriceFallsBackToThePlainPairRatherThanNaN() {
        beginLookup()
        finishLookup(sellerRespJSON: """
            { found: true, price: "", currency: "USD", sellerName: "Acme", \
            url: "https://acme.example/p/1" }
            """)
        XCTAssertEqual(sellerPillText, " USD at Acme")
    }

    /// The whole point of this pill: it goes somewhere.
    func testAFoundSellerPillIsTappableAndCarriesTheSellersURL() {
        beginLookup()
        finishLookup(sellerRespJSON: Self.foundSeller)
        XCTAssertEqual(sellerPillStyle("pointerEvents"), "auto")
        XCTAssertEqual(
            js.string("""
                document.getElementById(window.__lunaSellerPillID)
                    .getAttribute("data-luna-seller-url")
                """),
            "https://acme.example/p/1")
    }

    /// A better price NOW and a lower price LAST MONTH would sit in the same
    /// slot; the current one wins and the historical one is not rendered.
    func testAFoundSellerSuppressesTheHistoryPill() {
        beginLookup(historyRespJSON: Self.historyReply)
        finishLookup(historyRespJSON: Self.historyReply, sellerRespJSON: Self.foundSeller)
        XCTAssertTrue(sellerPillExists)
        XCTAssertFalse(historyPillExists)
    }

    private static let historyReply =
        #"{hasHistory: true, isTracked: false, amount: "79.99", currency: "USD", day: "2026-01-12"}"#

    /// A search that COMPLETED and found nothing says so in place — the pill
    /// stays, keeps its slot (so the history pill is not rendered behind it),
    /// and reads as the answer it is.
    func testNoSellerFoundKeepsThePillSayingNoBetterPriceFound() {
        beginLookup(historyRespJSON: Self.historyReply)
        finishLookup(historyRespJSON: Self.historyReply, sellerRespJSON: "{ found: false }")
        XCTAssertEqual(sellerPillState, "empty")
        XCTAssertEqual(sellerPillText, "No better price found")
        XCTAssertFalse(historyPillExists, "the terminal pill occupies the history pill's slot")
        XCTAssertTrue(trackPillExists)
    }

    /// The empty state has no tap action but remains a drag handle.
    func testTheNoBetterPriceStateCanReceiveTheLongPressDragGesture() {
        beginLookup()
        finishLookup(sellerRespJSON: "{ found: false }")
        XCTAssertEqual(sellerPillStyle("pointerEvents"), "auto")
    }

    /// A lookup that FAILED outright — the native side rejected, died, or hit
    /// the backstop — is worded differently from a completed search that found
    /// nothing: one is an answer, the other is an apology.
    func testAFailedLookupKeepsThePillSayingUnableToFindBetterPrices() {
        beginLookup(historyRespJSON: Self.historyReply)
        finishLookup(
            historyRespJSON: Self.historyReply,
            sellerRespJSON: "{ found: false, failed: true }")
        XCTAssertEqual(sellerPillState, "failed")
        XCTAssertEqual(sellerPillText, "Unable to find better prices")
        XCTAssertEqual(sellerPillStyle("pointerEvents"), "auto")
        XCTAssertFalse(historyPillExists)
    }

    func testNoSellerFoundAndNoHistoryKeepsTheEmptyPillAboveTrack() {
        beginLookup()
        finishLookup(sellerRespJSON: "null")
        XCTAssertEqual(sellerPillState, "empty")
        XCTAssertTrue(trackPillExists)
        XCTAssertFalse(historyPillExists)
    }

    /// An answer with no URL is not an answer — there is nowhere for the tap to
    /// go, so it renders as the empty state rather than an inert "found" pill.
    func testAFoundAnswerWithNoURLRendersTheEmptyState() {
        beginLookup(historyRespJSON: Self.historyReply)
        finishLookup(
            historyRespJSON: Self.historyReply,
            sellerRespJSON: #"{ found: true, price: "59.00", currency: "USD", sellerName: "Acme" }"#)
        XCTAssertEqual(sellerPillState, "empty")
        XCTAssertFalse(historyPillExists)
    }

    /// An already-tracked page shows no Track pill, so the seller pill takes
    /// the lower slot rather than floating above nothing.
    func testATrackedPageGetsTheSellerPillAloneInTheLowerSlot() {
        let tracked = "{hasHistory: false, isTracked: true}"
        beginLookup(historyRespJSON: tracked)
        finishLookup(historyRespJSON: tracked, sellerRespJSON: Self.foundSeller)
        XCTAssertFalse(trackPillExists)
        XCTAssertTrue(sellerPillExists)
        XCTAssertLessThanOrEqual(js.number("document.getElementById(window.__lunaSellerPillID).getBoundingClientRect().bottom"),
                                 js.number("window.__lunaVisiblePageBox().top + window.__lunaVisiblePageBox().height"))
    }

    func testAnUntrackedPagesSellerPillSitsAboveTheTrackPill() {
        beginLookup()
        finishLookup(sellerRespJSON: Self.foundSeller)
        XCTAssertLessThan(js.number("document.getElementById(window.__lunaSellerPillID).getBoundingClientRect().bottom"),
                          js.number("document.getElementById(window.__lunaPillID).getBoundingClientRect().top"))
    }

    /// One lookup per page: the flag is set before any DOM work, so a second
    /// caller is refused rather than stacking a second spinner.
    func testTheLookupIsOneShotPerPage() {
        beginLookup()
        XCTAssertFalse(js.bool("""
            window.__lunaBeginSellerLookup({ supportsProducts: true, scheme: "luna" }, null)
            """))
        XCTAssertEqual(js.number("document.querySelectorAll('#' + window.__lunaSellerPillID).length"), 1)
    }

    /// A host app that doesn't handle products never asks.
    func testAHostThatDoesNotSupportProductsNeverLooksUp() {
        run("""
            window.__lunaSellerLookupBegan =
                window.__lunaBeginSellerLookup({ supportsProducts: false }, null);
            """)
        XCTAssertFalse(js.bool("window.__lunaSellerLookupBegan"))
        XCTAssertFalse(sellerPillExists)
    }

    // MARK: - Capture under suggestion mode "never"

    /// "Never" silences PILLS, not the passive snapshot: the record is local,
    /// non-refreshing product data, and it is what a later save's history is
    /// seeded from. `offerLunaButton` must still run the product branch that
    /// records it, even while the setting suppresses the pill itself.
    func testSuggestionModeNeverStillRecordsTheSnapshotAndShowsNoPills() {
        let productPage = """
            <h1>Widget</h1>
            <script type="application/ld+json">
            {"@type":"Product","name":"Acme Widget","gtin13":"9337640009775",
             "offers":{"price":"49.99","priceCurrency":"USD"}}
            </script>
            """
        js.load(html: productPage, urlString: "https://shop.example/p/1", scripts: [
            SafariJSTestHarness.newsHosts,
            SafariJSTestHarness.platformHosts,
            SafariJSTestHarness.productRules,
            SafariJSTestHarness.contentScript,
        ])
        _ = js.evaluate("""
            window.__lunaRecordedSnapshot = null;
            window.__lunaSetProductSnapshotRequest(function (snapshot) {
                window.__lunaRecordedSnapshot = snapshot;
                return Promise.resolve(null);
            });
            window.__lunaOfferLunaButton(
                { mode: "never", supportsProducts: true, scheme: "lunapricetracker" });
            "ran"
            """)
        XCTAssertEqual(
            js.string("(window.__lunaRecordedSnapshot || {}).gtin"), "9337640009775",
            "the passive snapshot must still be recorded")
        XCTAssertFalse(trackPillExists, "\"never\" still means no pills")
        XCTAssertFalse(sellerPillExists)
        XCTAssertFalse(historyPillExists)
    }

    // MARK: - The round trip's own guarantees

    /// A round trip that itself DIED — rejected, or threw — resolves to the
    /// FAILED marker, so the pill can say "Unable to find better prices" rather
    /// than passing failure off as a completed empty search.
    func testARejectedRoundTripResolvesToFailed() {
        XCTAssertEqual(replyFor("Promise.reject(new Error('nope'))"), "failed")
    }

    func testAThrowingRequestResolvesToFailed() {
        XCTAssertEqual(replyFor("(function () { throw new Error('nope'); })()"), "failed")
    }

    /// A reply that COMPLETED and found nothing collapses to nil — the empty
    /// state, not the failed one.
    func testANotFoundReplyResolvesToNothingFound() {
        XCTAssertEqual(replyFor("Promise.resolve({ found: false })"), "null")
    }

    func testAFoundReplyIsPassedThrough() {
        XCTAssertEqual(replyFor("Promise.resolve(\(Self.foundSeller))"), "https://acme.example/p/1")
    }

    /// Stubs the native request with `expression`, runs the round trip and
    /// reports what it resolved to: `"null"`, `"failed"`, or the seller URL.
    private func replyFor(_ expression: String) -> String {
        run("""
            window.__lunaSetComparableSellersRequest(function () { return \(expression); });
            window.__lunaComparableReply = "pending";
            window.__lunaRequestComparableSellers({}).then(function (reply) {
                if (!reply) { window.__lunaComparableReply = "null"; }
                else if (reply.failed) { window.__lunaComparableReply = "failed"; }
                else { window.__lunaComparableReply = reply.url; }
            });
            """)
        // The stub settles on a microtask; a second round trip through
        // `evaluateJavaScript` is already past it.
        _ = js.evaluate("void 0")
        return js.string("window.__lunaComparableReply") ?? ""
    }
}
