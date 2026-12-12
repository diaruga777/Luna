//
//  LunaDeepLinkTests.swift
//  LunaTests
//

import LunaURLClassification
import XCTest
@testable import Luna

final class LunaDeepLinkTests: XCTestCase {

    // MARK: - Parsing a read link built exactly like content.js builds it

    /// `content.js` is the only place a `<scheme>://read?url=…` link is BUILT
    /// (`scheme + "://read?url=" + encodeURIComponent(sourceURL)`, content.js:2373)
    /// — Swift only parses it back out via `articleURL(from:)`. This pins that
    /// parse against literal URL strings shaped exactly like the JS output,
    /// rather than round-tripping through a Swift builder nothing in production
    /// ever calls.
    func testReadLinkRoundTrips() {
        let cases: [(name: String, articleURL: String, scheme: String, expectedScheme: String)] = [
            ("default scheme", "https://example.com/story", "lunareader", "lunareader"),
            ("requested scheme", "https://example.com/story",
             LunaDeepLink.priceTrackerScheme, "lunapricetracker"),
            ("query and fragment", "https://example.com/p?id=42&ref=abc#section",
             "lunareader", "lunareader"),
            ("characters needing encoding", "https://example.com/search?q=hello world&tag=a+b",
             "lunareader", "lunareader"),
        ]

        // The characters `encodeURIComponent` leaves unescaped (RFC 3986 unreserved).
        let encodeURIComponentUnreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

        for testCase in cases {
            let encoded = testCase.articleURL.addingPercentEncoding(
                withAllowedCharacters: encodeURIComponentUnreserved) ?? testCase.articleURL
            guard let link = URL(string: "\(testCase.scheme)://read?url=\(encoded)") else {
                XCTFail("\(testCase.name): failed to build the literal test URL")
                continue
            }
            XCTAssertEqual(link.scheme, testCase.expectedScheme, testCase.name)
            XCTAssertEqual(link.host, "read", testCase.name)
            XCTAssertEqual(LunaDeepLink.articleURL(from: link), testCase.articleURL, testCase.name)
        }
    }

    // MARK: - Parsing an inbound link

    func testArticleURLParsing() {
        // Each app registers only its own scheme, but parsing accepts any of them —
        // the OS delivers only what the running app registered.
        var cases: [(name: String, url: String, expected: String?)] =
            LunaDeepLink.allSchemes.map {
                ("\($0) read link", "\($0)://read?url=https://example.com", "https://example.com")
            }
        cases += [
            ("wrong scheme", "https://read?url=https://example.com", nil),
            ("wrong host", "lunareader://open?url=https://example.com", nil),
            ("missing url parameter", "lunareader://read?other=value", nil),
            // The Safari-extension takeover overlay's "Back to Luna" link is a bare
            // `<scheme>://` with no host/path (see LunaSafari/Resources/background.js) —
            // it must be tolerated as "nothing to route", never crash or ingest junk.
            ("bare scheme with no host", "lunareader://", nil),
        ]

        for testCase in cases {
            guard let url = URL(string: testCase.url) else {
                XCTFail("\(testCase.name): unparseable test URL")
                continue
            }
            XCTAssertEqual(LunaDeepLink.articleURL(from: url), testCase.expected, testCase.name)
        }
    }

    func testOwnSchemeIsTheCentralLunaSchemeInTheTestHost() {
        // The unit-test host is the central Luna app, which registers luna://
        // (LUNA_URL_SCHEME). ownScheme reads the host bundle's CFBundleURLTypes, so
        // this is the one test that actually pins the Info.plist mirror.
        XCTAssertEqual(LunaDeepLink.ownScheme, "luna")
        XCTAssertTrue(LunaDeepLink.allSchemes.contains(LunaDeepLink.vaultScheme))
    }

    // MARK: - Bounce-back flag (Feature 2)





    // MARK: - Media view link (Feature 2's Live Activity tap-to-view)



    // MARK: - Media SHARE link (the finished activity's Share button)





    func testPriceTrackerAddSellerLinkRoundTripsTheItemID() throws {
        let id = UUID(uuidString: "78A9292B-5E2C-4CF4-8F5B-B9BE7C13C90E")!
        let link = try XCTUnwrap(LunaDeepLink.priceTrackerAddSellerLink(
            scheme: LunaDeepLink.priceTrackerScheme, itemID: id))
        XCTAssertEqual(link.host, "price-add-seller")
        XCTAssertEqual(LunaDeepLink.priceTrackerAddSellerItemID(from: link), id)
        XCTAssertNil(LunaDeepLink.priceTrackerAddSellerItemID(
            from: URL(string: "lunapricetracker://price-add-seller?item=not-a-uuid")!))
    }

    func testExtensionBundleIdentifiersResolveTheirContainingAppScheme() {
        let expected = [
            "com.example.luna.share": LunaDeepLink.lunaScheme,
            "com.example.luna.reader.action2": LunaDeepLink.readerScheme,
            "com.example.luna.downloader.safari": LunaDeepLink.downloaderScheme,
            "com.example.luna.pricetracker.share": LunaDeepLink.priceTrackerScheme,
        ]
        for (bundleIdentifier, scheme) in expected {
            XCTAssertEqual(
                LunaDeepLink.appScheme(forBundleIdentifier: bundleIdentifier), scheme,
                bundleIdentifier)
        }
    }

    // MARK: - Resolved-media link (Safari's in-page player download)



    /// The extension's LLM hand-off round-trips through every app's scheme,
    /// and only with a well-formed item id: the app opens the recorded
    /// provider for THAT save, so a link with no usable id must not route.
    func testLLMHandoffLinkCarriesTheItemIDForEveryScheme() throws {
        let itemID = UUID()
        for scheme in LunaDeepLink.allSchemes {
            let url = try XCTUnwrap(
                LunaDeepLink.llmHandoffLink(scheme: scheme, itemID: itemID), scheme)
            XCTAssertTrue(LunaDeepLink.isLLMHandoffLink(url), scheme)
            XCTAssertEqual(LunaDeepLink.llmHandoffItemID(from: url), itemID, scheme)
        }
    }

    func testMalformedLLMHandoffLinksDoNotRoute() {
        for raw in [
            "luna://llm",
            "luna://llm?item=not-a-uuid",
            "luna://llmx?item=\(UUID().uuidString)",
            "https://example.com/llm?item=\(UUID().uuidString)",
        ] {
            guard let url = URL(string: raw) else {
                XCTFail("unparseable test URL \(raw)")
                continue
            }
            XCTAssertFalse(LunaDeepLink.isLLMHandoffLink(url), raw)
            XCTAssertNil(LunaDeepLink.llmHandoffItemID(from: url), raw)
        }
    }

}
