//
//  IngestIntentPipelineTests.swift
//  LunaTests
//

import XCTest
import LunaIngest
import LunaModels
import LunaPluginIngest
import LunaPluginKit

final class IngestIntentPipelineTests: LegacyURLBehaviorTestCase {

    private var previousStage: PluginIngestStaging?
    private var previousURLPolicy = true
    private let url = URL(string: "https://audio.example.com/episode")!

    override func setUp() {
        super.setUp()
        previousStage = IngestPipeline.pluginStage
        previousURLPolicy = URLBehaviorPolicy.pluginsOnly
        // These legacy-floor tests explicitly exercise sibling/native policy.
        URLBehaviorPolicy.pluginsOnly = false
    }

    override func tearDown() {
        IngestPipeline.pluginStage = previousStage
        URLBehaviorPolicy.pluginsOnly = previousURLPolicy
        super.tearDown()
    }

    private func installDecliningStage() -> FakePluginInvoker {
        let invoker = FakePluginInvoker()
        invoker.loadedPlugins = [.fake(id: "media", hosts: ["audio.example.com"])]
        invoker.classifyAnswers["media"] = .json("false")
        IngestPipeline.pluginStage = PluginIngestStage(invoker: invoker, processKind: .app)
        return invoker
    }

    private func process(intent: IngestIntent?) async -> Outcome {
        await IngestPipeline.process(
            IngestInput(url: url, source: .manual, intent: intent),
            timeout: 10, session: RefusingProtocol.session(), fetcher: MockArticleFetcher(),
            articleProcessor: nil, productProcessor: nil, socialTextProcessor: nil)
    }

    func testATranscribeIntentNoPluginServesFailsRatherThanDownloading() async {
        let invoker = installDecliningStage()
        let outcome = await process(intent: .transcribe)
        XCTAssertEqual(outcome, .failed(.noTranscriptSource))
        XCTAssertEqual(invoker.calls.map(\.hook), [.classify], "the plugin was asked, and declined")
    }


    func testPluginOnlyReaderFailsUnclassifiedSavesWhenPluginsDecline() async {
        URLBehaviorPolicy.pluginsOnly = true
        _ = installDecliningStage()
        let outcome = await process(intent: nil)
        XCTAssertEqual(outcome, .failed(.unclassified))
    }

    func testPluginOnlyReaderCannotUseNativeDownloadAsTranscriptionFallback() async {
        URLBehaviorPolicy.pluginsOnly = true
        IngestPipeline.pluginStage = nil
        let outcome = await process(intent: .transcribe)
        XCTAssertEqual(outcome, .failed(.noTranscriptSource))
    }

}

/// A session whose every request fails at once, so a test that must stay off
/// the network fails loudly if something tries to reach it.
private final class RefusingProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefusingProtocol.self]
        return URLSession(configuration: configuration)
    }
}
