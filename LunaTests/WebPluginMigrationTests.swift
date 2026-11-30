import XCTest
import JavaScriptCore
import LunaPluginUI
import LunaStorage
import LunaModels
import LunaPluginKit
import LunaPluginIngest
import LunaIngest
import LunaReaderUI
import UIKit

final class WebPluginMigrationTests: XCTestCase {
    private var runner: PluginJSFixtureRunner!
    private var root: URL { URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent() }
    override func setUp() { super.setUp(); runner=PluginJSFixtureRunner() }
    override func tearDown() { runner.cleanUp(); runner=nil; super.tearDown() }
    private func load(_ name:String) throws {
        try runner.load(String(contentsOf:root.appendingPathComponent("LunaLibraries/Sources/LunaBundledPlugins/Plugins/\(name).js"),encoding:.utf8))
    }

    private static let giftArticleURL = "https://www.nytimes.com/2026/11/29/technology/story.html"
    private static let giftURL = giftArticleURL + "?unlocked_article_code=fixture.code&"
    private static let giftText = String(repeating: "The visible story continues in this paragraph. ", count: 32)
    private static let giftHTML = """
        <title>Gift article</title><article><section name="articleBody">
        <p>\(giftText)</p><p>The gift article ends here.</p>
        <p style="display:none">An invisible paragraph.</p>
        </section></article>
        """

    @MainActor
    func testNYTGiftSafariActionCapturesVisibleTextAndTheBrowserRecognizesTheGate() throws {
        let js = SafariJSTestHarness(self)
        js.load(html: Self.giftHTML, urlString: Self.giftURL,
                scripts: [SafariJSSource.read("LunaAction/GetURL.js")])
        js.evaluate("""
            let result;
            ExtensionPreprocessingJS.run({completionFunction: value => { result = value; }});
            """)
        XCTAssertEqual(js.string("result.URL"), Self.giftURL)
        XCTAssertEqual(js.string("result.Kind"), "article")
        let articleText = try XCTUnwrap(js.string("result.ArticleText"))
        XCTAssertTrue(articleText.contains("The gift article ends here."))
        XCTAssertFalse(articleText.contains("An invisible paragraph."))

        js.evaluate("const luna = {register() {}};\n"
            + SafariJSSource.read("LunaLibraries/Sources/LunaBundledPlugins/Plugins/nytimes.js"))
        let detect = try XCTUnwrap(js.string("giftDetect"))
        XCTAssertEqual(js.string(detect), "done")

        js.evaluate("""
            document.body.insertAdjacentHTML('beforeend', '<div id="gateway-content">Subscribe to continue reading</div>');
            ExtensionPreprocessingJS.run({completionFunction: value => { result = value; }});
            """)
        XCTAssertTrue(js.bool("result.ArticleText === undefined"))
        XCTAssertEqual(js.string("result.URL"), Self.giftURL)
        XCTAssertEqual(js.string(detect), "challenge")
        js.evaluate("document.getElementById('gateway-content').innerText = 'This gift link has expired';")
        XCTAssertEqual(js.string(detect), "error")
    }

    func testNYTGiftPluginUsesActionSnapshotWithoutRefetching() async throws {
        try load("nytimes")
        let snapshot = "<title>Gift article</title><article><p>\(Self.giftText)<br><br>The gift article ends here.</p></article>"
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.nytimes",
            argument: PluginIngestHookInput(url: Self.giftURL, claim: .init(kind: .article, itemID: nil),
                page: .init(url: Self.giftURL, html: snapshot, source: "fetch"),
                reason: .save, context: .action), as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("Expected the Safari article") }
        XCTAssertTrue(article.html.contains("The gift article ends here."))
        XCTAssertTrue(runner.fetcher.requests.isEmpty)
    }

    @MainActor
    private final class GiftBrowser: PluginBrowserPresenting {
        var request: PluginBrowserRequest?
        func presentBrowserStep(
            _ request: PluginBrowserRequest, pluginID: String
        ) async -> PluginBrowserResult? {
            self.request = request
            return PluginBrowserResult(url: giftArticleURL, html: giftHTML,
                title: "Gift article", cookieHeader: "", cookies: [])
        }
    }

    @MainActor
    func testNYTGiftChallengeUsesOriginalPublisherURLAndKeepsCodeOutOfArchives() async throws {
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("gift-browser"))
        let saved = saves.add(urlString: Self.giftURL)
        let browser = GiftBrowser()
        runner.capabilities.register(PluginBrowserBridge(
            processKind: .app, scheduler: runner.runtime,
            requests: PluginBrowserRequestStore(saves: saves), presenter: browser))
        try load("nytimes")
        try load("publisher-access")
        runner.fetcher.respond(to: Self.giftURL, status: 403, body: "<p id='cmsg'>Please enable JS</p>")
        let input = PluginIngestHookInput(url: Self.giftURL, claim: .init(kind: .article, itemID: nil),
            page: nil, reason: .resume, context: .app, saveID: saved.id.uuidString)
        let answer: PluginIngestAnswer? = await PluginIngestScope.run(
            saveID: saved.id, pluginID: "app.luna.nytimes") {
                await runner.invoke(.ingest, pluginID: "app.luna.nytimes", argument: input,
                    as: PluginIngestAnswer.self)
            }
        guard case let .model(.article(article)) = answer else { return XCTFail("Expected the browser article") }
        XCTAssertEqual(article.baseURL?.absoluteString, Self.giftURL)
        XCTAssertTrue(article.html.contains("The gift article ends here."))
        let request = try XCTUnwrap(browser.request)
        XCTAssertEqual(request.url.absoluteString, Self.giftURL)
        XCTAssertEqual(request.cookies, .persistent)
        XCTAssertNil(request.scripts)
        XCTAssertNil(request.blockURLs)
        XCTAssertEqual(request.timeout, 20)

        let access: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: input, as: PluginIngestAnswer.self)
        guard case .declined = access else { return XCTFail("Expected archive lookups to be skipped") }
        XCTAssertEqual(runner.fetcher.requests.map { $0.url.absoluteString }, [Self.giftURL])
    }

    @MainActor
    func testWebArticleFormattingSurvivesSaveAndScrollRendering() async throws {
        let scope = PluginAdopterScope()
        defer { scope.restore() }
        PluginModelAdopters.article = ArticleModelAdopter()
        try load("web")
        let url = try XCTUnwrap(URL(string: "https://example.com/report"))
        let html = """
        <article>
        <p>\(String(repeating: "Opening paragraph has enough prose for the web plugin. ", count: 7))</p>
        <div><hr></div>
        <p><span style="font-size: 150%"><strong>🌙 New section</strong></span> has started.<br>
        <a href="/source"><span style="font-weight: 700">See the source</span></a><br><br>And keep reading.</p>
        <p><br></p><p>Closing paragraph.</p>
        </article>
        """
        runner.fetcher.respond(to: url.absoluteString, body: html)
        let stage = PluginIngestStage(invoker: runner.runtime, processKind: .app)
        let result = await stage.run(IngestInput(url: url, source: .manual), fetcher: MockArticleFetcher())
        guard case let .outcome(.article(content, _), owner) = result else {
            return XCTFail("The web plugin did not extract an article")
        }
        XCTAssertEqual(owner, "app.luna.web")
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("formatting"))
        let item = saves.add(urlString: url.absoluteString)
        _ = saves.saveContent(content, for: item)
        let saved = try XCTUnwrap(saves.content(for: try XCTUnwrap(saves.item(withID: item.id))))
        XCTAssertEqual(saved, content)
        XCTAssertEqual(saved.blocks.map(\.sectionBreakBefore), [nil, .rule, .space])

        let rendered = ArticleTextRenderer.render(saved, includesTitle: false)
        let section = try XCTUnwrap(rendered.blockTextRanges[1])
        let displayed = rendered.text.string as NSString
        XCTAssertEqual(displayed.substring(with: section),
                       "🌙 New section has started.\u{2028}See the source\u{2028}\u{2028}And keep reading.")
        let rule = try XCTUnwrap(rendered.text.attribute(.attachment, at: section.location - 2,
                                                        effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(rule.bounds.height, 1)
        let closing = try XCTUnwrap(rendered.blockTextRanges[2])
        XCTAssertEqual(displayed.substring(with: NSRange(location: closing.location - 2, length: 2)), "\n\n")

        let heading = displayed.range(of: "🌙 New section")
        let body = displayed.range(of: "has started.")
        let headingFont = try XCTUnwrap(rendered.text.attribute(.font, at: heading.location,
                                                               effectiveRange: nil) as? UIFont)
        let bodyFont = try XCTUnwrap(rendered.text.attribute(.font, at: body.location,
                                                            effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(headingFont.pointSize, bodyFont.pointSize)
        let link = displayed.range(of: "See the source")
        XCTAssertNotEqual(rendered.text.attribute(.font, at: link.location, effectiveRange: nil) as? UIFont, bodyFont)
        XCTAssertEqual(rendered.text.attribute(.link, at: link.location, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com/source"))
        let words = WordMap(content: saved, rendered: rendered).wordRanges.map { displayed.substring(with: $0) }
        XCTAssertEqual(words, saved.wholeText.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    func testCommentEnabledMarkdownBodyRefetchesAndExtractsAcrossHostsAndPaths() async throws {
        let urls = ["https://notes.example/article", "https://mirror.example/posts/entry?edition=print"]
        let html = """
        <!doctype html><html><head>
        <title>Fixture article</title>
        <meta name="twitter:card" content="summary"><meta name="twitter:image" content="/thumbnail.png">
        </head><body><div id="doc" class="container-fluid markdown-body comment-enabled">
          <div id="color-mode-switch"><label>Dark Mode Toggle</label></div>
          <h1>Fixture article</h1>
          <p>Opening paragraph. \(String(repeating: "The opening is part of the article. ", count: 15))</p>
          <center><img src="data:image/png;base64,\(String(repeating: "A", count: 250_000))"></center>
          <h2>Next section</h2><p>The ending follows the large inline image.</p>
          <div class="comments"><p>\(String(repeating: "Discussion unrelated to the article. ", count: 150))</p></div>
        </div></body></html>
        """
        for (plugin, name) in [("app.luna.web", "web"), ("app.luna.publisher-access", "publisher-access")] {
            try load(name)
            for url in urls {
                runner.fetcher.respond(to: url, body: html)
                let truncatedPage = PluginPageSnapshot(url: url, html: html, source: "browser")
                XCTAssertTrue(truncatedPage.truncated)
                let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: plugin,
                    argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                        page: truncatedPage, reason: .save, context: .action), as: PluginIngestAnswer.self)
                guard case let .model(.article(article)) = answer else {
                    XCTFail("No article from \(name) on \(url)")
                    continue
                }
                XCTAssertEqual(article.title, "Fixture article")
                XCTAssertNil(article.leadImageURL)
                XCTAssertTrue(article.html.contains("Opening paragraph"))
                XCTAssertTrue(article.html.contains("The ending follows"))
                XCTAssertFalse(article.html.contains("Discussion unrelated"))
                XCTAssertFalse(article.html.contains("Dark Mode Toggle"))
                XCTAssertFalse(article.html.contains("<h1>"))
            }
        }
        XCTAssertEqual(runner.fetcher.requests.map { $0.url.absoluteString }, urls + urls)
    }

    func testCommentThreadsNeverSupplyAnArticleBody() async throws {
        try load("web")
        let url = "https://example.test/thread/42"
        let reply = String(repeating: "A reader reply is long enough on its own to look like article prose. ", count: 30)
        let eligibleArticle = "<article><p>" + String(repeating: "This is reported article prose. ", count: 30) + "</p>"
        let discussion = "<section class='comments-section'><p>\(reply)</p></section>"
        let articlePage = "<html><body>\(eligibleArticle)\(discussion)</article></body></html>"
        let article: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.web",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: .init(url: url, html: articlePage, source: "fetch"), reason: .save, context: .app),
            as: PluginIngestAnswer.self)
        guard case let .model(.article(model)) = article else { return XCTFail("Expected the reported article") }
        XCTAssertTrue(model.html.contains("reported article prose"))
        XCTAssertFalse(model.html.contains("reader reply"))

        for (index, thread) in [
            discussion,
            "<div id='doc' class='comment-enabled'><h1>Discussion</h1><p>\(reply)</p></div>",
            "<div id='doc' class='markdown-body comment-enabled comments-section'><h1>Discussion</h1><p>\(reply)</p></div>"
        ].enumerated() {
            let html = "<html><body>\(thread)</body></html>"
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.web",
                argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                    page: .init(url: url, html: html, source: "fetch"), reason: .save, context: .app),
                as: PluginIngestAnswer.self)
            guard case .declined = answer else {
                XCTFail("Expected a normal decline for comment thread \(index)")
                continue
            }
        }
    }

    func testRecognizedMarkdownArticleWithNoBodyIsAnExtractionFailure() async throws {
        try load("web")
        try load("publisher-access")
        let previousStage = IngestPipeline.pluginStage
        let previousPolicy = URLBehaviorPolicy.pluginsOnly
        defer {
            IngestPipeline.pluginStage = previousStage
            URLBehaviorPolicy.pluginsOnly = previousPolicy
        }
        IngestPipeline.pluginStage = PluginIngestStage(invoker: runner.runtime, processKind: .action)
        URLBehaviorPolicy.pluginsOnly = true
        let url = try XCTUnwrap(URL(string: "https://notes.example/an-article"))
        runner.fetcher.respond(to: url.absoluteString, body: """
        <div id="doc" class="markdown-body comment-enabled">
          <h1>Fixture article</h1><div class="comments"><p>Only discussion is available.</p></div>
        </div>
        """)
        let result = await IngestPipeline.processResolved(
            IngestInput(url: url, source: .shareSheet), fetcher: MockArticleFetcher())
        XCTAssertEqual(result.outcome, .failed(.notReadable))
    }

    func testCommentEnabledMarkdownPersistsCompleteBody() async throws {
        let useLiveCapture = ProcessInfo.processInfo.environment["LUNA_MARKDOWN_LIVE_FIXTURE"] == "1"
        let url = try XCTUnwrap(URL(string: useLiveCapture
            ? "https://vitalik.eth.limo/general/2026/11/28/contra_scott_on_sura.html"
            : "https://notes.example/posts/entry"))
        let title = useLiveCapture ? "Contra Scott on SURA" : "Markdown fixture"
        let opening = useLiveCapture ? "Epistemic status" : "Opening paragraph."
        let ending = useLiveCapture ? "okay to SU____" : "Closing paragraph."
        let html = useLiveCapture
            ? try String(contentsOfFile: "/tmp/luna-vitalik-live.html", encoding: .utf8)
            : """
            <!doctype html><html><head><title>\(title)</title>
            <meta name="twitter:card" content="summary"><meta name="twitter:image" content="/images/icon.png">
            </head><body><div id="doc" class="markdown-body comment-enabled">
            <div id="color-mode-switch"><label>Dark Mode Toggle</label></div><h1>\(title)</h1>
            <p>\(opening)</p>
            \(String(repeating: "<p>Substantial prose between the article's opening and closing paragraphs.</p>", count: 320))
            <p>\(ending)</p><section class="comments"><p>Reader reply must stay out.</p></section>
            </div></body></html>
            """
        let scope = PluginAdopterScope()
        defer { scope.restore() }
        PluginModelAdopters.article = ArticleModelAdopter()
        try load("web")
        try load("publisher-access")
        runner.fetcher.respond(to: url.absoluteString, body: html)
        let stage = PluginIngestStage(invoker: runner.runtime, processKind: .action)
        let result = await stage.run(IngestInput(url: url, source: .shareSheet), fetcher: MockArticleFetcher())
        guard case let .outcome(.article(content, _), owner) = result else { return XCTFail("No article from the Markdown page") }
        XCTAssertEqual(owner, "app.luna.web")
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("markdown"))
        let saved = saves.saveContent(content, for: saves.add(urlString: url.absoluteString))
        let stored = try XCTUnwrap(saves.content(for: saved))
        XCTAssertEqual(saved.state, .ready)
        XCTAssertEqual(stored.title, title)
        XCTAssertTrue(stored.wholeText.contains(opening))
        XCTAssertTrue(stored.wholeText.contains(ending))
        XCTAssertFalse(stored.wholeText.contains("Reader reply must stay out"))
        XCTAssertFalse(stored.wholeText.contains("Dark Mode Toggle"))
        XCTAssertFalse(stored.blocks.contains { $0.text == stored.title })
        XCTAssertFalse(stored.blocks.contains { $0.imageURLString?.hasSuffix("/images/icon.png") == true })
        XCTAssertGreaterThan(stored.bodyTextLength, 20_000)
        XCTAssertEqual(runner.fetcher.requests.count, 1)
    }

    func testRetailAndShoppingFixturesUseTheShippingPluginInJSC() async throws {
        try load("web")
        for (fixture,url,expected,currency) in [
            ("amazon-dp","https://amazon.com.au/dp/X","39.99","AUD"),
            ("amazon-listprice","https://amazon.com/dp/X","42.50","USD"),
            ("target-nextdata","https://target.com/p/test/-/A-123","24.99","USD"),
            ("walmart-nextdata","https://walmart.com/ip/123","17.88","USD"),
            ("google-shopping-mova","https://google.com/search?tbm=shop","1098","AUD"),
            ("google-shopping-ibp-oshop","https://google.com/search?ibp=oshop&prds=123","459","AUD")
        ] {
            let html=try String(contentsOf:root.appendingPathComponent("LunaTests/Fixtures/Products/\(fixture).html"),encoding:.utf8)
            runner.fetcher.respond(to:url,body:html)
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest,pluginID:"app.luna.web",
                argument:PluginIngestHookInput(url:url,claim:.init(kind:.product,itemID:nil),page:nil,reason:.save,context:.app),as:PluginIngestAnswer.self)
            guard case let .model(.product(product)) = answer else { XCTFail("No product for \(fixture)"); continue }
            XCTAssertEqual(product.price.amount,Decimal(string:expected),fixture)
            XCTAssertEqual(product.price.currency,currency,fixture)
            if fixture.hasPrefix("google") { XCTAssertFalse(product.sellers.isEmpty) }
        }
    }
    func testPublisherAMPStrategySelectsAndConvertsArticleInJSC() async throws {
        try load("publisher-access")
        let url="https://theaustralian.com.au/news/story"
        runner.fetcher.respond(to:url,body:"<article><p>Subscribe to read</p></article>")
        runner.fetcher.respond(to:url+"?amp",body:"<article><p>"+String(repeating:"The complete recovered article text. ",count:100)+"</p></article>")
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest,pluginID:"app.luna.publisher-access",
            argument:PluginIngestHookInput(url:url,claim:.init(kind:.article,itemID:nil),page:nil,reason:.save,context:.app),timeout:10,as:PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("No article") }
        XCTAssertTrue(article.html.contains("complete recovered"))
        XCTAssertTrue(runner.fetcher.requests.contains { $0.url.absoluteString == url+"?amp" })
    }

    func test404MediaPluginWalkRecoversAndPersistsEarliestCompleteSnapshot() async throws {
        let scope = PluginAdopterScope()
        defer { scope.restore() }
        PluginModelAdopters.article = ArticleModelAdopter()
        try load("web")
        try load("publisher-access")
        let url = URL(string: "https://www.404media.co/manifestos-fear-and-loser-thinking-inside-protons-ai-reckoning/")!
        let preview = try String(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Plugins/404media-preview.html"), encoding: .utf8)
        let full = try XCTUnwrap(preview.components(separatedBy: "<div class=\"post-access-cta").first)
            + "<p>Final reporting paragraph.</p></div></article></main></body></html>"
        let encoded = "https%3A%2F%2Fwww.404media.co%2Fmanifestos-fear-and-loser-thinking-inside-protons-ai-reckoning%2F"
        let query = "https://web.archive.org/cdx/search/cdx?url=\(encoded)&output=json&filter=statuscode:200&filter=mimetype:text/html&collapse=timestamp:6&limit=1"
        runner.fetcher.respond(to: url.absoluteString, body: preview)
        runner.fetcher.respond(to: query+"&sort=reverse", body: #"[["timestamp"],["20261029232824"]]"#)
        runner.fetcher.respond(to: query, body: #"[["timestamp"],["20261029143048"]]"#)
        runner.fetcher.respond(to: "https://web.archive.org/web/20261029232824id_/"+url.absoluteString, body: preview)
        runner.fetcher.respond(to: "https://web.archive.org/web/20261029143048id_/"+url.absoluteString, body: full)
        let stage = PluginIngestStage(invoker: runner.runtime, processKind: .app)
        let result = await stage.run(IngestInput(url: url, source: .manual), fetcher: MockArticleFetcher())
        guard case let .outcome(.article(content, _), owner) = result else {
            return XCTFail("No recovered article; requests: \(runner.fetcher.requests.map { $0.url.absoluteString })")
        }
        XCTAssertEqual(owner, "app.luna.publisher-access", "Web must decline the preview so recovery runs")
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("404-regression"))
        let item = saves.add(urlString: url.absoluteString)
        _ = saves.saveContent(content, for: item)
        let stored = try XCTUnwrap(saves.content(for: try XCTUnwrap(saves.item(withID: item.id))))
        XCTAssertTrue(stored.blocks.first?.text.hasPrefix("Preview paragraph 1.") == true)
        XCTAssertTrue(stored.blocks.last?.text.contains("Final reporting paragraph.") == true)
        XCTAssertFalse(stored.blocks.contains { $0.text.contains("paid members only") || $0.text.contains("Sign up for free access") })
    }

    func testReadableDailyBeastArchiveDoesNotWaitForStalledOldestLookupInJSC() async throws {
        try load("publisher-access")
        let url = "https://www.thedailybeast.com/animated-pete-hegseth-snaps-at-press-during-wild-pentagon-briefing"
        let encoded = "https%3A%2F%2Fwww.thedailybeast.com%2Fanimated-pete-hegseth-snaps-at-press-during-wild-pentagon-briefing"
        let query = "https://web.archive.org/cdx/search/cdx?url=\(encoded)&output=json&filter=statuscode:200&filter=mimetype:text/html&collapse=timestamp:6&limit=1"
        let gated = "<article><p>Subscribe to read</p></article>"
        // Synthetic prose in the archive's article shape; large script payloads
        // and a metered declaration must not prevent an available full body.
        let html = """
        <html><head><title>Recovered article</title>
        <script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":false}</script>
        </head><body><article id="main-article">
        <p class="c-paragraph">\(String(repeating: "Complete archived reporting. ", count: 150))</p>
        </article><script>\(String(repeating: " ", count: 600_000))</script></body></html>
        """
        runner.fetcher.respond(to: url, body: gated)
        runner.fetcher.respond(to: query+"&sort=reverse", body: #"[["timestamp"],["20260307154638"]]"#)
        runner.fetcher.respond(to: query, body: "[]")
        runner.fetcher.delays[query] = 5
        runner.fetcher.respond(to: "https://web.archive.org/web/20260307154638id_/"+url, body: html)
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: .init(url: url, html: gated, source: "fetch"), reason: .save, context: .app), timeout: 2, as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("No article") }
        XCTAssertTrue(article.html.contains("Complete archived reporting"))
        XCTAssertTrue(runner.fetcher.requests.contains { $0.url.absoluteString == query })
    }

    func testDailyBeastAstroContinuationDoesNotNeedArchiveOrBrowserInJSC() async throws {
        try load("publisher-access")
        let url = "https://www.thedailybeast.com/animated-pete-hegseth-snaps-at-press-during-wild-pentagon-briefing"
        let html = try String(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Plugins/dailybeast-astro.html"), encoding: .utf8)
        runner.fetcher.respond(to: url, body: html)
        let teaser = """
        <html><head><script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":false}</script></head>
        <body><article id="article-content"><p data-block-type="text">Only the opening is available.</p>
        <div class="tdb-paywall">Subscribe to read.</div></article></body></html>
        """
        // A captured full page, initial fetch, and teaser followed by a full
        // probe must all finish without archives or a deferred browser.
        for mode in 0...2 {
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
                argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                    page: mode == 1 ? nil : .init(url: url, html: mode == 0 ? html : teaser, source: "fetch"),
                    reason: .save, context: .share), timeout: 2, as: PluginIngestAnswer.self)
            guard case let .model(.article(article)) = answer else { return XCTFail("No article") }
            XCTAssertEqual(article.title, "Daily Beast regression")
            XCTAssertEqual(article.author, "Fixture Reporter")
            for n in 1...6 { XCTAssertTrue(article.html.contains("Paragraph \(n).")) }
            XCTAssertTrue(article.html.contains("fixture.jpg"))
            XCTAssertTrue(article.html.contains("inline source"))
            XCTAssertFalse(article.html.contains("must not appear"))
            XCTAssertFalse(article.html.contains("Subscribe to read"))
        }
        XCTAssertTrue(runner.fetcher.requests.count >= 2)
        XCTAssertTrue(runner.fetcher.requests.allSatisfy { $0.url.absoluteString == url })
    }

    func testNewYorkerKeepsOpeningAndPaywallMarkedProseInJSC() async throws {
        try load("publisher-access")
        let url = "https://www.newyorker.com/magazine/2026/10/05/cookie-monster-tries-to-meet-his-ai-mandate"
        let html = try String(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Plugins/newyorker-paywall-paragraphs.html"), encoding: .utf8)
        runner.fetcher.respond(to: url, body: html)
        for capturedPage in [true, false] {
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
                argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                    page: capturedPage ? .init(url: url, html: html, source: "safari") : nil,
                    reason: .save, context: .share), timeout: 2, as: PluginIngestAnswer.self)
            guard case let .model(.article(article)) = answer else { return XCTFail("No article") }
            XCTAssertEqual(article.title, "New Yorker regression")
            XCTAssertEqual(article.author, "Fixture Reporter")
            XCTAssertTrue(article.html.hasPrefix("<p class=\"has-dropcap body dropcap has-dropcap__lead-standard-heading\">Me resident cookie expert"))
            XCTAssertEqual(article.html.components(separatedBy: "<p ").count - 1, 22)
            var remainder = article.html[...]
            for n in 2...22 {
                let marker = String(format: "Paragraph %02d.", n)
                guard let range = remainder.range(of: marker) else { return XCTFail("Missing or reordered \(marker)") }
                remainder = remainder[range.upperBound...]
            }
            XCTAssertTrue(article.html.contains("inline source"))
            XCTAssertTrue(article.html.contains("fixture.jpg"))
            XCTAssertFalse(article.html.contains("must not appear"))
        }
        XCTAssertEqual(runner.fetcher.requests.map { $0.url.absoluteString }, [url])
    }

    func testWebPluginExtractsCompleteNewYorkerArticle() async throws {
        let useLiveCapture = ProcessInfo.processInfo.environment["LUNA_NEWYORKER_LIVE_FIXTURE"] == "1"
        try load("web")
        let url = "https://www.newyorker.com/magazine/2026/10/05/cookie-monster-tries-to-meet-his-ai-mandate"
        let fixture = useLiveCapture ? URL(fileURLWithPath: "/tmp/luna-newyorker-cookie.html")
            : root.appendingPathComponent("LunaTests/Fixtures/Plugins/newyorker-paywall-paragraphs.html")
        runner.fetcher.respond(to: url, body: try String(contentsOf: fixture, encoding: .utf8))
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.web",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: nil, reason: .save, context: .app), as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("New Yorker page did not produce an article") }
        XCTAssertTrue(article.html.hasPrefix("<p class=\"has-dropcap body dropcap has-dropcap__lead-standard-heading\">Me resident cookie expert"))
        XCTAssertEqual(article.html.components(separatedBy: "<p ").count - 1, 22)
        XCTAssertTrue(article.html.contains(useLiveCapture ? "not actual monster" : "Paragraph 22."),
                      "The ending must also survive")
        XCTAssertEqual(runner.fetcher.requests.count, 1)
    }

    func testNewYorkerNormalPluginWalkPersistsTheOpening() async throws {
        let scope = PluginAdopterScope()
        defer { scope.restore() }
        PluginModelAdopters.article = ArticleModelAdopter()
        try load("web")
        try load("publisher-access")
        let url = URL(string: "https://www.newyorker.com/magazine/2026/10/05/cookie-monster-tries-to-meet-his-ai-mandate")!
        let html = try String(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Plugins/newyorker-paywall-paragraphs.html"), encoding: .utf8)
        runner.fetcher.respond(to: url.absoluteString, body: html)
        let stage = PluginIngestStage(invoker: runner.runtime, processKind: .app)
        let result = await stage.run(IngestInput(url: url, source: .manual), fetcher: MockArticleFetcher())
        guard case let .outcome(.article(content, _), owner) = result else { return XCTFail("No article from the normal plugin walk") }
        XCTAssertEqual(owner, "app.luna.web", "The first eligible plugin must preserve the opening before publisher recovery runs")
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("save-regression"))
        let item = saves.add(urlString: url.absoluteString)
        _ = saves.saveContent(content, for: item)
        let saved = try XCTUnwrap(saves.item(withID: item.id))
        let stored = try XCTUnwrap(saves.content(for: saved))
        let paragraphs = stored.blocks.filter { $0.kind == .paragraph }
        XCTAssertEqual(paragraphs.count, 22)
        XCTAssertTrue(paragraphs.first?.text.hasPrefix("Me resident cookie expert") == true)
        XCTAssertTrue(paragraphs[1].text.hasPrefix("Matt here to"))
        XCTAssertFalse(stored.blocks.contains { $0.text.contains("must not appear") })
        XCTAssertEqual(runner.fetcher.requests.count, 1)
    }

    func testPublisherReadsSpecificTimeMapSnapshotWithoutOpeningABrowser() async throws {
        try load("publisher-access")
        let url = "https://www.wsj.com/tech/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-160eec6b"
        let snapshot = "https://archive.md/20261015021530/"+url
        runner.fetcher.respond(to: url, body: "<article><p>Subscribe to read</p></article>")
        runner.fetcher.respond(to: "https://archive.is/timemap/"+url, body: """
            <http://archive.md/timegate/\(url)>; rel="timegate",
            <http://archive.md/20261015021530/\(url)>; rel="first last memento"; datetime="Thu, 15 Oct 2026 02:15:30 GMT"
            """)
        runner.fetcher.respond(to: snapshot, body: """
            <html><head><title>Recovered WSJ</title></head><body><div id="CONTENT">
            <p>\(String(repeating: "Full archived reporting on trade secrets. ", count: 100))</p>
            </div></body></html>
            """)
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                                           page: nil, reason: .save, context: .app), as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("No article from TimeMap snapshot") }
        XCTAssertTrue(article.html.contains("Full archived reporting"))
        XCTAssertTrue(runner.fetcher.requests.contains { $0.url.absoluteString == snapshot })
    }

    func testWSJRecoversCanonicalSyndicationWhenArchiveCapturedOnlyBotGate() async throws {
        try await assertWSJSyndication(canonicalMatches: true)
        if ProcessInfo.processInfo.environment["LUNA_WSJ_LIVE_FIXTURES"] == "1" {
            try await assertWSJCapturedLivePublisherPages()
        }
    }

    func testWSJRejectsSyndicationForADifferentCanonicalStory() async throws {
        try await assertWSJSyndication(canonicalMatches: false)
    }

    func testWSJDiscoversRenamedSyndicationFromIndexSummary() async throws {
        try await assertWSJSyndication(canonicalMatches: true, renamed: true)
        if ProcessInfo.processInfo.environment["LUNA_WSJ_DEMIS_LIVE_FIXTURES"] == "1" {
            try await assertWSJDemisHassabisCapturedLivePublisherPages()
        }
    }

    func testWSJRejectsRenamedSyndicationForADifferentCanonicalStory() async throws {
        try await assertWSJSyndication(canonicalMatches: false, renamed: true)
    }

    private func assertWSJSyndication(canonicalMatches: Bool, renamed: Bool = false) async throws {
        try load("publisher-access")
        let url = renamed
            ? "https://www.wsj.com/tech/ai/demis-hassabis-ai-deepmind-google-isomorphic-2b4e3153"
            : "https://www.wsj.com/tech/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-160eec6b"
        let copy = renamed
            ? "https://www.livemint.com/global/why-ai-s-deepest-mind-believes-the-world-is-about-to-change-radically-11792584394493.html"
            : "https://www.livemint.com/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-11792030183031.html"
        let snapshot = "https://archive.md/20261015021530/" + url
        runner.fetcher.respond(to: url, body: "<article><p>Subscribe to read</p></article>")
        runner.fetcher.respond(to: "https://archive.is/timemap/" + url,
                               body: "<\(snapshot)>; rel=\"last memento\"")
        runner.fetcher.respond(to: snapshot, body: "<div id=\"CONTENT\">Please enable JS and disable any ad blocker</div>")
        let unrelated = (1...5).map { "<a href=\"/global/unrelated-story-\($0).html\">Other reporting</a>" }.joined()
        let summary = renamed ? """
            <script type="application/ld+json">{"@type":"ItemList","itemListElement":[
            {"@type":"ListItem","url":"\(copy)","name":"A different headline","description":"A profile of Demis Hassabis."}
            ]}</script>
            """ : ""
        runner.fetcher.respond(to: "https://www.livemint.com/wsj",
                               body: unrelated + "<a href=\"\(copy)\">Syndicated story</a>" + summary)
        let canonical = canonicalMatches ? url : "https://www.wsj.com/tech/ai/different-story-12345678"
        runner.fetcher.respond(to: copy, body: """
            <html><head><title>Syndicated reporting</title><link rel="canonical" href="\(canonical)">
            <script type="application/ld+json">{"@type":"NewsArticle","articleBody":"\(String(repeating: "Opening paragraph. ", count: 20))"}</script></head>
            <body><div id="mainArea"><div class="storyParagraph"><p>Opening paragraph.</p></div>
            <div class="paywall-slot">
            <div class="storyParagraph"><p>\(String(repeating: "Complete syndicated reporting. ", count: 150))</p></div>
            <div class="storyParagraph"><p>Closing paragraph of the syndicated story.</p></div>
            </div></div></body></html>
            """)
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: nil, reason: .save, context: .app), as: PluginIngestAnswer.self)
        XCTAssertTrue(runner.fetcher.requests.contains { $0.url.absoluteString == copy })
        XCTAssertFalse(runner.fetcher.requests.contains { $0.url.absoluteString.contains("unrelated-story") })
        if canonicalMatches {
            guard case let .model(.article(article)) = answer else { return XCTFail("No syndicated article") }
            XCTAssertTrue(article.html.contains("Opening paragraph."))
            XCTAssertTrue(article.html.contains("Complete syndicated reporting"))
            XCTAssertTrue(article.html.contains("Closing paragraph of the syndicated story."))
            XCTAssertEqual(article.baseURL?.absoluteString, copy)
        } else {
            guard case .declined = answer else { return XCTFail("Unrelated canonical accepted") }
        }
    }

    private func assertWSJCapturedLivePublisherPages() async throws {
        let url = "https://www.wsj.com/tech/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-160eec6b"
        let copy = "https://www.livemint.com/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-11792030183031.html"
        for (address, file) in [(url, "original"), ("https://www.livemint.com/wsj", "index"), (copy, "copy")] {
            runner.fetcher.respond(to: address, body: try String(contentsOfFile: "/tmp/luna-wsj-" + file + ".html", encoding: .utf8))
        }
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: nil, reason: .save, context: .app), as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("Live pages failed to recover article") }
        XCTAssertTrue(article.html.contains("San Francisco playground"))
        XCTAssertTrue(article.html.contains("foundation models"), "the end of the article must be present")
        XCTAssertEqual(article.baseURL?.absoluteString, copy)
    }

    private func assertWSJDemisHassabisCapturedLivePublisherPages() async throws {
        let url = "https://www.wsj.com/tech/ai/demis-hassabis-ai-deepmind-google-isomorphic-2b4e3153"
        let copy = "https://www.livemint.com/global/why-ai-s-deepest-mind-believes-the-world-is-about-to-change-radically-11792584394493.html"
        for (address, file) in [(url, "live"), ("https://www.livemint.com/wsj", "mint-index"), (copy, "mint")] {
            runner.fetcher.respond(to: address, body: try String(contentsOfFile: "/tmp/luna-wsj-" + file + ".html", encoding: .utf8))
        }
        let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
            argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                page: nil, reason: .save, context: .share), as: PluginIngestAnswer.self)
        guard case let .model(.article(article)) = answer else { return XCTFail("Live pages failed to recover article") }
        XCTAssertTrue(article.html.contains("YOU CAN LEARN"))
        XCTAssertTrue(article.html.contains("Yorkshire tea"), "The ending must also survive")
        XCTAssertGreaterThan(article.html.count, 15_000)
        XCTAssertEqual(article.baseURL?.absoluteString, copy)
    }

    @MainActor
    private final class WSJArchiveBrowser: PluginBrowserPresenting {
        var urls: [String] = []
        var stages: [String] = []
        var submittedURL: String?
        let html: String
        init(html: String) { self.html = html }
        func presentBrowserStep(_ request: PluginBrowserRequest, pluginID: String) async -> PluginBrowserResult? {
            urls.append(request.url.absoluteString)
            let context = JSContext()!
            // archive.li's real CAPTCHA has the site name as its title, and
            // its widget is #g-recaptcha. The title-only probe hid it forever.
            context.evaluateScript("""
                var location={pathname:'/snapshot'};
                var document={title:'archive.li', body:{innerText:'Why do I have to complete a CAPTCHA?'},
                  querySelectorAll:()=>[], querySelector:s=>s.includes('#g-recaptcha')?{}:null};
                """)
            stages.append(context.evaluateScript(request.detect)?.toString() ?? "")
            // A short teaser article comes before #CONTENT; an ad's CAPTCHA
            // remains after the real article appears. Full content must win.
            context.evaluateScript("""
                document.body.innerText='Archived article';
                document.querySelectorAll=s=>s.includes('#CONTENT')?[{innerText:'Teaser'}, {innerText:'Full reporting. '.repeat(160)}]:[];
                """)
            stages.append(context.evaluateScript(request.detect)?.toString() ?? "")
            context.evaluateScript("""
                var window={};location.pathname='/';
                var input={value:'',form:{submit:()=>{window.submitted=input.value;}}};
                document.querySelector=s=>s==='input[name="url"]'?input:null;
                document.querySelectorAll=()=>[];
                """)
            stages.append(context.evaluateScript(request.detect)?.toString() ?? "")
            submittedURL = context.evaluateScript("window.submitted")?.toString()
            return PluginBrowserResult(url: "https://archive.li/fixture", html: html,
                                       title: "Recovered WSJ", cookieHeader: "", cookies: [])
        }
    }

    @MainActor
    func testWSJUsesArchiveRevealsCaptchaAndExtractsSnapshotBeyondTeasers() async throws {
        try load("publisher-access")
        let url = "https://www.wsj.com/tech/ai/ai-companies-play-cat-and-mouse-with-secret-stealing-spies-160eec6b"
        let saves = SavesStore(containerURL: runner.containerURL.appendingPathComponent("browser-saves"))
        let saved = saves.add(urlString: url)
        let browser = WSJArchiveBrowser(html: """
            <html><head><title>Recovered WSJ</title></head><body>
            <article><p>Unrelated teaser must not appear</p></article>
            <div id="CONTENT"><div><h1>Recovered WSJ</h1>
            <div>\(String(repeating: "Complete article reporting about protecting trade secrets. ", count: 100))</div>
            <div>Final paragraph of recovered reporting.</div></div></div></body></html>
            """)
        runner.capabilities.register(PluginBrowserBridge(
            processKind: .app, scheduler: runner.runtime,
            requests: PluginBrowserRequestStore(saves: saves), presenter: browser))
        // Registering a new capability requires reloading the plugin context.
        _ = runner.runtime.loadAll()
        runner.fetcher.respond(to: url, body: "<article><p>Subscribe to read</p></article>")
        let answer: PluginIngestAnswer? = await PluginIngestScope.run(
            saveID: saved.id, pluginID: "app.luna.publisher-access") {
                await runner.invoke(.ingest, pluginID: "app.luna.publisher-access",
                    argument: PluginIngestHookInput(url: url, claim: .init(kind: .article, itemID: nil),
                        page: nil, reason: .save, context: .app, saveID: saved.id.uuidString),
                    timeout: 5, as: PluginIngestAnswer.self)
            }
        XCTAssertEqual(browser.urls, ["https://archive.is/"])
        XCTAssertEqual(browser.stages, ["challenge", "done", "wait"])
        XCTAssertEqual(browser.submittedURL, url, "the homepage submits the article without typing")
        guard case let .model(.article(article)) = answer else { return XCTFail("No recovered WSJ article") }
        XCTAssertTrue(article.html.contains("Final paragraph"))
        XCTAssertFalse(article.html.contains("Unrelated teaser"))
        XCTAssertEqual(article.baseURL?.absoluteString, url)
    }

    struct ArticleParityCase: Decodable {
        let name: String
        let url: String
        let html: String
        let contains: [String]
        let excludes: [String]
        let isNull: Bool
    }
    func testLegacyArticleFixturesThroughShippingJavaScriptCorePlugin() async throws {
        try load("web")
        let data = try Data(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Plugins/web-parity.json"))
        for fixture in try JSONDecoder().decode([ArticleParityCase].self, from: data) {
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.web",
                argument: PluginIngestHookInput(url: fixture.url, claim: .init(kind: .article, itemID: nil),
                    page: .init(url: fixture.url, html: fixture.html, source: "fetch"), reason: .save, context: .app), as: PluginIngestAnswer.self)
            if fixture.isNull {
                guard case .declined = answer else { XCTFail("Expected decline: \(fixture.name)"); continue }
            } else {
                guard case let .model(.article(article)) = answer else { XCTFail("No article: \(fixture.name)"); continue }
                // DOM serializers differ in whitespace; compare normalized markup.
                func normalize(_ text: String) -> String { text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) }
                for value in fixture.contains { XCTAssertTrue(normalize(article.html).contains(normalize(value)), fixture.name) }
                for value in fixture.excludes { XCTAssertFalse(article.html.contains(value), fixture.name) }
            }
        }
    }
    func testGenericEmbeddedRetailFixtures() async throws {
        try load("web")
        for (fixture, expected) in [("bunnings-nextdata", "99"), ("nested-currency-state", "49.9")] {
            let url = "https://shop.example/products/thing"
            let html = try String(contentsOf: root.appendingPathComponent("LunaTests/Fixtures/Products/\(fixture).html"), encoding: .utf8)
            runner.fetcher.respond(to: url, body: html)
            let answer: PluginIngestAnswer? = await runner.invoke(.ingest, pluginID: "app.luna.web",
                argument: PluginIngestHookInput(url: url, claim: .init(kind: .product, itemID: nil), page: nil, reason: .refresh, context: .app), as: PluginIngestAnswer.self)
            guard case let .model(.product(product)) = answer else { XCTFail("No product: \(fixture)"); continue }
            XCTAssertEqual(product.price.amount, Decimal(string: expected))
            XCTAssertEqual(product.price.currency, "AUD")
        }
    }
}
