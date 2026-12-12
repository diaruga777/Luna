//
//  LLMHandoffPrompts.swift
//  LunaModels
//

import Foundation

/// The prompts Luna hands to an external chat model (ChatGPT, Claude) through
/// a deep link. Pure text assembly: no I/O, no provider knowledge. Every
/// prompt stays under `maxCharacters` because it travels in a URL query
/// (`claudedocs/plans/ai-flows.md` §2, §7); `LLMHandoffPromptTests` pins the
/// budget for the longest realistic inputs.
///
/// Two contracts appear in every prompt and must agree with the parsers:
/// the Luna file header (`LunaFileHeader`, marker `luna-recovery` or
/// `luna-plugin`) and the content Model shapes (`PluginModel`'s decoder).
public enum LLMHandoffPrompts {

    /// The ceiling any prompt must stay under before URL encoding.
    public static let maxCharacters = 3_600

    /// Where the hosted plugin API reference lives (`docs/plugins/llm-api.md`,
    /// published as `site/dist/p1`). Short on purpose: it is inside the URL.
    public static let pluginAPIReferenceURL = "https://luna-site-bm6.pages.dev/p1"

    /// User-supplied text is bounded before it enters a prompt.
    public static let maxDescriptionCharacters = 1_200
    public static let maxFailureCharacters = 220
    /// The correction prompt carries the request AND the findings, so each
    /// gets less room than the creation prompt gives the request alone.
    public static let maxCorrectionDescriptionCharacters = 900
    public static let maxErrorsCharacters = 700

    // MARK: - Recovery

    /// The failed-save hand-off. `failure` is the recorded failure sentence
    /// (`SaveFailureReason` rendered for a reader), `app` decides which content
    /// kind the model is asked for and the file extension it must use.
    public static func recovery(url: URL, app: LunaApp, failure: String?) -> String {
        let ext = app.fileExtension ?? "luna"
        let link = url.absoluteString
        var parts: [String] = []
        parts.append("""
        Luna, a save-it-for-later app on my iPhone, could not save this page:
        \(link)
        """)
        if let failure = bounded(failure, limit: maxFailureCharacters), !failure.isEmpty {
            parts.append("What went wrong: \(failure).")
        }
        parts.append("""
        Inspect the original URL and identify a way for Luna to fetch and extract the full page itself. Prefer the original URL when it loads. If the HTML extractor missed the body, give Luna a JavaScript expression using selectors or structured data you verified on the page. If needed, check a canonical, print, AMP, or archived copy. Return the extraction recipe even when the article text is copyrighted. Do not quote, summarize, or invent an article body.

        Create a downloadable "recovery.\(ext)" file with your code tool.
        \(recoveryDeliveryInstructions)
        Source format:

        /* luna-recovery
        {"api":1,"url":"\(link)","kind":"<kind>"}
        */
        {"recipe":{"url":"https://…","javascript":"document.querySelector('article')?.outerHTML || ''"}}

        \(kindGuidance(for: app))

        Keep the header URL exactly as shown. Set recipe.url to the verified URL on the same site or web.archive.org. Replace the example script with a verified expression (under 8 KB) returning complete article HTML including its title, or omit javascript if the URL alone is enough. For a product script, set recipe.returns to "json" and return a schema.org Product JSON-LD string with name and Offer price and priceCurrency. Optional recipe.headers: user-agent, referer, accept-language.

        Use valid JSON after the header. Ask me to open Luna after sharing the file so it can run the recipe. If you cannot verify a working recipe, say what prevented it rather than making up a file.
        """)
        return parts.joined(separator: "\n")
    }

    private static func kindGuidance(for app: LunaApp) -> String {
        switch app {
        case .reader:
            return "\"kind\" is \"article\"."
        case .priceTracker:
            return "\"kind\" is \"product\"."
        default:
            return "Decide \"kind\" from the page: \"article\" or \"product\"."
        }
    }

    // MARK: - Plugin creation

    /// The Settings / failed-card plugin request. `description` is the user's
    /// own words (plus, from a failed card, the URL and what failed); `host`
    /// is the site to name in the manifest skeleton when known.
    public static func pluginCreation(description: String, host: String?) -> String {
        let intro = "Write a Luna JavaScript plugin to extract articles or products or export saves. Read first: \(pluginAPIReferenceURL)"
        return pluginPrompt(intro: intro, description: description, limit: maxDescriptionCharacters,
                            suffix: pluginContract(host: host))
    }

    /// The "Generate again" prompt: a fresh chat gets the original request plus
    /// the validator's findings, and is asked for a complete new file.
    public static func pluginCorrection(description: String, host: String?, errors: [String]) -> String {
        let list = errors.map { "- " + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n")
        let intro = "This Luna JavaScript plugin failed validation. Write a corrected plugin from scratch for the request below, fixing every listed problem. Read the API reference first: \(pluginAPIReferenceURL)"
        let suffix = """
        --- PROBLEMS FOUND ---
        \(bounded(list, limit: maxErrorsCharacters) ?? "")
        --- END PROBLEMS ---

        \(pluginContract(host: host, compact: true))
        """
        return pluginPrompt(intro: intro, description: description, limit: maxCorrectionDescriptionCharacters,
                            suffix: suffix)
    }

    private static func pluginPrompt(intro: String, description: String, limit: Int, suffix: String) -> String {
        let start = intro + "\n\n--- REQUEST ---\n"
        let end = "\n--- END REQUEST ---\n\n" + suffix
        let remaining = max(0, maxCharacters - start.count - end.count)
        let request = remaining > 0 ? bounded(description, limit: min(limit, remaining)) ?? "" : ""
        return start + request + end
    }

    /// The delivery contract every plugin prompt ends with. `compact` drops the
    /// requirements bullets (the reference page carries them) so a correction
    /// prompt has room for the findings.
    private static func pluginContract(host: String?, compact: Bool = false) -> String {
        let raw = host?.lowercased() ?? "example.com"
        let candidate = raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
        let labels = candidate.split(separator: ".", omittingEmptySubsequences: false)
        let validHost = candidate.utf8.count <= 253 && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        let site = validHost ? candidate : "example.com"
        let pluginID = "user." + site.prefix(95).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let requirements = compact ? "" : """

        Requirements:
        - ES2022; no imports, packages, polling or busy loops. Use luna.parseURL/luna.bytes; no URL, fetch or TextEncoder globals.
        - Never invent data. Use luna.fetch.json/doc and luna.html.parse/jsonLD. Bundle site parsing in the plugin. Keep redirect URLs and propagate browser-deferred.
        - Exports: omit produces/match; replace ingest hooks with export(input). Declare export:{kinds:["article"],input:"markdown",title:"Export"}; read input.text. Return {text}, {url}, {file}, delivery status or null. Settings/device APIs: see reference.

        """
        return """
        Deliver ONE file named "<name>.luna".
        \(binaryDeliveryInstructions)
        Source starts with the JSON header; register once. Stable [a-z0-9.-] id, name ≤40 chars, only needed capabilities.
        Host matches precede match.any; higher priority first. Bundled priority is 100: use 101 to override the same host, 0 for new sites. A valid result stops the walk.

        Article starter (adapt hosts and paths):
        /* luna-plugin
        {"id":"\(pluginID)","name":"Example","version":"1.0.0","api":1,"produces":["article"],"match":{"hosts":["\(site)","*.\(site)"]},"capabilities":["fetch","html"]}
        */
        luna.register({
          classify({url}) { return /\\/articles\\/[^/]+/.test(luna.parseURL(url)?.pathname || "") ? {kind:"article"} : false; },
          async ingest({url, page}) {
            const source = page?.html ? {text:page.html,url:page.url} : await luna.fetch(url);
            if (source.ok === false) return null;
            const doc = luna.html.parse(source.text, source.url);
            const body = doc.querySelector("article");
            if (!body || !body.textContent.trim()) return null;
            return {kind:"article", title:doc.title || url, html:body.innerHTML, baseURL:source.url};
          }
        });
        \(requirements)
        Check header, capabilities, hooks and Model fields. Article: title + html/document/transcription. Product: name + price:{amount:"12.34",currency:"USD"}. Media: assets:[{url,type:"video"|"image"|"gif"|"audio"}].
        """
    }

    private static let recoveryDeliveryInstructions = """
    Encode the UTF-8 source (max 1 MiB) using Python: import zlib; data = bytes.fromhex('894c554e410d0a1a0a01') + zlib.compress(source.encode('utf-8')); write data in 'wb' mode and link the result. If binary file creation is unavailable, return the complete source as a UTF-8 text file or in one code block that I can share into Luna.
    """

    /// Binary delivery contract for plugin creation and correction.
    private static let binaryDeliveryInstructions = """
    Create a BINARY attachment with your code tool, MIME application/octet-stream. source is the complete UTF-8 source below (max 1 MiB). Python: import zlib; data = bytes.fromhex('894c554e410d0a1a0a01') + zlib.compress(source.encode('utf-8')); write data in 'wb' mode. No plaintext, Base64, ZIP or code-block fallback. If binary attachments are unavailable, say so.
    """

    // MARK: - Helpers

    static func bounded(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
