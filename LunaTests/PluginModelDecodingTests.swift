import LunaModels
import XCTest

/// What a plugin returns crosses an untrusted boundary, so these assert what the
/// decoder ACCEPTS and, for each cap, what it refuses and with which error.
///
/// Relative URLs are deliberately not resolved here — `PluginIngestStage`
/// resolves them against the save's URL — so a relative asset URL is accepted
/// as written.
final class PluginModelDecodingTests: XCTestCase {

    private func decode(_ json: String) throws -> PluginModel {
        try JSONDecoder().decode(PluginModel.self, from: Data(json.utf8))
    }

    private func error(_ json: String, file: StaticString = #filePath, line: UInt = #line)
        -> PluginModelValidationError? {
        do {
            _ = try decode(json)
            XCTFail("expected the decode to fail", file: file, line: line)
            return nil
        } catch let error as PluginModelValidationError {
            return error
        } catch {
            XCTFail("expected a validation error, got \(error)", file: file, line: line)
            return nil
        }
    }

    // MARK: - Accepted



    func testDocumentCanSupplyArticleBodyWithoutPlaceholderHTML() throws {
        let model = try decode("""
            {"kind":"article","title":"Guide","document":{"url":"/guide.pdf","type":"pdf"}}
            """)
        guard case .article(let article) = model else { return XCTFail("expected article") }
        XCTAssertEqual(article.html, "")
        XCTAssertEqual(article.document?.url.relativeString, "/guide.pdf")
    }

    func testArticleModelDecodesBodyAndDocument() throws {
        let model = try decode("""
            {"kind":"article","title":"A piece","html":"<p>body</p>","excerpt":"short",
             "baseURL":"https://example.com/a","language":"en","publishedAt":"2026-09-02T00:00:00Z",
             "document":{"url":"https://example.com/a.pdf","type":"pdf",
                         "headers":{"user-agent":"Luna"}}}
            """)
        guard case .article(let article) = model else { return XCTFail("expected an article Model") }
        XCTAssertEqual(article.title, "A piece")
        XCTAssertEqual(article.html, "<p>body</p>")
        XCTAssertEqual(article.document?.type, .pdf)
        XCTAssertEqual(article.document?.headers["user-agent"], "Luna")
    }

    func testArticleModelDecodesATranscriptionWithoutHTML() throws {
        let model = try decode("""
            {"kind":"article","title":"A talk","author":"Someone","language":"en-AU",
             "transcription":{"url":"https://cdn.example/a.m4a","type":"audio","expiresAt":1700000000,
                              "headers":{"Referer":"https://example.com"}}}
            """)
        guard case .article(let article) = model else { return XCTFail("expected an article Model") }
        XCTAssertEqual(article.html, "", "a recording stands in for the body")
        let spec = try XCTUnwrap(article.transcription)
        XCTAssertEqual(spec.type, .audio)
        XCTAssertEqual(spec.url.absoluteString, "https://cdn.example/a.m4a")
        XCTAssertEqual(spec.expiresAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(spec.headers["Referer"], "https://example.com")
        XCTAssertEqual(article.language, "en-AU")
    }

    func testArticleModelKeepsHTMLBesideATranscription() throws {
        let model = try decode("""
            {"kind":"article","title":"A talk","html":"<p>Description</p>",
             "transcription":{"url":"/a.m4a","type":"audio"}}
            """)
        guard case .article(let article) = model else { return XCTFail("expected an article Model") }
        XCTAssertEqual(article.html, "<p>Description</p>")
        XCTAssertEqual(article.transcription?.url.absoluteString, "/a.m4a",
                       "a relative recording URL is kept for the stage to resolve")
    }

    func testProductModelKeepsTheExactDecimalAndItsSellers() throws {
        let model = try decode("""
            {"kind":"product","name":"Kettle","price":{"amount":"129.95","currency":"AUD"},
             "brand":"Acme","productId":"K-1","identifiers":{"gtin":"9312345678907","sku":"S1"},
             "sellers":[{"url":"https://shop.example/k","name":"Shop",
                         "price":{"amount":"119.00","currency":"AUD"}}]}
            """)
        guard case .product(let product) = model else { return XCTFail("expected a product Model") }
        XCTAssertEqual(product.price.amount, Decimal(string: "129.95"))
        XCTAssertEqual(product.identifiers?.gtin, "9312345678907")
        XCTAssertEqual(product.sellers.count, 1)
        XCTAssertEqual(product.sellers.first?.price?.amount, Decimal(string: "119.00"))
    }

    // MARK: - Refused

    func testUnknownKindIsRefusedByName() {
        XCTAssertEqual(
            error(#"{"kind":"recipe"}"#), .unknownKind("recipe"))
    }

    func testAbsentKindIsAMissingField() {
        XCTAssertEqual(error("{}"), .missingField("kind"))
    }

    func testMissingRequiredFieldNamesTheField() {
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t"}"#), .missingField("html"))
        XCTAssertEqual(
            error(#"{"kind":"product","name":"n"}"#), .missingField("price"))
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t","document":{"type":"pdf"}}"#),
            .missingField("document.url"))
    }

    func testTranscriptionRefusesAnUnknownTypeAndAMissingURL() {
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t","transcription":{"url":"https://c.example/a","type":"pdf"}}"#),
            .unknownKind("pdf"))
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t","transcription":{"type":"audio"}}"#),
            .missingField("transcription.url"))
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t","transcription":{"url":"https://c.example/a"}}"#),
            .missingField("transcription.type"))
    }

    func testTranscriptionHeadersFollowTheAllowlist() {
        XCTAssertEqual(
            error("""
                {"kind":"article","title":"t","transcription":{"url":"https://c.example/a",
                 "type":"audio","headers":{"Authorization":"Bearer x"}}}
                """),
            .disallowedHeader("Authorization"))
    }

    /// Two fields that each supply the whole body cannot both be present.
    func testADocumentAndATranscriptionTogetherAreRefused() {
        XCTAssertEqual(
            error("""
                {"kind":"article","title":"t","html":"<p>x</p>",
                 "document":{"url":"https://c.example/a.pdf","type":"pdf"},
                 "transcription":{"url":"https://c.example/a.m4a","type":"audio"}}
                """),
            .conflictingFields("document", "transcription"))
    }

    func testNonHTTPURLSchemeIsRefused() {
        XCTAssertEqual(
            error("""
                {"kind":"article","title":"t","document":{"url":"file:///etc/passwd","type":"pdf"}}
                """),
            .invalidURL(field: "document.url", value: "file:///etc/passwd"))
    }

    func testStringOverItsCapIsRefusedWithTheLimit() {
        let long = String(repeating: "a", count: PluginModelCaps.title + 1)
        XCTAssertEqual(
            error(#"{"kind":"article","title":"\#(long)","html":"<p>x</p>"}"#),
            .stringTooLong(field: "title", limit: PluginModelCaps.title))
    }


    func testMoreThanTwentySellersIsRefused() {
        let seller = #"{"url":"https://shop.example/k"}"#
        let sellers = Array(repeating: seller, count: 21).joined(separator: ",")
        XCTAssertEqual(
            error("""
                {"kind":"product","name":"Kettle","price":{"amount":"1.00","currency":"AUD"},
                 "sellers":[\(sellers)]}
                """),
            .tooManySellers(21))
    }

    func testHTMLOverFourMegabytesIsRefused() {
        let oversized = String(repeating: "x", count: PluginModelCaps.html + 1)
        XCTAssertEqual(
            error(#"{"kind":"article","title":"t","html":"\#(oversized)"}"#),
            .htmlTooLarge(PluginModelCaps.html + 1))
    }





    func testPriceAmountMustParseAsADecimal() {
        XCTAssertEqual(
            error("""
                {"kind":"product","name":"Kettle","price":{"amount":"lots","currency":"AUD"}}
                """),
            .invalidPrice("lots"))
    }

    /// A float amount would already have lost digits by the time Swift saw it,
    /// so the contract is a string and anything else is a decode failure rather
    /// than a silently rounded price.
    func testFloatPriceAmountIsNotAccepted() {
        XCTAssertThrowsError(try decode("""
            {"kind":"product","name":"Kettle","price":{"amount":129.95,"currency":"AUD"}}
            """))
    }

    // MARK: - MediaAsset


}
