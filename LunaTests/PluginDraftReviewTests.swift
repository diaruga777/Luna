//
//  PluginDraftReviewTests.swift
//  LunaTests
//
//  The nutrition label an arriving plugin draft is read on
//  (`claudedocs/plans/ai-flows.md` §5.2): what it shows, what Save writes, and
//  what Discard does not.
//

import LunaDesignSystem
import LunaModels
import LunaPluginKit
import LunaPluginUI
import LunaStorage
import UIKit
import XCTest

@MainActor
final class PluginDraftReviewTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }


    // MARK: - What the screen shows

    func testTheLabelNamesTheHostsAndEveryCapability() async {
        let screen = makeScreen(source: Self.passingDraft)
        window = UITestSupport.host(screen)
        await settle(screen)

        let text = labels(in: screen).joined(separator: "\n")
        XCTAssertTrue(text.contains("recipes.example.com"), text)
        XCTAssertTrue(text.contains(PluginCapabilityCopy.sentence(for: .fetch)), text)
        XCTAssertTrue(text.contains(PluginCapabilityCopy.sentence(for: .html)), text)
        XCTAssertTrue(text.contains(PluginCapabilityCopy.containmentDisclosure), text)
    }

    func testACapabilityTheTestCannotServeIsMarkedNotTested() async {
        let screen = makeScreen(source: Self.storageDraft)
        window = UITestSupport.host(screen)
        await settle(screen)

        let storage = PluginCapabilityCopy.sentence(for: .storage)
        let line = labels(in: screen).first { $0.contains(storage) }
        XCTAssertNotNil(line)
        XCTAssertEqual(
            line, L10n.string("Plugins_review07CapabilityNotTested", "•  " + storage))
    }

    func testAPassingDraftSaysWhatItProduced() async {
        let screen = makeScreen(source: Self.passingDraft)
        window = UITestSupport.host(screen)
        await settle(screen)

        XCTAssertTrue(
            labels(in: screen).contains(L10n.string("Plugins_review11Passed", "article")),
            labels(in: screen).joined(separator: "\n"))
    }

    func testAFailingDraftShowsTheErrorAndOffersSaveAnyway() async {
        let screen = makeScreen(source: Self.failingDraft)
        window = UITestSupport.host(screen)
        await settle(screen)

        XCTAssertTrue(
            labels(in: screen).contains { $0.contains("couldn’t save anything") },
            labels(in: screen).joined(separator: "\n"))
        XCTAssertEqual(
            buttonTitles(in: screen).first, L10n.string("Plugins_review14SaveAnyway"))
    }

    // MARK: - Save and Discard

    func testSaveInstallsTheDraftAndTellsTheDelegate() async {
        let importer = RecordingImporter()
        let delegate = RecordingReviewDelegate()
        let screen = makeScreen(source: Self.passingDraft, importer: importer)
        screen.delegate = delegate
        window = UITestSupport.host(screen)
        await settle(screen)

        tap(L10n.string("Plugins_review13Save"), in: screen)
        await pump(until: { !importer.installed.isEmpty })

        XCTAssertEqual(importer.installed.count, 1)
        XCTAssertEqual(importer.installed.first?.summary.id, "stage.recipe-saver")
        XCTAssertTrue(delegate.didInstall)
    }

    func testSaveClearsTheHandOffSoNothingIsStillWaiting() async {
        let store = temporaryHandoffStore()
        let record = store.begin(
            .plugin(description: "save recipes", host: "recipes.example.com"),
            provider: .chatGPT)
        let screen = PluginDraftReviewViewController(
            sourceText: Self.passingDraft,
            origin: PluginDraftReviewViewController.Origin(
                description: "save recipes", host: "recipes.example.com",
                targetURL: URL(string: "https://recipes.example.com/slow-roast"),
                recordID: record.id),
            importer: RecordingImporter(), handoffStore: store,
            launcher: RecordingLauncher())
        window = UITestSupport.host(screen)
        await settle(screen)

        tap(L10n.string("Plugins_review13Save"), in: screen)
        await pump(until: { store.pluginRecord() == nil })

        XCTAssertNil(store.pluginRecord())
    }

    func testDiscardWritesNothing() async {
        let importer = RecordingImporter()
        let delegate = RecordingReviewDelegate()
        let screen = makeScreen(source: Self.passingDraft, importer: importer)
        screen.delegate = delegate
        window = UITestSupport.host(screen)
        await settle(screen)

        tap(L10n.string("Plugins_review15Discard"), in: screen)

        XCTAssertTrue(importer.installed.isEmpty)
        XCTAssertTrue(delegate.didDiscard)
        XCTAssertFalse(delegate.didInstall)
    }

    // MARK: - Generate again

    func testGenerateAgainAsksForACorrectionCarryingTheFindings() async {
        let launcher = RecordingLauncher()
        let screen = makeScreen(source: Self.failingDraft, launcher: launcher)
        window = UITestSupport.host(screen)
        await settle(screen)

        screen.row(LLMHandoffRowView(), didChoose: .claude)

        let opened = try? XCTUnwrap(launcher.opened.first)
        XCTAssertEqual(opened?.host, "claude.ai")
        let prompt = opened.flatMap(LLMHandoffPromptReader.prompt(in:)) ?? ""
        XCTAssertTrue(prompt.contains("recipes.example.com"), prompt)
        XCTAssertTrue(prompt.contains("couldn’t save anything"), prompt)
        XCTAssertTrue(prompt.contains("PROBLEMS FOUND"), prompt)
    }

    // MARK: - Fixtures

    private func makeScreen(
        source: String,
        importer: PluginImporting = RecordingImporter(),
        launcher: (any LLMLaunching)? = nil
    ) -> PluginDraftReviewViewController {
        PluginDraftReviewViewController(
            sourceText: source,
            origin: PluginDraftReviewViewController.Origin(
                description: "https://recipes.example.com/slow-roast — save the recipe",
                host: "recipes.example.com",
                targetURL: URL(string: "https://recipes.example.com/slow-roast"),
                recordID: nil),
            importer: importer,
            launcher: launcher ?? RecordingLauncher())
    }

    /// Validation runs a real disposable runtime, so the assertions wait for the
    /// result rather than a fixed pump.
    private func settle(_ screen: PluginDraftReviewViewController) async {
        await pump(until: {
            self.labels(in: screen)
                .allSatisfy { $0 != L10n.string("Plugins_review10Testing") }
        })
    }

    private func pump(until condition: @escaping () -> Bool) async {
        for _ in 0..<600 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func labels(in screen: UIViewController) -> [String] {
        views(in: screen.view).compactMap { ($0 as? UILabel)?.text }
    }

    private func buttonTitles(in screen: UIViewController) -> [String] {
        views(in: screen.view).compactMap { ($0 as? UIButton)?.configuration?.title }
    }

    private func tap(_ title: String, in screen: UIViewController) {
        let button = views(in: screen.view).compactMap { $0 as? UIButton }
            .first { $0.configuration?.title == title }
        button?.sendActions(for: .touchUpInside)
    }

    private func views(in root: UIView) -> [UIView] {
        root.subviews + root.subviews.flatMap { views(in: $0) }
    }

    private func temporaryHandoffStore() -> LLMHandoffStore {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return LLMHandoffStore(containerURL: root)
    }

    private static func draft(capabilities: String, ingest: String) -> String {
        """
        /* luna-plugin
        {"id":"stage.recipe-saver","name":"Recipe Saver","version":"2.0.0","api":1,\
        "produces":["article"],"match":{"hosts":["recipes.example.com"]},\
        "capabilities":\(capabilities)}
        */
        luna.register({
          classify({ url }) { return { kind: "article" }; },
          async ingest() { return \(ingest); }
        });
        """
    }

    private static let passingDraft = draft(
        capabilities: #"["fetch","html"]"#,
        ingest: #"{ kind: "article", title: "Slow Roast", html: "<p>Season it.</p>" }"#)

    private static let storageDraft = draft(
        capabilities: #"["fetch","html","storage"]"#,
        ingest: #"{ kind: "article", title: "Slow Roast", html: "<p>Season it.</p>" }"#)

    private static let failingDraft = draft(
        capabilities: #"["fetch","html"]"#, ingest: "null")
}

/// Previews from the real parser, and remembers what it was asked to install.
private final class RecordingImporter: PluginImporting {
    private(set) var installed: [PluginImportPreview] = []

    func preview(sourceText: String) throws -> PluginImportPreview {
        let manifest = try PluginManifestParser.parse(source: sourceText).get()
        return PluginImportPreview(
            summary: manifest.summary(hooks: [.classify, .ingest], isBundled: false),
            description: manifest.description, capabilities: manifest.capabilities,
            runsInBackground: manifest.runsInBackground,
            addedCapabilities: manifest.capabilities, requiresConsent: true,
            replacesVersion: nil, sourceText: sourceText)
    }

    func install(_ preview: PluginImportPreview, origin: PluginImportOrigin) throws {
        installed.append(preview)
    }
}

@MainActor
private final class RecordingLauncher: LLMLaunching {
    private(set) var opened: [URL] = []

    func openLLM(_ url: URL, fallback: URL?) { opened.append(url) }
}

@MainActor
private final class RecordingReviewDelegate: PluginDraftReviewDelegate {
    private(set) var didInstall = false
    private(set) var didDiscard = false

    func pluginDraftReviewDidInstall(_ controller: PluginDraftReviewViewController) {
        didInstall = true
    }

    func pluginDraftReviewDidDiscard(_ controller: PluginDraftReviewViewController) {
        didDiscard = true
    }
}

/// The prompt Luna wrote into a provider link, read back the way the provider
/// would. `LLMDeepLink` keeps every delimiter encoded, so one decode is exact.
enum LLMHandoffPromptReader {
    static func prompt(in url: URL) -> String? {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .percentEncodedQuery else { return nil }
        let value = query.drop { $0 != "=" }.dropFirst()
        return String(value).removingPercentEncoding
    }
}
