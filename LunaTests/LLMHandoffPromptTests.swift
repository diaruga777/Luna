//
//  LLMHandoffPromptTests.swift
//  LunaTests
//

import XCTest
@testable import LunaModels

/// The hand-off prompts travel in a URL query, so their size IS a behavior:
/// a prompt over budget is a deep link the provider truncates or refuses.
/// Each test feeds the longest realistic input and checks the ceiling and the
/// contract lines a reply must follow (`claudedocs/plans/ai-flows.md` §7).
final class LLMHandoffPromptTests: XCTestCase {

    private let longURL = URL(string:
        "https://www.example-news-site.com/2026/09/20/a-fairly-long-article-slug-that-goes-on-and-on"
        + "?utm_source=newsletter&utm_medium=email&id=1234567890")!
    private let failure = "the server refused the app's request with HTTP 403 — a browser identity "
        + "or a different route may get through"

    // MARK: Recovery

    func testRecoveryPromptStaysUnderBudgetForEveryContentApp() {
        for app in [LunaApp.luna, .reader, .downloader, .priceTracker] {
            let prompt = LLMHandoffPrompts.recovery(url: longURL, app: app, failure: failure)
            XCTAssertLessThanOrEqual(prompt.count, LLMHandoffPrompts.maxCharacters, "\(app)")
        }
    }

    func testRecoveryPromptNamesTheAppsOwnExtensionAndTheHeader() {
        let prompt = LLMHandoffPrompts.recovery(url: longURL, app: .reader, failure: failure)
        XCTAssertTrue(prompt.contains("\"recovery.lunar\""))
        XCTAssertTrue(prompt.contains("/* luna-recovery"))
        XCTAssertTrue(prompt.contains("\"url\":\"\(longURL.absoluteString)\""))
        XCTAssertTrue(prompt.contains("What went wrong: \(failure)."))
    }

    func testSingleKindAppsAskForTheirKindOnlyAndTheCentralAppAsksForAChoice() {
        let reader = LLMHandoffPrompts.recovery(url: longURL, app: .reader, failure: nil)
        XCTAssertTrue(reader.contains("\"kind\" is \"article\""))
        XCTAssertFalse(reader.contains("\"kind\":\"product\""))
        XCTAssertFalse(reader.contains("What went wrong"), "no failure line without a reason")

        let price = LLMHandoffPrompts.recovery(url: longURL, app: .priceTracker, failure: nil)
        XCTAssertTrue(price.contains("\"kind\" is \"product\""))
        XCTAssertTrue(price.contains("\"recovery.lunas\""))

        let central = LLMHandoffPrompts.recovery(url: longURL, app: .luna, failure: nil)
        XCTAssertTrue(central.contains("Decide \"kind\" from the page"))
        XCTAssertTrue(central.contains("\"article\" or \"product\""))
        XCTAssertTrue(central.contains("\"recovery.luna\""))
    }

    func testRecoveryPromptBoundsAnOverlongFailureSentence() {
        let long = String(repeating: "x", count: 2_000)
        let prompt = LLMHandoffPrompts.recovery(url: longURL, app: .reader, failure: long)
        XCTAssertLessThanOrEqual(prompt.count, LLMHandoffPrompts.maxCharacters)
        XCTAssertTrue(prompt.contains("…"), "a cut is marked, not silent")
    }

    func testRecoveryOffersAnImportableFallbackAndAsksForARecipe() {
        let prompt = LLMHandoffPrompts.recovery(url: longURL, app: .luna, failure: failure)
        XCTAssertTrue(prompt.contains("Return the extraction recipe even when the article text is copyrighted."))
        XCTAssertTrue(prompt.contains("UTF-8 text file or in one code block"))
        XCTAssertTrue(prompt.contains("bytes.fromhex('894c554e410d0a1a0a01') + zlib.compress(source.encode('utf-8'))"))
        XCTAssertFalse(prompt.contains("Copy text verbatim"))
    }

    func testPluginPromptsRequireTheSameBinaryAttachmentWithoutTextFallback() {
        let prompts = [
            LLMHandoffPrompts.pluginCreation(description: "Save recipes", host: nil),
            LLMHandoffPrompts.pluginCorrection(description: "Save recipes", host: nil, errors: ["Missing hook"])
        ]
        for prompt in prompts {
            XCTAssertTrue(prompt.contains("bytes.fromhex('894c554e410d0a1a0a01') + zlib.compress(source.encode('utf-8'))"))
            XCTAssertTrue(prompt.contains("MIME application/octet-stream"))
            XCTAssertTrue(prompt.contains("write data in 'wb' mode"))
            XCTAssertTrue(prompt.contains("If binary attachments are unavailable, say so"))
            XCTAssertFalse(prompt.contains("single code block"))
            XCTAssertFalse(prompt.contains("or one complete code block"))
        }
    }

    // MARK: Plugin creation

    private var longDescription: String {
        String(repeating: "Save recipes from cooking.example.com with the ingredient list, the steps "
            + "and the hero photo. Example: https://cooking.example.com/recipes/12345-lemon-pasta. ",
            count: 12)
    }

    func testCreationPromptStaysUnderBudgetWithTheLongestDescription() {
        let prompt = LLMHandoffPrompts.pluginCreation(description: longDescription, host: "cooking.example.com")
        XCTAssertLessThanOrEqual(prompt.count, LLMHandoffPrompts.maxCharacters)
        XCTAssertTrue(prompt.contains("…"), "the description was cut, and the cut is marked")
    }

    func testCreationPromptCarriesTheContractAndTheReferenceLink() {
        let prompt = LLMHandoffPrompts.pluginCreation(description: "Save recipes", host: "www.cooking.example.com")
        XCTAssertTrue(prompt.contains(LLMHandoffPrompts.pluginAPIReferenceURL))
        XCTAssertTrue(prompt.contains("/* luna-plugin"))
        XCTAssertTrue(prompt.contains("\"<name>.luna\""))
        XCTAssertTrue(prompt.contains("luna.register"))
        XCTAssertTrue(prompt.contains("\"id\":\"user.cooking.example.com\""), "www is dropped from the id")
        XCTAssertTrue(prompt.contains("\"hosts\":[\"cooking.example.com\",\"*.cooking.example.com\"]"))
        XCTAssertTrue(prompt.contains("--- REQUEST ---\nSave recipes\n--- END REQUEST ---"))
    }

    func testLongDNSHostFitsPromptBudgetAndPluginIDLimit() {
        let label = String(repeating: "x", count: 63)
        let host = [label, label, label, "example.com"].joined(separator: ".")
        let errors = [String(repeating: "diagnostic ", count: 100)]
        for prompt in [
            LLMHandoffPrompts.pluginCreation(description: longDescription, host: host),
            LLMHandoffPrompts.pluginCorrection(description: longDescription, host: host, errors: errors),
        ] {
            XCTAssertLessThanOrEqual(prompt.count, LLMHandoffPrompts.maxCharacters)
            XCTAssertTrue(prompt.contains("\"hosts\":[\"\(host)\""))
            XCTAssertTrue(prompt.contains("\"id\":\"user.\(host.prefix(95))\""))
        }
    }

    func testCreationPromptWithoutAHostStillHasAValidSkeleton() {
        let prompt = LLMHandoffPrompts.pluginCreation(description: "Anything", host: nil)
        XCTAssertTrue(prompt.contains("\"id\":\"user.example.com\""))
    }

    // MARK: Plugin correction

    func testCorrectionPromptStaysUnderBudgetWithManyFindings() {
        let errors = (1...20).map {
            "ingest returned a Model of kind product but produces lists only article "
            + "(attempt \($0), classify claimed article, ingest fetched https://cooking.example.com/recipes/\($0))"
        }
        let prompt = LLMHandoffPrompts.pluginCorrection(
            description: longDescription, host: "cooking.example.com", errors: errors)
        XCTAssertLessThanOrEqual(prompt.count, LLMHandoffPrompts.maxCharacters)
        XCTAssertTrue(prompt.contains("--- PROBLEMS FOUND ---\n- ingest returned"))
        XCTAssertTrue(prompt.contains(LLMHandoffPrompts.pluginAPIReferenceURL))
        XCTAssertTrue(prompt.contains("/* luna-plugin"))
        XCTAssertFalse(prompt.contains("Requirements:"), "the compact contract leaves the bullets to the reference")
    }
}
