//
//  PluginIngestStageTests.swift
//  LunaTests
//

import XCTest
import LunaIngest
import LunaModels
import LunaPluginIngest
import LunaPluginKit

/// The plugin walk's behaviour (`claudedocs/plans/plugin-platform.md` §7.4),
/// driven by a scripted invoker so no JavaScript runs.
final class PluginIngestStageTests: XCTestCase {

    private var scope = PluginAdopterScope()
    private var adopter = FakeArticleModelAdopter()
    private let url = URL(string: "https://example.com/p/abc")!

    override func setUp() {
        super.setUp()
        scope = PluginAdopterScope()
        adopter = FakeArticleModelAdopter()
        adopter.outcome = .article(ArticleContent(title: "Article", blocks: []), sourceHTML: "")
        PluginModelAdopters.article = adopter
        PluginModelAdopters.product = nil
    }

    override func tearDown() {
        scope.restore()
        super.tearDown()
    }

    private func stage(_ invoker: FakePluginInvoker) -> PluginIngestStage {
        PluginIngestStage(invoker: invoker, processKind: .app)
    }

    private func run(_ invoker: FakePluginInvoker) async -> PluginIngestVerdict {
        await run(invoker, input: IngestInput(url: url, source: .manual))
    }

    private func run(_ invoker: FakePluginInvoker, input: IngestInput) async -> PluginIngestVerdict {
        await stage(invoker).run(input, fetcher: MockArticleFetcher())
    }

    private static let articleClaim = #"{"kind":"article","itemId":"abc"}"#
    private static let transcriptionModel = """
        {"kind":"article","title":"A talk","author":"Someone","language":"en",
         "transcription":{"url":"https://cdn.example.com/a.m4a","type":"audio"}}
        """
    private static let sampleRequest = TranscriptionRequest(
        mediaURL: URL(string: "https://cdn.example.com/a.m4a")!, mediaKind: .audio,
        title: "A talk", pluginID: "t")

    private static let articleModel = #"{"kind":"article","title":"Article","html":"<p>Test body</p>"}"#

    // MARK: - Order and the floor

    func testMixedRewriteAndModelIsRejected() {
        let data = Data(#"{"rewriteURL":"https://example.test/new","kind":"media","assets":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PluginIngestAnswer.self, from: data))
    }

    func testUnavailableArticleStillLetsAnotherPluginRecoverTheSave() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [
            .fake(id: "a", priority: 10, produces: [.article]),
            .fake(id: "b", produces: [.article])
        ]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.classifyAnswers["b"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(#"{"articleUnavailable":true}"#)
        invoker.ingestAnswers["b"] = .json(#"{"kind":"article","title":"Recovered","html":"<p>Recovered body</p>"}"#)
        let articleAdopter = FakeArticleModelAdopter()
        articleAdopter.outcome = .article(ArticleContent(title: "Recovered", blocks: []), sourceHTML: "")
        PluginModelAdopters.article = articleAdopter

        guard case let .outcome(.article(content, _), owner) = await run(invoker) else {
            return XCTFail("Expected the later plugin to recover the article")
        }
        XCTAssertEqual(owner, "b")
        XCTAssertEqual(content.title, "Recovered")
    }

    func testNoMatchedPluginPassesToTheSwiftClassifier() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a", hosts: ["other.test"])]
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
        XCTAssertTrue(invoker.calls.isEmpty, "an unmatched plugin must not be asked anything")
    }

    func testTheWalkFollowsTheInvokersOrderAndStopsAtTheFirstClaim() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "first"), .fake(id: "second")]
        invoker.classifyAnswers["first"] = .json("false")
        invoker.classifyAnswers["second"] = .json(Self.articleClaim)
        invoker.ingestAnswers["second"] = .json(Self.articleModel)

        guard case let .outcome(_, pluginID) = await run(invoker) else {
            return XCTFail("expected an outcome")
        }
        XCTAssertEqual(pluginID, "second")
        XCTAssertEqual(
            invoker.calls.map { "\($0.hook.rawValue):\($0.pluginID)" },
            ["classify:first", "classify:second", "ingest:second"],
            "the walk asks classify in order and ingests only the first claimant")
    }

    func testEveryPluginDecliningFallsThroughToTheSwiftClassifier() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a"), .fake(id: "b")]
        invoker.classifyAnswers["a"] = .json("false")
        invoker.classifyAnswers["b"] = .json("false")
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
    }

    /// The blocker the plan calls "claimed, then declined": a plugin that reads
    /// the page and answers `null` must not consume the URL.
    func testNullFromIngestContinuesTheWalk() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a"), .fake(id: "b")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json("null")
        invoker.classifyAnswers["b"] = .json(Self.articleClaim)
        invoker.ingestAnswers["b"] = .json(Self.articleModel)

        guard case let .outcome(_, pluginID) = await run(invoker) else {
            return XCTFail("expected an outcome")
        }
        XCTAssertEqual(pluginID, "b")
    }

    /// A plugin that throws, times out or wedges must never fail a save the
    /// Swift floor could have made.
    func testABrokenPluginDoesNotFailTheSave() async {
        for failure: PluginInvocationFailure in [
            .timedOut, .wedged, .exception(message: "boom", stack: nil), .runtime("bridge"),
        ] {
            let invoker = FakePluginInvoker()
            invoker.loadedPlugins = [.fake(id: "a")]
            invoker.classifyAnswers["a"] = .json(Self.articleClaim)
            invoker.ingestAnswers["a"] = .failure(failure)
            guard case .passed = await run(invoker) else {
                return XCTFail("expected .passed for \(failure)")
            }
        }
    }

    /// An adopter answering `.failed` is the same case: the plugin's Model was
    /// unreadable, and the Swift floor has not had its turn yet.
    func testAnAdopterFailureDoesNotFailTheSave() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)
        adopter.outcome = .failed(.notReadable)
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
    }


    // MARK: - The intent

    /// A plugin written before intents existed must see the input it always
    /// saw: no `intent` key at all for an ordinary save.
    func testAnOrdinarySaveCarriesNoIntentKeyToEitherHook() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)

        _ = await run(invoker)

        XCTAssertEqual(invoker.encodedArguments.count, 2)
        for argument in invoker.encodedArguments {
            XCTAssertNil(argument.json["intent"], "\(argument.hook) carried an intent for a plain save")
        }
    }

    func testTheTranscribeIntentReachesBothHooksAsAString() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)

        _ = await run(invoker, input: IngestInput(url: url, source: .manual, intent: .transcribe))

        let intents = invoker.encodedArguments.map { $0.json["intent"] as? String }
        XCTAssertEqual(intents, ["transcribe", "transcribe"])
    }


    // MARK: - The browser lock

    func testBrowserDeferredLocksTheSaveAndNamesTheOwner() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "locker"), .fake(id: "later")]
        invoker.classifyAnswers["locker"] = .json(Self.articleClaim)
        invoker.ingestAnswers["locker"] = .failure(.browserDeferred)
        invoker.classifyAnswers["later"] = .json(Self.articleClaim)
        invoker.ingestAnswers["later"] = .json(Self.articleModel)

        guard case let .locked(pluginID) = await run(invoker) else {
            return XCTFail("expected .locked")
        }
        XCTAssertEqual(pluginID, "locker")
        XCTAssertFalse(
            invoker.calls.contains { $0.pluginID == "later" },
            "a lock ends the walk — the save waits for its browser step")
    }

    // MARK: - `produces`

    func testAModelOfAnUndeclaredKindIsRefused() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a", produces: [.article])]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(#"{"kind":"product","name":"T","price":{"amount":"1","currency":"USD"}}"#)
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
    }

    func testAClaimOfAnUndeclaredKindIsNotIngested() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a", produces: [.article])]
        invoker.classifyAnswers["a"] = .json(#"{"kind":"product"}"#)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
        XCTAssertFalse(invoker.calls.contains { $0.hook == .ingest })
    }

    func testAKindWithNoAdopterInThisAppIsSkipped() async {
        PluginModelAdopters.article = nil
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)
        guard case .passed = await run(invoker) else { return XCTFail("expected .passed") }
    }

    // MARK: - Relative URLs



    // MARK: - The outcome shape




    // MARK: - The hook argument


    func testASaveCallsIngestWithTheSaveReason() async {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "a")]
        invoker.classifyAnswers["a"] = .json(Self.articleClaim)
        invoker.ingestAnswers["a"] = .json(Self.articleModel)
        _ = await run(invoker)
        XCTAssertEqual(invoker.ingestReasons, ["save"])
    }
    func testCoreEmptyCatalogFailsUnclassifiedLinksWithoutNativeFetches() async {
        let savedStage = IngestPipeline.pluginStage
        let savedPolicy = URLBehaviorPolicy.pluginsOnly
        defer { IngestPipeline.pluginStage = savedStage; URLBehaviorPolicy.pluginsOnly = savedPolicy }
        URLBehaviorPolicy.pluginsOnly = true
        let invoker = FakePluginInvoker()
        IngestPipeline.pluginStage = stage(invoker)
        let fetcher = MockArticleFetcher()
        for raw in ["https://www.amazon.com/dp/B012345678?ref=keep", "https://news.google.com/articles/opaque",
                    "https://www.nytimes.com/2026/story", "https://x.com/a/status/123?s=20",
                    "https://youtube.com/watch?v=abc", "https://reddit.com/comments/abc",
                    "https://instagram.com/reel/abc", "https://facebook.com/watch?v=abc",
                    "https://tiktok.com/@a/video/123", "https://cdn.example.com/file.mp4"] {
            let url = URL(string: raw)!
            let result = await IngestPipeline.processResolved(IngestInput(url: url, source: .manual), fetcher: fetcher)
            XCTAssertEqual(result.outcome, .failed(.unclassified))
            XCTAssertEqual(result.url, url)
        }
        XCTAssertTrue(fetcher.calls.isEmpty)
        XCTAssertTrue(invoker.calls.isEmpty)
        let transcription = await IngestPipeline.process(IngestInput(url:url, source:.manual, intent:.transcribe), fetcher:fetcher)
        XCTAssertEqual(transcription, .failed(.noTranscriptSource))
    }

    func testRewriteRedispatchesAndDropsOldPageCapture() async {
        let savedStage = IngestPipeline.pluginStage
        let savedPolicy = URLBehaviorPolicy.pluginsOnly
        defer { IngestPipeline.pluginStage = savedStage; URLBehaviorPolicy.pluginsOnly = savedPolicy }
        URLBehaviorPolicy.pluginsOnly = true
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id:"wrapper"), .fake(id:"destination", hosts:["new.example"])]
        invoker.classifyAnswers["wrapper"] = .json(Self.articleClaim)
        invoker.ingestAnswers["wrapper"] = .json(#"{"rewriteURL":"https://new.example/content"}"#)
        invoker.classifyAnswers["destination"] = .json(Self.articleClaim)
        invoker.ingestAnswers["destination"] = .json(Self.articleModel)
        IngestPipeline.pluginStage = stage(invoker)
        let result = await IngestPipeline.processResolved(IngestInput(url:url,source:.manual,page:.fetched("old page")),fetcher:MockArticleFetcher())
        XCTAssertEqual(result.url.absoluteString, "https://new.example/content")
        XCTAssertEqual(result.pluginID, "destination")
        XCTAssertTrue(invoker.encodedArguments.filter { $0.pluginID == "destination" }.allSatisfy { $0.json["page"] == nil })
    }

}

/// Fails adoption for one plugin id and adopts for every other, so a test can
/// watch the walk carry on past a failed adoption.

/// Records the Model the stage handed over, so a test can assert what the
/// adopter actually saw.
