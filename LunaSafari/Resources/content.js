// Offers Luna Reader actions for articles and products, then hands the
// selected page to the app.

(function () {
    "use strict";

    // The background script injects this via scripting.executeScript, which can
    // fire more than once per document — run our setup only the first time.
    if (window.__queueContentScriptRan) { return; }
    window.__queueContentScriptRan = true;

    // ── Colour ──────────────────────────────────────────────────────────────────
    // Luna's per-app identity colours, hand-copied by VALUE from
    // `LunaSurfacePalette.baseColor(for:)` (LunaDesignSystem) because this target
    // links no package — the same tolerable hand-copy as the App-Group key
    // formats, and pinned to the Swift by `SafariSurfaceTintTests`.
    var SURFACE_TINTS = {
        luna: "#5856D6",
        reader: "#ADB5F6",
        pricetracker: "#07FF9D"
    };
    // The central app's Luna indigo is also the fallback anywhere the native
    // handler didn't say which surface this is.
    var QUEUE_INDIGO = SURFACE_TINTS.luna;

    // Pills use the saved kind’s colour. Setup uses Luna’s colour.
    var KIND_TINTS = {
        article: SURFACE_TINTS.reader,
        product: SURFACE_TINTS.pricetracker
    };

    function surfaceTint(context) {
        var surface = context && context.surface;
        return (surface && SURFACE_TINTS[surface]) || QUEUE_INDIGO;
    }

    /// `#rrggbb` → [r, g, b]. Anything unparseable reads as the Luna indigo
    /// rather than as black, so a typo can never render an invisible pill.
    function tintChannels(hex) {
        var match = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex || "");
        if (!match) { return [0x58, 0x56, 0xD6]; }
        return [parseInt(match[1], 16), parseInt(match[2], 16), parseInt(match[3], 16)];
    }

    /// WCAG relative luminance, which is what decides the text colour below.
    function tintLuminance(hex) {
        var channels = tintChannels(hex);
        var linear = channels.map(function (value) {
            var unit = value / 255;
            return unit <= 0.03928 ? unit / 12.92 : Math.pow((unit + 0.055) / 1.055, 2.4);
        });
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
    }

    // The identity colours span nearly the whole brightness range — the Price
    // Tracker's green is a near-neon and the Reader's periwinkle is pale, while
    // the Luna indigo is deep — so a pill filled with
    // one of them cannot also have a fixed text colour. 0.19 is where white and
    // this near-black tie on contrast (1.05/(L+0.05) == (L+0.05)/0.0555), so
    // picking the winner keeps every pill legible without tempering the colour
    // the app is actually identified by.
    var TINT_INK = "#12121a";
    var TINT_CROSSOVER_LUMINANCE = 0.19;

    function tintForeground(hex) {
        return tintLuminance(hex) > TINT_CROSSOVER_LUMINANCE ? TINT_INK : "#ffffff";
    }

    function tintRGBA(hex, alpha) {
        return "rgba(" + tintChannels(hex).join(", ") + ", " + alpha + ")";
    }

    /// `hex` mixed `amount` of the way into `baseHex` — how the two INFORMATIONAL
    /// chips carry the app's colour. They report a price rather than offering an
    /// action, so they stay the dark chip they have always been and take the tint
    /// as a cast in it; filling them would make them read as a second button.
    function tintMixed(hex, baseHex, amount) {
        var tint = tintChannels(hex);
        var base = tintChannels(baseHex);
        // Back to `#rrggbb` rather than `rgb(…)`, so a mix stays a valid input to
        // every other helper here.
        return "#" + tint.map(function (value, index) {
            var mixed = Math.round(value * amount + base[index] * (1 - amount));
            return ("0" + Math.max(0, Math.min(255, mixed)).toString(16)).slice(-2);
        }).join("");
    }

    var CHIP_BASE = "#14141a";
    var CHIP_TINT_AMOUNT = 0.22;

    function chipBackground(hex) {
        return tintMixed(hex, CHIP_BASE, CHIP_TINT_AMOUNT);
    }

    /// The same tint, darkened only as far as it takes to be readable AS TEXT on
    /// white (4.5:1). A colour already dark enough is returned untouched, so the
    /// Luna indigo  are exactly themselves.
    function readableOnWhite(hex) {
        var candidate = hex;
        for (var step = 0; step < 12; step++) {
            if (1.05 / (tintLuminance(candidate) + 0.05) >= 4.5) { return candidate; }
            candidate = tintMixed(candidate, TINT_INK, 0.82);
        }
        return TINT_INK;
    }

    // For the WKWebView harnesses, which have no extension host.
    window.__lunaSurfaceTints = SURFACE_TINTS;
    window.__lunaKindTints = KIND_TINTS;
    window.__lunaTintForeground = tintForeground;

    // Generated from ProductPageRules.swift and injected immediately before this
    // script. No local fallback is intentional: a missing artifact must not silently
    // resurrect an independently-maintained Safari rule set.
    var PRODUCT_RULES = self.__LUNA_PRODUCT_RULES || {};

    // Every string this script renders, with its English default inline.
    // `browser.i18n.getMessage` returns "" for EVERY key unless the bundle keeps
    // `_locales/<locale>/messages.json` intact, and Xcode's synchronized-group
    // resource copy flattens that folder to the bundle root — which is what
    // turned the in-page pill into a bare padding-sized stub with no text. The
    // build phase (`scripts/update_safari_extension_branding.sh`) restores the
    // directory; these defaults make an empty lookup non-fatal regardless, and
    // are also what the standalone WKWebView test harnesses see (no `browser`).
    // Keep in sync with `_locales/en/messages.json` — SafariPillLabelTests.
    var MESSAGE_DEFAULTS = {
        unlockedWithLuna: "Unlocked with Luna",
        openingLuna: "Opening Luna…",
        readInLuna: "📖  Read in Luna",
        trackInLuna: "Track in Luna",
        lunaActions: "Luna actions",
        openInLuna: "Open in Luna",
        hideLuna: "Hide",
        setupCompleteTitle: "Nice!\nYou're all set up",
        // `{app}`, NOT `$APP$`: `$NAME$` is WebExtension i18n PLACEHOLDER syntax, and
        // WebKit resolves it by asking the message entry's `placeholders` dictionary
        // for that name. An entry that declares none hands the lookup a null object
        // and `WebExtensionLocalization::localizedStringForKey` SEGFAULTS THE WHOLE
        // WEB CONTENT PROCESS — which Safari shows as "A problem repeatedly occurred"
        // on every site, because the crash lands before the one-shot flag below is
        // recorded. Substitution is ours to do (see `presentSetupCelebration`), so
        // the catalog must never carry a `$…$` token. Guarded by SafariPillLabelTests.
        returnToApp: "Return to {app}",
        // `{price}`/`{date}`, substituted the same way as `{app}` above --
        // never `$`-style syntax (see the note on `returnToApp`).
        wasPriceOnDate: "Was {price} on {date}",
        findingSellers: "Finding other sellers…",
        // `{price}`/`{seller}` -- same rule again, never `$`-style syntax.
        priceAtSeller: "{price} at {seller}",
        noBetterPrice: "No better price found",
        sellerLookupFailed: "Unable to find better prices"
    };

    function localizedMessage(key) {
        var localized = "";
        if (typeof browser !== "undefined" && browser.i18n) {
            localized = browser.i18n.getMessage(key) || "";
        }
        return localized || MESSAGE_DEFAULTS[key] || "";
    }
    window.__lunaLocalizedMessage = localizedMessage;
    window.__lunaMessageDefaults = MESSAGE_DEFAULTS;

    function productRuleArray(name) {
        return Array.isArray(PRODUCT_RULES[name]) ? PRODUCT_RULES[name] : [];
    }

    // Mirrors PaywallDetector.gateMarkers (Swift) — keep in sync. Gate phrases only
    // appear when an article body is cut off behind a subscription wall.
    var GATE_MARKERS = [
        "to continue reading", "continue reading this article", "continue reading with",
        "login or signup to continue", "log in or sign up to continue",
        "sign in to continue reading", "log in to continue reading",
        "subscribe to continue", "subscribe to read", "register to continue",
        "sign up to continue reading", "subscribe now for unlimited",
        "subscribe for unlimited access", "this article is for subscribers",
        "this story is for subscribers", "this content is for subscribers",
        "available to subscribers", "subscribers only", "subscriber exclusive",
        "to read the full article", "to read the full story", "for full access",
        "already a subscriber? log in", "already a subscriber? sign in",
        "unlock this article", "this article is reserved for subscribers"
    ];

    function requestButtonContext(attempt) {
        return withTimeout(browser.runtime.sendMessage({ type: "buttonContext" }), 8000)
            .then(function (context) {
                if (context && context.scheme) { return context; }
                throw new Error("Luna's native context is not ready");
            }).catch(function (error) {
                if (attempt >= 2) { throw error; }
                return new Promise(function (resolve) { setTimeout(resolve, 1000); })
                    .then(function () { return requestButtonContext(attempt + 1); });
            });
    }

    // Guards every top-level extension-runtime entry point so this file can also
    // be loaded (for its heuristics) in a bare WKWebView with no `browser` global,
    // e.g. from an XCTest — see `window.__lunaLooksLikeArticle` below.
    if (typeof browser !== "undefined") {
        requestButtonContext(0).then(function (resp) {
            // The one-shot "you're all set up" confirmation takes the whole page,
            // and is deliberately independent of pill eligibility: the app sends
            // the user to an ordinary web page to prove the extension runs, and
            // that page is frequently one this app would never offer a pill on
            // (for example, Wikipedia) — while `mode: "never"` silences pills,
            // not the proof that setup worked. Pills resume when it dismisses.
            if (resp && resp.celebrateSetup) {
                presentSetupCelebration(resp, function () { startPillDecision(resp); });
                return;
            }
            startPillDecision(resp);
        }).catch(function () {});

        // Reveal the article body in Safari (the Referer rewrite that unlocks the
        // server response is applied declaratively by the background ruleset; this
        // strips the leftover overlay/clamp so the reader — and the user, right
        // here in Safari — sees the full article). The native handler answers
        // `enabled` only for article-handling hosts (Reader and the central Luna
        // app) — unlocking is article handling, so the Downloader and Price
        // Tracker extensions never reveal.
        browser.runtime.sendMessage({ type: "bypassEnabled" }).then(function (resp) {
            if (!resp || !resp.enabled) { return; }
            // A publisher that answers a premium article with a server-side redirect to
            // its own subscribe page leaves NOTHING on the page to reveal — the article
            // isn't in this document. Go back to the article the interstitial names
            // (once) instead; when that fires we're navigating away, so skip the
            // cleanup for this document.
            if (escapeSubscribeInterstitial()) { return; }
            revealArticle();
        }).catch(function () {});
    }

    // ── Plugins (claudedocs/plans/plugin-platform.md §13.1) ──────────────────
    //
    // Only the central app's extension ever sees `supportsPlugins: true`; the
    // three single-kind hosts never leave `offerLunaButton`'s fixed heuristics.
    // Plugins run FIRST (§2 decision 8): a claim from the walk below wins the
    // pill outright, and only the absence of one falls through to the rest of
    // this file.

    var PLUGIN_CATALOG_CACHE_KEY = "lunaPluginCatalogCache";
    var PLUGIN_CLASSIFY_TIMEOUT_MS = 8000;
    var PLUGIN_INGEST_TIMEOUT_MS = 20000;
    var PLUGIN_PAGE_HTML_LIMIT = 200000;
    var PLUGIN_RECOVERY_DIGEST_LIMIT = 12000;

    // Keep the structure an author needs (metadata, selectors, a representative
    // content root) without copying forms, executable scripts, or element
    // values into a prompt. Native redaction runs again before sharing.
    function pluginRecoveryDigest() {
        var shell = document.createElement("div");
        document.querySelectorAll(
            "head title, head meta, head link[rel='canonical'], head script[type='application/ld+json']"
        ).forEach(function (node) { shell.appendChild(node.cloneNode(true)); });
        var source = document.querySelector("article, main, [role='main']") || document.body;
        if (source) { shell.appendChild(source.cloneNode(true)); }
        shell.querySelectorAll(
            "script:not([type='application/ld+json']), style, noscript, iframe, input, textarea, select"
        ).forEach(function (node) { node.remove(); });
        shell.querySelectorAll("*").forEach(function (node) {
            Array.prototype.slice.call(node.attributes || []).forEach(function (attribute) {
                if (/^on/i.test(attribute.name) || /^(value|nonce|integrity|srcdoc)$/i.test(attribute.name)) {
                    node.removeAttribute(attribute.name);
                }
            });
        });
        var evidence = shell.innerHTML;
        return {
            text: evidence.slice(0, PLUGIN_RECOVERY_DIGEST_LIMIT),
            truncated: evidence.length > PLUGIN_RECOVERY_DIGEST_LIMIT
        };
    }

    function withTimeout(promise, ms) {
        return new Promise(function (resolve, reject) {
            var settled = false;
            var timer = setTimeout(function () {
                if (settled) { return; }
                settled = true;
                reject(new Error("timed out"));
            }, ms);
            promise.then(function (value) {
                if (settled) { return; }
                settled = true;
                clearTimeout(timer);
                resolve(value);
            }, function (error) {
                if (settled) { return; }
                settled = true;
                clearTimeout(timer);
                reject(error);
            });
        });
    }

    function logPluginSkip(pluginId, stage, error) {
        if (typeof browser === "undefined") { return; }
        var text = "safari plugin " + pluginId + " skipped at " + stage + ": "
            + (error && error.message ? error.message : String(error));
        var sent = browser.runtime.sendMessage({ type: "plugins.log", id: pluginId, message: text });
        if (sent && sent.catch) { sent.catch(function () {}); }
    }

    function getCachedPluginCatalog() {
        if (typeof browser === "undefined" || !browser.storage || !browser.storage.local) {
            return Promise.resolve(null);
        }
        return browser.storage.local.get(PLUGIN_CATALOG_CACHE_KEY).then(function (stored) {
            return (stored && stored[PLUGIN_CATALOG_CACHE_KEY]) || null;
        }, function () { return null; });
    }

    function setCachedPluginCatalog(catalog) {
        if (typeof browser === "undefined" || !browser.storage || !browser.storage.local) { return; }
        var obj = {};
        obj[PLUGIN_CATALOG_CACHE_KEY] = catalog;
        var saved = browser.storage.local.set(obj);
        if (saved && saved.catch) { saved.catch(function () {}); }
    }

    /// Ask for the effective enabled set before deciding. A stored catalog is
    /// only used to compare stamps, never to revive disabled/stale plugins.
    function loadPluginCatalog() {
        var cachedPromise = getCachedPluginCatalog();
        var refreshed = withTimeout(browser.runtime.sendMessage({ type: "plugins.catalog" }), PLUGIN_CLASSIFY_TIMEOUT_MS).then(function (resp) {
            if (!resp || !Array.isArray(resp.plugins)) { throw new Error("Plugin catalog is not ready"); }
            var fresh = { stamp: resp.stamp || "", plugins: resp.plugins };
            return cachedPromise.then(function (cached) {
                if (!cached || cached.stamp !== fresh.stamp) { pluginRuntimeCache = {}; setCachedPluginCatalog(fresh); }
                return fresh;
            });
        });
        return cachedPromise.then(function (cached) {
            if (cached) {
                refreshed.catch(function () {});
                return refreshed;
            }
            return refreshed;
        });
    }

    function pluginHostMatches(host, patterns) {
        host = (host || "").toLowerCase();
        for (var i = 0; i < (patterns || []).length; i++) {
            var pattern = String(patterns[i]).toLowerCase();
            if (pattern.indexOf("*.") === 0) {
                var suffix = pattern.slice(1);
                if (host === pattern.slice(2) || host.slice(-suffix.length) === suffix) { return true; }
            } else if (host === pattern) {
                return true;
            }
        }
        return false;
    }

    /// Host-matched plugins first (highest priority first, then id), then
    /// `any: true` plugins in the same order — mirrors the runtime's
    /// `matchedPlugins(forHost:)` ordering (§7.1).
    function matchedPluginsForHost(catalog, host) {
        var exact = [];
        var anyHost = [];
        ((catalog && catalog.plugins) || []).forEach(function (p) {
            if (!p || !Array.isArray(p.produces) || p.produces.length === 0) { return; }
            if (p.any) { anyHost.push(p); }
            else if (pluginHostMatches(host, p.hosts)) { exact.push(p); }
        });
        var byPriorityThenId = function (a, b) {
            if ((b.priority || 0) !== (a.priority || 0)) { return (b.priority || 0) - (a.priority || 0); }
            return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0);
        };
        exact.sort(byPriorityThenId);
        anyHost.sort(byPriorityThenId);
        return exact.concat(anyHost);
    }

    var pluginHostSourcePromise = null;
    function fetchPluginHostSource() {
        if (pluginHostSourcePromise) { return pluginHostSourcePromise; }
        pluginHostSourcePromise = withTimeout(fetch(browser.runtime.getURL("plugin_host.js"))
            .then(function (r) { return r.text(); }), PLUGIN_CLASSIFY_TIMEOUT_MS)
            .catch(function (error) { pluginHostSourcePromise = null; throw error; });
        return pluginHostSourcePromise;
    }

    var pluginRuntimeCache = {};
    /// Loads and evaluates one plugin's source in the isolated world, and
    /// answers its registered hooks. `plugin_host.js`'s text and the plugin's
    /// own text are concatenated into ONE `new Function` body, so
    /// `LunaPluginHost` (a `var` at the top of that body) and the plugin's
    /// top-level `luna.register(...)` share a scope private to this one
    /// evaluation — a second plugin gets its own `luna`, its own grants.
    function loadPluginRuntime(meta) {
        if (pluginRuntimeCache[meta.id]) { return pluginRuntimeCache[meta.id]; }
        var promise = withTimeout(Promise.all([
            fetchPluginHostSource(),
            browser.runtime.sendMessage({ type: "plugins.source", id: meta.id })
        ]), PLUGIN_CLASSIFY_TIMEOUT_MS).then(function (parts) {
            var hostSource = parts[0];
            var sourceResp = parts[1];
            if (!sourceResp || typeof sourceResp.source !== "string") {
                throw new Error((sourceResp && sourceResp.error) || "no source");
            }
            var body = hostSource + "\n;\n"
                + "var luna = LunaPluginHost.createBridge(__pluginConfig, __pluginSendNative);\n"
                + sourceResp.source + "\n"
                + "return luna;";
            var factory = new Function("__pluginConfig", "__pluginSendNative", body);
            var config = {
                pluginId: meta.id, version: "", capabilities: meta.capabilities || [],
                locale: (navigator.language || "en").slice(0, 2)
            };
            var sendNative = function (type, payload) {
                var merged = { type: type };
                for (var key in payload) {
                    if (Object.prototype.hasOwnProperty.call(payload, key)) { merged[key] = payload[key]; }
                }
                return browser.runtime.sendMessage(merged);
            };
            var luna = factory(config, sendNative);
            var hooks = luna && luna.__registeredHooks;
            if (!hooks) { throw new Error("plugin never called luna.register"); }
            return { hooks: hooks, meta: meta };
        });
        pluginRuntimeCache[meta.id] = promise;
        promise.catch(function () {
            if (pluginRuntimeCache[meta.id] === promise) { delete pluginRuntimeCache[meta.id]; }
        });
        return promise;
    }

    /// The rendered page as a hook sees it (§3.1's `PageSnapshot`). The app's
    /// ingest stage builds one from what the pipeline fetched and names it
    /// `fetch`; here the browser already has the real thing, so a plugin need
    /// not declare `page` or refetch what is on screen. Built at most once per
    /// URL — `outerHTML` on a heavy page is not free. The full snapshot stays
    /// in this content process; only the smaller sanitized digest may be sent
    /// natively for an explicit recovery handoff.
    var pluginPageSnapshot = null;
    function pageSnapshotForPlugins() {
        if (!pluginPageSnapshot || pluginPageSnapshot.url !== location.href) {
            var rawHTML = document.documentElement ? document.documentElement.outerHTML : "";
            var recoveryDigest = pluginRecoveryDigest();
            pluginPageSnapshot = {
                url: location.href,
                html: rawHTML.slice(0, PLUGIN_PAGE_HTML_LIMIT),
                // The handoff gets a smaller, non-executable structural digest;
                // hooks retain the full separately bounded snapshot.
                digest: recoveryDigest.text,
                digestTruncated: recoveryDigest.truncated,
                title: document.title || "",
                source: "safari",
                truncated: rawHTML.length > PLUGIN_PAGE_HTML_LIMIT
            };
        }
        return pluginPageSnapshot;
    }

    /// The classify half of the walk. A claim counts only when the plugin
    /// DECLARES that kind: `PluginIngestStage.claim` refuses the same claim,
    /// and the pill is built from the kind, so an undeclared one would offer
    /// the user a route the app then refuses at `plugins.queueModel`.
    ///
    /// The answered walk carries the list it came from and its own place in
    /// it, so an `ingest` that declines can resume from the next plugin.
    function recordPluginOutcome(outcomes, meta, phase, result, message) {
        outcomes.push({
            pluginID: meta.id, version: meta.version || null, phase: phase,
            result: result, message: message ? String(message).slice(0, 512) : null
        });
    }

    function walkClassify(matched, index, outcomes, inputURL) {
        inputURL = inputURL || location.href;
        outcomes = outcomes || [];
        if (index >= matched.length) { return Promise.resolve(null); }
        var meta = matched[index];
        return loadPluginRuntime(meta).then(function (loaded) {
            if (typeof loaded.hooks.classify !== "function") {
                recordPluginOutcome(outcomes, meta, "classify", "missing-hook", "plugin has no classify hook");
                return walkClassify(matched, index + 1, outcomes, inputURL);
            }
            return withTimeout(
                Promise.resolve().then(function () {
                    return loaded.hooks.classify({
                        url: inputURL, page: inputURL === location.href ? pageSnapshotForPlugins() : null, context: "safari"
                    });
                }),
                PLUGIN_CLASSIFY_TIMEOUT_MS
            ).then(function (claim) {
                if (claim && supportsPluginModel(claim.kind) && (meta.produces || []).indexOf(claim.kind) >= 0) {
                    recordPluginOutcome(outcomes, meta, "classify", "claimed", claim.kind);
                    return {
                        plugin: meta, claim: claim, matched: matched, index: index,
                        outcomes: outcomes
                    };
                }
                if (claim && claim.kind) {
                    recordPluginOutcome(outcomes, meta, "classify", "invalid-claim", "claimed " + claim.kind);
                    logPluginSkip(
                        meta.id, "classify",
                        new Error("claimed " + claim.kind + ", which it does not declare in produces"));
                } else {
                    recordPluginOutcome(outcomes, meta, "classify", "declined", null);
                }
                return walkClassify(matched, index + 1, outcomes, inputURL);
            }, function (error) {
                recordPluginOutcome(outcomes, meta, "classify", "failed", error && error.message);
                logPluginSkip(meta.id, "classify", error);
                return walkClassify(matched, index + 1, outcomes, inputURL);
            });
        }, function (error) {
            recordPluginOutcome(outcomes, meta, "load", "failed", error && error.message);
            logPluginSkip(meta.id, "load", error);
            return walkClassify(matched, index + 1, outcomes, inputURL);
        });
    }

    function runPluginWalkForPage() {
        if (typeof browser === "undefined") { return Promise.resolve(null); }
        return loadPluginCatalog().then(function (catalog) {
            var matched = matchedPluginsForHost(catalog, location.hostname);
            if (matched.length === 0) { return null; }
            var outcomes = [];
            return walkClassify(matched, 0, outcomes).then(function (walk) {
                if (!walk && outcomes.some(function (outcome) { return outcome.result === "failed"; })) {
                    throw new Error("Plugin walk failed");
                }
                return walk;
            });
        });
    }

    /// Runs ONE plugin's `ingest` hook. Resolves to `{ model, raw, pluginId }`
    /// on a Model, `null` on a decline (the plugin read the page and passed),
    /// and REJECTS with the `browser-deferred` `LunaError` so the caller can
    /// route to the save-first hand-off instead of the plain one (§7.2).
    function supportsPluginModel(kind) {
        return kind === "article" || kind === "product";
    }

    function runPluginIngestOnce(walk, url, reason) {
        return loadPluginRuntime(walk.plugin).then(function (loaded) {
            if (typeof loaded.hooks.ingest !== "function") {
                recordPluginOutcome(
                    walk.outcomes || [], walk.plugin, "ingest", "missing-hook",
                    "plugin has no ingest hook");
                return null;
            }
            return withTimeout(
                Promise.resolve().then(function () {
                    return loaded.hooks.ingest({
                        url: url, claim: walk.claim, page: url === location.href ? pageSnapshotForPlugins() : null,
                        context: "safari", reason: reason
                    });
                }),
                PLUGIN_INGEST_TIMEOUT_MS
            );
        }).then(function (model) {
            if (!model) {
                recordPluginOutcome(walk.outcomes || [], walk.plugin, "ingest", "declined", null);
                return null;
            }
            if (model.rewriteURL) {
                if (typeof model.rewriteURL !== "string" || Object.prototype.hasOwnProperty.call(model, "kind")) return null;
                return { rewriteURL: model.rewriteURL };
            }
            if (!supportsPluginModel(model.kind) || (walk.plugin.produces || []).indexOf(model.kind) < 0) { return null; }
            recordPluginOutcome(walk.outcomes || [], walk.plugin, "ingest", "produced", model.kind);
            return { model: model, raw: JSON.stringify(model), pluginId: walk.plugin.id, url: url };
        }, function (error) {
            if (error && error.code === "browser-deferred") { throw error; }
            recordPluginOutcome(
                walk.outcomes || [], walk.plugin, "ingest", "failed", error && error.message);
            logPluginSkip(walk.plugin.id, "ingest", error);
            return null;
        });
    }

    /// "Claimed, then declined": a plugin that reads the page and answers null
    /// must not consume the URL. The walk carries on with the NEXT matched
    /// plugin's `classify`, exactly as `PluginIngestStage` does, and resolves
    /// to null only once every one of them has passed.
    function runPluginIngestForWalk(walk, url, reason, visited) {
        visited = visited || [];
        return runPluginIngestOnce(walk, url, reason).then(function (outcome) {
            if (outcome && outcome.rewriteURL) {
                var destination;
                try { destination = new URL(outcome.rewriteURL); } catch (_) { return null; }
                if (!/^https?:$/.test(destination.protocol) || visited.length >= 8
                    || destination.href === url || visited.indexOf(destination.href) >= 0) { return null; }
                return loadPluginCatalog().then(function (catalog) {
                    return walkClassify(matchedPluginsForHost(catalog, destination.hostname), 0,
                        walk.outcomes || [], destination.href);
                }).then(function (next) {
                    return next ? runPluginIngestForWalk(next, destination.href, reason, visited.concat([url])) : null;
                });
            }
            if (outcome) { return outcome; }
            var matched = walk.matched || [];
            if (walk.index + 1 >= matched.length) { return null; }
            return walkClassify(matched, walk.index + 1, walk.outcomes || [], url).then(function (nextWalk) {
                if (!nextWalk) { return null; }
                return runPluginIngestForWalk(nextWalk, url, reason, visited);
            });
        });
    }

    function pluginSaveDeepLink(resp) { return ownSchemeTarget(resp, location.href); }

    /// `<scheme>://save?url=…` — no save exists yet in Safari, so a deferred
    /// browser step starts one from scratch; the app reaches the real modal
    /// with the user present (§8.2, §8.3).
    function pluginBrowserDeferredLink(resp) {
        return ((resp && resp.scheme) || "") + "://save?url=" + encodeURIComponent(location.href);
    }

    function queueModelAndNavigate(pluginId, modelJSON, resp, resolvedURL) {
        return browser.runtime.sendMessage(
            { type: "plugins.queueModel", id: pluginId, url: resolvedURL || location.href, originalURL: location.href, model: modelJSON }
        ).then(function (qr) {
            window.location.href = (qr && qr.deepLink) || pluginSaveDeepLink(resp);
        }, function () {
            window.location.href = pluginSaveDeepLink(resp);
        });
    }

    /// The article/product save pill for a plugin claim: its tap runs
    /// `ingest` and hands the Model to the app, falling back to the plain
    /// `read?url=` hand-off when ingest declines, times out, or throws — a
    /// broken plugin must not leave the user with no way to save the page.
    function pluginSaveTargetFor(resp, walk) {
        var isProduct = walk.claim.kind === "product";
        return {
            label: localizedMessage(isProduct ? "trackInLuna" : "readInLuna"),
            tint: isProduct ? KIND_TINTS.product : KIND_TINTS.article,
            captureContent: false,
            url: function () { return pluginSaveDeepLink(resp); },
            openLuna: function () {
                var pill = document.getElementById(PILL_ID);
                if (pill) {
                    pill.setAttribute("aria-label", localizedMessage("openingLuna"));
                    pill.style.opacity = "0.7";
                    pill.style.pointerEvents = "none";
                }
                runPluginIngestForWalk(walk, location.href, "save").then(function (outcome) {
                    if (outcome) { return queueModelAndNavigate(outcome.pluginId, outcome.raw, resp, outcome.url); }
                    persistPluginRecoveryHandoff(walk.matched, walk.outcomes).then(function (link) {
                        window.location.href = link || pluginSaveDeepLink(resp);
                    });
                }, function (error) {
                    if (error && error.code === "browser-deferred") {
                        window.location.href = pluginBrowserDeferredLink(resp);
                        return;
                    }
                    window.location.href = pluginSaveDeepLink(resp);
                });
            }
        };
    }

    // This handoff deliberately lives beside the explicit save action that
    // invokes it. Merely recognizing or walking a page must not persist a
    // recovery case or open Luna.
    var pluginRecoverySentForURL = null;
    function persistPluginRecoveryHandoff(matched, outcomes) {
        if (typeof browser === "undefined" || pluginRecoverySentForURL === location.href) {
            return Promise.resolve(null);
        }
        pluginRecoverySentForURL = location.href;
        var snapshot = pageSnapshotForPlugins();
        var plugins = (matched || []).map(function (meta) {
            return {
                id: meta.id, version: meta.version || null, status: "enabled",
                hooks: ["classify", "ingest"]
            };
        });
        var page = {
            url: snapshot.url, digest: snapshot.digest,
            title: snapshot.title, source: snapshot.source,
            truncated: snapshot.truncated,
            digestTruncated: snapshot.digestTruncated
        };
        var sent = browser.runtime.sendMessage({
            type: "plugins.recoveryHandoff", url: location.href,
            page: page, plugins: plugins, outcomes: outcomes || []
        });
        return sent && sent.then
            ? sent.then(function (response) { return response && response.deepLink || null; })
                .catch(function () { return null; })
            : Promise.resolve(null);
    }

    var lunaControlsHidden = false;
    var pluginPageGeneration = 0;
    var pluginPageURL = null;
    var pluginPageWatcher = null;
    function startPillDecision(resp) {
        if (!(resp && resp.supportsPlugins)) {
            offerLunaButton(resp);
            return;
        }
        function evaluate(attempt) {
            // Event callbacks pass an Event, while retries pass a number.
            attempt = typeof attempt === "number" ? attempt : 0;
            if (attempt === 0 && pluginPageURL === location.href) { return; }
            pluginPageURL = location.href;
            var sourceURL = location.href;
            var generation = ++pluginPageGeneration;
            pluginPageSnapshot = null;
            removeLunaButton();
            if (resp.mode === "never" || lunaControlsHidden) { return; }
            function current() {
                return generation === pluginPageGeneration && sourceURL === location.href;
            }
            function retry() {
                if (!current() || attempt >= 2 || lunaControlsHidden) { return; }
                setTimeout(function () { if (current()) { evaluate(attempt + 1); } }, 1500);
            }
            runPluginWalkForPage().then(function (walk) {
                if (!current()) { return; }
                if (walk) { injectLunaButton(pluginSaveTargetFor(resp, walk)); }
            }).catch(retry);
        }
        if (!pluginPageWatcher) {
            pluginPageWatcher = setInterval(evaluate, 500);
            window.addEventListener("popstate", evaluate);
            window.addEventListener("pageshow", evaluate);
            document.addEventListener("visibilitychange", evaluate);
            // Navigation events arrive immediately across isolated worlds;
            // timers alone can be throttled after an app handoff.
            if (window.navigation) { window.navigation.addEventListener("navigatesuccess", evaluate); }
        }
        evaluate();
    }

    /// Decides which pill (if any) this page earns, from the native context.
    function offerLunaButton(resp) {
        if (resp && resp.supportsPlugins) { startPillDecision(resp); return; }
        var mode = (resp && resp.mode) || "all";
        // "Never" silences PILLS, not the passive product snapshot: extraction
        // is local, non-refreshing product data, never a save -- and the
        // history it records is what a later save's graph is seeded from.
        if (mode === "never") { recordProductSnapshotSilently(resp); return; }
        // Product pages win over the fallback article heuristics (a retail page's
        // long description can read as an article body). Deterministic known-news
        // hosts remain articles, matching Swift's Classifier/IngestPipeline:
        // publisher store cards and subscription components must not turn the
        // primary article into a Price Tracker hand-off.
        if (looksLikeProductPage()) {
            handleProductPage(resp);
            return;
        }
        if (!isArticlePage()) {
            // Some article bodies hydrate late (SPA/client-rendered pages) --
            // give the DOM a chance to settle, then re-check once. (A known
            // article host classifies immediately, so it never reaches here.)
            setTimeout(function () { tryInjectArticleButton(mode, resp); }, 2500);
            return;
        }
        if (mode === "onlyLocked" && !pageIsLocked()) { return; }
        var target = readTarget(resp);
        if (target) { injectLunaButton(target); }
    }

    // The whole pill decision, for a test that wants the REAL route to the pill
    // (which target a page earns, and what happens once it lands) rather than a
    // hand-built target handed straight to an injector.
    window.__lunaOfferLunaButton = offerLunaButton;
    window.__lunaStartPillDecision = startPillDecision;

    // The snapshot HALF of `handleProductPage`, with no pill work at all: used
    // when the suggestion mode is "never", so a silenced pill does not also
    // silence the passive price record the mode was never about.
    function recordProductSnapshotSilently(resp) {
        if (!(resp && resp.supportsProducts)) { return; }
        if (!looksLikeProductPage()) { return; }
        var snapshot = extractProductSnapshot();
        if (!snapshot) { return; }
        var sent = productSnapshotRequest(snapshot);
        if (sent && sent.catch) { sent.catch(function () {}); }
    }

    // One-shot re-check of just the article branch (mirrors the tail of
    // `offerLunaButton` above) for the 2500ms SPA retry.
    function tryInjectArticleButton(mode, resp) {
        if (!isArticlePage()) { return; }
        if (mode === "onlyLocked" && !pageIsLocked()) { return; }
        var target = readTarget(resp);
        if (target) { injectLunaButton(target); }
    }

    // ── Publisher subscribe interstitials ────────────────────────────────────────
    // Some publishers don't overlay a wall on the article; they REDIRECT the request
    // to their own subscribe page (News Corp Australia:
    // `…/subscribe/news/1/?dest=<article>&memtype=anonymous&mode=premium`). Safari's
    // address bar then shows the interstitial, and there is no article in the DOM to
    // unlock — the cleanup below has nothing to work with. So leave: navigate back to
    // the page the interstitial itself names, asking for its AMP rendering, which on
    // those sites is served un-metered (the app's `.ampQuery` bypass does the same
    // thing over URLSession — `AMPQueryBypass`).
    //
    // Deliberately narrow, because this MOVES the user:
    //   • only on a known news/article host (the shared `__LUNA_NEWS_HOSTS` list),
    //   • only on a SUBSCRIBE-family path — never a sign-in / register / checkout
    //     page, where hopping to `?next=…` would abandon something the user started,
    //   • only to an absolute http(s) target on the SAME site that isn't itself an
    //     interstitial (so a hostile `?dest=` can't make this an open redirect), and
    //   • once per target per tab, so a site that redirects straight back can't loop.

    // Mirrors the subscribe half of NewsAggregatorUnwrapper.interstitialPathSegments.
    var SUBSCRIBE_PATH_SEGMENTS = ["subscribe", "subscribes", "subscription",
        "subscriptions", "paywall", "check_cookie.html"];
    // Mirrors NewsAggregatorUnwrapper.interstitialPathSegments in full — used to
    // reject a target that is itself an interstitial.
    var INTERSTITIAL_PATH_SEGMENTS = SUBSCRIBE_PATH_SEGMENTS.concat(
        ["signin", "sign-in", "login", "log-in", "register", "checkout"]);
    // Mirrors NewsAggregatorUnwrapper.interstitialTargetParams.
    var INTERSTITIAL_TARGET_PARAMS = ["dest", "destination", "returnurl", "return_url",
        "return", "redirect", "redirecturl", "redirect_uri", "url", "next", "targeturl"];

    function pathHasSegment(pathname, segments) {
        return pathname.split("/").some(function (segment) {
            return segments.indexOf(segment.toLowerCase()) >= 0;
        });
    }

    function sameSite(a, b) {
        var x = a.replace(/^www\./, ""), y = b.replace(/^www\./, "");
        return x === y || x.endsWith("." + y) || y.endsWith("." + x);
    }

    /// The article a subscribe interstitial is holding, as an absolute URL string, or
    /// null when this page isn't one (the overwhelmingly common case). Test hook:
    /// `window.__lunaSubscribeInterstitialTarget`.
    function subscribeInterstitialTarget() {
        if (!isKnownArticleHost()) { return null; }
        if (!pathHasSegment(location.pathname, SUBSCRIBE_PATH_SEGMENTS)) { return null; }
        var candidates = [];
        try {
            var params = new URL(location.href).searchParams;
            INTERSTITIAL_TARGET_PARAMS.forEach(function (name) {
                var value = params.get(name);
                if (value) { candidates.push(value); }
            });
        } catch (e) {}
        // The same publishers also name the held article in `og:url` (with
        // `og:type=article`), which is what the browser-tier cleanup script reads.
        var ogType = document.querySelector('meta[property="og:type"][content]');
        var ogURL = document.querySelector('meta[property="og:url"][content]');
        if (ogURL && ogType && (ogType.getAttribute("content") || "").toLowerCase() === "article") {
            candidates.push(ogURL.getAttribute("content"));
        }
        for (var i = 0; i < candidates.length; i++) {
            var target;
            try { target = new URL(decodeURIComponent(candidates[i]), location.href); } catch (e) { continue; }
            if (target.protocol !== "https:" && target.protocol !== "http:") { continue; }
            if (!sameSite(target.hostname.toLowerCase(), location.hostname.toLowerCase())) { continue; }
            if (pathHasSegment(target.pathname, INTERSTITIAL_PATH_SEGMENTS)) { continue; }
            if (target.pathname === location.pathname) { continue; }
            return target.href;
        }
        return null;
    }

    /// Same transform as Swift's `AMPQueryBypass.ampQueryURL` — a bare `amp` flag
    /// appended, existing query preserved. A site that doesn't route AMP by query
    /// simply ignores it and serves the article.
    function withAMPFlag(urlString) {
        try {
            var url = new URL(urlString);
            if (url.searchParams.has("amp") || url.pathname.toLowerCase().endsWith("/amp")) {
                return url.href;
            }
            url.search = url.search ? url.search + "&amp" : "?amp";
            url.hash = "";
            return url.href;
        } catch (e) { return urlString; }
    }

    /// Leaves a subscribe interstitial for the article it holds. Returns true when a
    /// navigation was started (the caller then does nothing else with this document).
    function escapeSubscribeInterstitial() {
        var target = subscribeInterstitialTarget();
        if (!target) { return false; }
        var destination = withAMPFlag(target);
        // One attempt per destination per tab: if the site bounces us straight back to
        // the interstitial, we stop rather than ping-pong.
        var key = "__lunaInterstitialHop:" + destination;
        try {
            if (sessionStorage.getItem(key)) { return false; }
            sessionStorage.setItem(key, "1");
        } catch (e) {}
        // `replace`, not `assign`: the interstitial doesn't belong in history, and Back
        // must return to wherever the user actually came from.
        location.replace(destination);
        return true;
    }

    window.__lunaSubscribeInterstitialTarget = subscribeInterstitialTarget;
    window.__lunaWithAMPFlag = withAMPFlag;

    // Generic paywall-overlay cleanup (mirrors the app's browser-tier cleanup): remove
    // common overlay containers, un-blur/un-clamp the body, restore scroll, un-lazy
    // images. Re-runs briefly to cover late hydration.
    function revealArticle() {
        // Toast once per page, and ONLY when the cleanup actually removed or revealed a
        // recognized paywall overlay node (announced from inside `clean()`). Detecting a
        // paywall MARKER is NOT enough: many sites (e.g. New Statesman) serve the full
        // body behind a client-side registration nag whose container we don't remove and
        // don't need to — there's nothing to unlock, so claiming "Unlocked with Luna"
        // there is dishonest. (The UNHIDE class sweep also doesn't count — names like
        // "fade" are common on unrelated elements.)
        var announced = false;
        function announceUnlock() {
            if (announced) { return; }
            announced = true;
            showUnlockToast();
        }
        var REMOVE = [
            "div.paywall", "div.paywall-content", "div.meteredContent", "div#full-paywall",
            "aside#paywall", "div.subscription-wall", "div#tp-regwall", "div#tp-modal",
            "div.snippet-promotion", ".snippet-promotion", 'div[id*="-snippet-overlay"]',
            "div.modal-backdrop", 'div[class*="subscribe-wall"]', 'div[class*="regwall"]',
            "div.tp-modal", 'div[data-testid*="paywall"]', 'div[class*="PaywallOverlay"]',
            "div.piano-template",
            // Generic, structure/attribute-driven paywall containers (no site names).
            // A metering wall is commonly a component-declared node plus a backdrop and
            // an "inline backup" wall, with the article gated behind them — Business
            // Insider ships exactly this (`pw-modal-backdrop`, a `data-component-type`
            // paywall component, an `inline-backup-paywall`), and it is a very common
            // shape. The `articleChars` guard below reveals (never deletes) any of these
            // that actually holds the story, so a broad match here is safe.
            '[data-component-type*="paywall" i]',
            'div[class*="pw-modal"]',
            '[class*="paywall-backdrop"]', '[class*="paywall-overlay"]',
            '[class*="paywall-modal"]', '[class*="paywall-container"]',
            '[class*="registration-wall"]', '[class*="regi-wall"]', '[class*="reg-wall"]',
            '[class*="metering-overlay"]', '[id*="paywall"]'
        ];
        var UNHIDE = ["blurred", "blur", "gradient", "fade", "faded-content", "clipped",
            "cropped", "truncated", "locked", "is-locked", "noscroll", "no-scroll",
            "scroll-lock", "overflow-hidden", "modal-open"];
        // `paywall` is also used as the visibility class on full article paragraphs
        // (New Yorker/Condé Nast). Only strip it when this is actually an article;
        // bypass being enabled must not reveal similarly-named account/checkout UI.
        if (isArticlePage()) { UNHIDE.unshift("paywall"); }
        // Substantial article prose inside an element (>= 2 paragraphs over 60
        // chars); 0 when it holds none. Distinguishes a content wrapper from an
        // overlay/promo that happens to share a paywall class.
        function articleChars(el) {
            var ps = el.querySelectorAll("p"), c = 0, n = 0;
            for (var i = 0; i < ps.length; i++) {
                var t = (ps[i].textContent || "").trim().length;
                if (t > 60) { n++; c += t; }
            }
            return n >= 2 ? c : 0;
        }
        function reveal(el) {
            el.style.removeProperty("display");
            el.style.visibility = "visible"; el.style.opacity = "1";
            el.style.maxHeight = "none"; el.style.height = "auto";
            el.style.overflow = "visible"; el.style.filter = "none"; el.style.webkitMaskImage = "none";
            UNHIDE.forEach(function (c) { if (el.classList) { el.classList.remove(c); } });
        }
        function clean() {
            try {
                REMOVE.forEach(function (sel) {
                    document.querySelectorAll(sel).forEach(function (el) {
                        // Some sites deliver the UNLOCKED article inside the same node
                        // the paywall class names (e.g. a `.paywall` content container).
                        // Deleting it would take the story with it — so reveal a node
                        // holding real prose, and only remove a content-less overlay.
                        if (articleChars(el) > 400) { reveal(el); } else { el.remove(); }
                        announceUnlock();
                    });
                });
                // AMP subscriber gating (`amp-subscriptions`): the document ships BOTH
                // the story and the pitch, and the AMP runtime picks between them after
                // load — `[subscriptions-section="content"]` is the article, anything
                // else (`content-not-granted`, its preview) is the gate. Dropping the
                // gate and the attribute that hides the content reveals the body the
                // page already contains. Mirrors Swift's `AMPQueryBypass
                // .extractableHTML` (the silent tier) and upstream's
                // `amp_unhide_subscr_section`.
                document.querySelectorAll("[subscriptions-section]").forEach(function (el) {
                    var role = (el.getAttribute("subscriptions-section") || "").toLowerCase();
                    if (role === "content") {
                        el.removeAttribute("subscriptions-section");
                        el.style.removeProperty("display");
                    } else {
                        el.remove();
                        announceUnlock();
                    }
                });
                document.querySelectorAll("[amp-access-hide]").forEach(function (el) {
                    el.removeAttribute("amp-access-hide");
                    announceUnlock();
                });
                [document.documentElement, document.body].forEach(function (el) {
                    if (!el) { return; }
                    el.style.overflow = ""; el.style.position = ""; el.style.height = "";
                    UNHIDE.forEach(function (c) { if (el.classList) { el.classList.remove(c); } });
                });
                if (document.documentElement) { document.documentElement.style.overflow = "auto"; }
                UNHIDE.forEach(function (c) {
                    document.querySelectorAll("." + c).forEach(function (el) {
                        el.classList.remove(c);
                        el.style.filter = "none"; el.style.webkitFilter = "none";
                        el.style.maxHeight = "none"; el.style.overflow = "visible";
                        el.style.webkitMaskImage = "none";
                    });
                });
                // Un-clamp the genuine "faded teaser" a metered wall applies to its
                // content container: a HEIGHT limit COMBINED WITH a visual fade
                // (mask-image / linear-gradient / blur). Requiring BOTH is deliberate —
                // a bare `overflow:hidden` or a bare `max-height` is ubiquitous layout
                // styling, and force-revealing those (especially the repeated pass below,
                // on a complex SPA) rewrites the site's own layout/scroll containers and
                // can collapse the page to blank. Only the clamp/fade properties are
                // cleared — never height/display/visibility/opacity — so revealing the
                // hidden body can't disturb the layout engine. Prose-guarded (>= 2 real
                // paragraphs); does NOT announce an unlock (a benign clamp isn't a wall).
                document.querySelectorAll("[style]").forEach(function (el) {
                    var s = (el.getAttribute("style") || "").toLowerCase();
                    var heightClamped = /max-height\s*:/.test(s);
                    var faded = s.indexOf("mask-image") >= 0 || s.indexOf("-webkit-mask") >= 0
                        || s.indexOf("linear-gradient") >= 0 || /filter\s*:\s*blur/.test(s);
                    if (heightClamped && faded && articleChars(el) > 400) {
                        el.style.maxHeight = "none";
                        el.style.webkitMaskImage = "none"; el.style.maskImage = "none";
                        el.style.filter = "none"; el.style.webkitFilter = "none";
                        if (/overflow\s*:\s*hidden/.test(s)) { el.style.overflow = "visible"; }
                    }
                });
            } catch (e) {}
        }
        clean();
        var n = 0;
        var t = setInterval(function () { clean(); if (++n > 10) { clearInterval(t); } }, 600);
    }

    // A brief "Unlocked with Luna" capsule, centered above the corner where the
    // "Read in Luna" button sits so the two can never overlap. Fades out and
    // removes itself after a few seconds.
    function showUnlockToast() {
        if (document.getElementById("queue-unlock-toast")) { return; }
        var toast = document.createElement("div");
        toast.id = "queue-unlock-toast";
        toast.appendChild(document.createTextNode(
            localizedMessage("unlockedWithLuna")));
        applyStyle(toast, {
            position: "fixed", left: "50%",
            // The button pill is ~48px tall at bottom 20px; 84px clears it plus a gap.
            bottom: "calc(84px + env(safe-area-inset-bottom))",
            transform: "translateX(-50%)",
            // Unlocking IS article handling (only article-capable hosts reveal at
            // all), so the toast carries the article tint the pill below it does.
            zIndex: "2147483647", background: KIND_TINTS.article,
            color: tintForeground(KIND_TINTS.article),
            font: "600 15px/1 -apple-system, system-ui, sans-serif",
            boxSizing: "border-box", display: "inline-flex",
            alignItems: "center", justifyContent: "center", whiteSpace: "nowrap",
            border: "none", borderRadius: "999px", padding: "12px 20px",
            height: "auto", minHeight: "0", width: "auto", margin: "0",
            boxShadow: "0 6px 20px rgba(0,0,0,0.30)", pointerEvents: "none",
            opacity: "0", transition: "opacity 0.3s ease"
        });
        (document.body || document.documentElement).appendChild(toast);
        requestAnimationFrame(function () { toast.style.opacity = "1"; });
        setTimeout(function () {
            toast.style.opacity = "0";
            setTimeout(function () {
                if (toast.parentNode) { toast.parentNode.removeChild(toast); }
            }, 400);
        }, 3000);
    }

    // Test hook for the bare-WKWebView harness. The production path invokes the same
    // function only after the native handler confirms on-device bypass is enabled.
    window.__lunaRevealArticle = revealArticle;

    // A page worth a "Read in Luna" button: article/blog/essay/book prose, not a
    // landing page, comment thread, docs/reference page, listing, or login gate.
    // A lightweight Readability-style scorer: hard negatives are checked first
    // (teaser feed, link-heavy page, docs URL/code-heavy page, login gate); the
    // surviving candidate paragraph-like nodes are filtered (list items, hidden
    // nodes, high own-link-density, "unlikely" container ancestry) and scored by
    // sqrt(length); metadata (og:type, JSON-LD Article/BlogPosting, byline+date,
    // or a single dominant <article>) lowers the score bar. This scorer is the
    // FALLBACK for hosts not on the shared news-host list: the app recognizes known
    // news/article sites by URL host alone (see `isKnownArticleHost`), and only such
    // unknown hosts reach this DOM heuristic. On save the app re-classifies properly
    // via LunaIngest.
    function looksLikeArticle() {
        var body = document.body;
        if (!body) { return false; }
        if (hasStructuralListingShape()) { return false; }
        if (isDocPathURL()) { return false; }
        // A page whose content IS a sign-in form isn't an article — but a document-wide
        // `input[type=password]` is not that test. Publishers ship an inline sign-in
        // form in the site header (theparisreview.org carries two, one per breakpoint)
        // and a metered page routinely puts one under the teaser, so this rejected real
        // articles on sight: together with the structural shapes above it was the
        // second reason a Paris Review interview never got the pill, and removing the
        // two fields from that DOM flips this function to true on its own. A page that
        // declares itself an article is therefore exempt here too; a genuine login or
        // subscribe page declares no article and still fails.
        if (!pageDeclaresArticle() && document.querySelector('input[type="password"]')) {
            return false;
        }

        var candidates = collectArticleCandidates();
        var score = 0;
        var totalQualifyingText = 0;
        var parentTotals = new Map();
        var qualifying = [];
        for (var i = 0; i < candidates.length; i++) {
            var node = candidates[i];
            var len = (node.innerText || "").length;
            if (len < 140) { continue; }
            score += Math.sqrt(len - 140);
            totalQualifyingText += len;
            qualifying.push({ node: node, len: len });
            var parent = node.parentElement;
            if (parent) { parentTotals.set(parent, (parentTotals.get(parent) || 0) + len); }
        }

        // Documentation (continued from the URL check above): a page dominated by
        // code samples rather than qualifying prose.
        var codeLength = 0;
        var codeEls = document.querySelectorAll("pre, code");
        for (var c = 0; c < codeEls.length; c++) { codeLength += (codeEls[c].innerText || "").length; }
        if (codeLength > totalQualifyingText) { return false; }

        var largestClusterShare = 0;
        if (totalQualifyingText > 0) {
            var maxParentTotal = 0;
            parentTotals.forEach(function (total) { if (total > maxParentTotal) { maxParentTotal = total; } });
            largestClusterShare = maxParentTotal / totalQualifyingText;
        }

        if (hasStrongArticleEvidence(qualifying, totalQualifyingText)) { return score > 20; }
        return score > 40 && largestClusterShare >= 0.5;
    }

    // Exposed so tests can load this file into a bare WKWebView (no `browser`
    // global) and exercise the heuristic directly.
    window.__lunaLooksLikeArticle = looksLikeArticle;

    // The app recognizes news/article sites by URL host (NewsSites.hardPaywall / .free
    // in LunaURLClassification, via KnownSite.matches' host-suffix test). The Safari
    // extension shares that exact host data through the generated
    // `news_hosts.generated.js` (injected before this file by background.js; guarded
    // against drift by NewsSitesJSParityTests), so a known article host can still rescue
    // a metered page whose rendered teaser is too thin for the prose scorer. Host
    // recognition is deliberately a FALLBACK, however: a publisher homepage / section
    // index is on the same host and must never gain a reader pill just for that reason.
    function knownNewsHosts(key) {
        var data = (typeof self !== "undefined") ? self.__LUNA_NEWS_HOSTS : undefined;
        return (data && data[key]) || [];
    }
    function isKnownArticleHost() {
        var host = (location.hostname || "").toLowerCase();
        return hostMatches(host, knownNewsHosts("hardPaywall"))
            || hostMatches(host, knownNewsHosts("free"));
    }
    function isKnownHardPaywallHost() {
        var host = (location.hostname || "").toLowerCase();
        return hostMatches(host, knownNewsHosts("hardPaywall"));
    }
    // "Locked" for the onlyLocked suggestion mode: the app would know this is paywalled
    // by host (a hard-paywall news site) OR the page carries paywall markers. Note
    // `looksPaywalled` itself is left untouched -- it also drives the "Unlocked with
    // Luna" toast, which must stay honest to actual on-page markers.
    function pageIsLocked() {
        return isKnownHardPaywallHost() || looksPaywalled();
    }

    // Combined article verdict, exposed for the bare-WKWebView test harness.
    //
    // A known news host mirrors the app's `NewsSites.free`/`.hardPaywall` fast-path,
    // which classifies the host as `.article` OUTRIGHT with zero DOM inspection. The
    // Safari side must not be strictly weaker: POSITIVE article metadata
    // (og:type=article, or an Article/NewsArticle/BlogPosting JSON-LD node) decides
    // "article" there, and only a page carrying NO article declaration at all falls
    // back to the full index veto — so a publisher homepage on the same host still
    // gets no pill.
    //
    // Unknown hosts: an index vetoes, then the prose scorer decides. The veto's
    // STRUCTURAL half no longer applies to a page that declares itself an article
    // (see `looksLikeNonArticleIndex`) — that was what silenced the pill on
    // theparisreview.org — but the scorer still has to find real prose, so a thin
    // metered teaser on an unknown host stays pill-less. On save the app
    // re-classifies properly via LunaIngest either way.
    function isArticlePage() {
        if (isKnownArticleHost()) {
            if (pageDeclaresArticle()) { return true; }
            return !looksLikeNonArticleIndex();
        }
        if (looksLikeNonArticleIndex()) { return false; }
        return looksLikeArticle();
    }

    // Explicit "this is an article" markup, independent of how much prose has
    // rendered (so a thin metered teaser on a known host still qualifies). Reuses
    // the same signals the prose scorer treats as strong evidence.
    function pageDeclaresArticle() {
        var ogType = document.querySelector('meta[property="og:type"]');
        if (ogType && /article/i.test(ogType.getAttribute("content") || "")) { return true; }
        return hasArticleJSONLD();
    }
    window.__lunaIsArticlePage = isArticlePage;
    window.__lunaPageDeclaresArticle = pageDeclaresArticle;
    window.__lunaIsKnownHardPaywallHost = isKnownHardPaywallHost;

    // The two purely STRUCTURAL listing shapes: a cluster of sibling `<article>`
    // elements, and a page that is mostly links. Neither says anything about a page's
    // kind on its own, because both are routine on real articles — a "read next" rail
    // of related-story `<article>` cards (Business Insider ships six; a Paris Review
    // interview ships thirteen "more from this issue" cards), and the link density a
    // metered body leaves behind once the prose is cut. So a page that DECLARES itself
    // an article is exempt, on every host: a rail of cards is not a property of the
    // HOST, and while the known-news list had an exemption, a declared article
    // anywhere off that list was rejected by markup that carried no such meaning.
    //
    // Shared by the index veto and the prose scorer, which each carried their OWN copy
    // of these two lines — the scorer's copy is why theparisreview.org stayed
    // pill-less even after the veto learned to stand down, and why they must not drift
    // apart again.
    function hasStructuralListingShape() {
        var body = document.body;
        if (!body) { return false; }
        if (pageDeclaresArticle()) { return false; }
        if (document.querySelectorAll("article").length >= 4) { return true; }
        return wholePageLinkDensity(body) > 0.5;
    }

    // An index is not something Luna can read as one article, even when its publisher
    // is in the known-news host list. These are intentionally structural signals rather
    // than site names:
    //   * repeated <article>s or a link-dense page are universal listing shapes;
    //   * a page declaring itself as a landing / collection / search / site page AND
    //     exposing a cluster of headline-sized links is a publisher front/section page.
    // Requiring both metadata and the visible link cluster for the latter avoids
    // rejecting a genuine article merely because it also declares generic WebPage data.
    // A page's own LISTING declaration vetoes even when it also claims to be an
    // article, so a front page can't slip through on that claim alone.
    function looksLikeNonArticleIndex() {
        if (!document.body) { return false; }
        if (hasStructuralListingShape()) { return true; }
        return declaresListingPage() && headlineLinkCount() >= 5;
    }
    // Exposed for the bare-WKWebView harness, and specifically so
    // `SafariIndexVetoParityTests` can hold this against its Swift twin,
    // `ListingPage.isNonContentPage` (LunaHTMLClassification). The app used to have
    // no index veto at all, which is how pages that never earn a pill here still
    // reached the recents tray and the archive reader.
    window.__lunaLooksLikeNonArticleIndex = looksLikeNonArticleIndex;

    function declaresListingPage() {
        var scripts = document.querySelectorAll('script[type="application/ld+json"]');
        var combined = "";
        for (var i = 0; i < scripts.length; i++) { combined += " " + (scripts[i].textContent || "").toLowerCase(); }
        // `landing_homepage` is used by CNN and similar publisher fronts. The schema
        // types cover category, search, and site indexes without assigning meaning to a
        // generic WebPage declaration, which many real articles legitimately include.
        if (/landing[ _-]?(home)?page|front[ _-]?page/.test(combined)) { return true; }
        return /"@type"\s*:\s*"(?:collectionpage|searchresultspage|itemlist|website)"/.test(combined)
            || /"@type"\s*:\s*\[[^\]]*"(?:collectionpage|searchresultspage|itemlist|website)"/.test(combined);
    }

    // Counts distinct, substantial destination links outside chrome. A story-card grid
    // normally has many of these; article pages may have a related-links rail, but not
    // enough to combine with the explicit listing metadata above.
    function headlineLinkCount() {
        var links = document.querySelectorAll("a[href]");
        var destinations = Object.create(null);
        var count = 0;
        for (var i = 0; i < links.length; i++) {
            var link = links[i];
            if (headlineLinkIsChrome(link)) { continue; }
            var text = (link.innerText || "").replace(/\s+/g, " ").trim();
            if (text.length < 25) { continue; }
            var href = (link.getAttribute("href") || "").trim();
            if (!href || href.charAt(0) === "#" || /^(javascript:|mailto:|tel:)/i.test(href)) { continue; }
            if (destinations[href]) { continue; }
            destinations[href] = true;
            count += 1;
            if (count >= 5) { return count; }
        }
        return count;
    }

    // Story cards are intentionally counted above, so this cannot reuse
    // `ancestorDisqualifies` (which quite correctly rejects `.card` for prose
    // extraction). For a headline link we only exclude actual site chrome.
    function headlineLinkIsChrome(node) {
        var current = node;
        for (var depth = 0; current && depth <= 5; depth++) {
            var tag = (current.tagName || "").toLowerCase();
            if (tag === "nav" || tag === "header" || tag === "footer") { return true; }
            var className = typeof current.className === "string" ? current.className : "";
            var combined = (className + " " + (current.id || "")).trim();
            if (/(nav|menu|footer|header|breadcrumb|pagination|cookie|account|social|share)/i.test(combined)
                && !/(article|body|content|main|story|post|entry)/i.test(combined)) {
                return true;
            }
            if (current === document.body) { break; }
            current = current.parentElement;
        }
        return false;
    }

    // Sum of `<a>` innerText inside `root`, divided by `root`'s own innerText
    // length -- a whole-page link density above 0.5 flags a listing/nav-heavy page.
    function wholePageLinkDensity(root) {
        var totalText = (root.innerText || "").length;
        if (totalText === 0) { return 0; }
        var anchors = root.querySelectorAll("a");
        var linkText = 0;
        for (var i = 0; i < anchors.length; i++) { linkText += (anchors[i].innerText || "").length; }
        return linkText / totalText;
    }

    var DOC_URL_SEGMENTS = ["docs", "documentation", "api", "reference", "sdk", "changelog"];

    // The first or second URL path segment names a documentation section.
    function isDocPathURL() {
        var segments = location.pathname.split("/").filter(function (s) { return s.length > 0; });
        for (var i = 0; i < 2 && i < segments.length; i++) {
            if (DOC_URL_SEGMENTS.indexOf(segments[i].toLowerCase()) >= 0) { return true; }
        }
        return false;
    }

    // <p> elements, plus the deduped parent of each `div > br` pattern (old-school
    // / book-style pages formatted with <br> instead of <p>) -- never a <pre> --
    // filtered for list-item nesting, hidden nodes, high own-link-density, and
    // "unlikely" container ancestry.
    function collectArticleCandidates() {
        var raw = [];
        var paragraphs = document.querySelectorAll("p");
        for (var i = 0; i < paragraphs.length; i++) { raw.push(paragraphs[i]); }
        var brs = document.querySelectorAll("div > br");
        var seenDivs = [];
        for (var b = 0; b < brs.length; b++) {
            var div = brs[b].parentElement;
            if (div && seenDivs.indexOf(div) < 0) {
                seenDivs.push(div);
                raw.push(div);
            }
        }
        var result = [];
        for (var j = 0; j < raw.length; j++) {
            if (!isSkippableCandidate(raw[j])) { result.push(raw[j]); }
        }
        return result;
    }

    function isSkippableCandidate(node) {
        // Nested inside a list item (the `li p` selector only ever matches <p>).
        if (typeof node.matches === "function" && node.matches("li p")) { return true; }
        if (isHiddenCandidate(node)) { return true; }
        var text = node.innerText || "";
        if (text.length > 0) {
            var linkText = 0;
            var anchors = node.querySelectorAll("a");
            for (var i = 0; i < anchors.length; i++) { linkText += (anchors[i].innerText || "").length; }
            if (linkText / text.length > 0.2) { return true; }
        }
        return ancestorDisqualifies(node);
    }

    // Cheap hidden checks only (inline style / attributes) -- no getComputedStyle.
    function isHiddenCandidate(node) {
        if (node.hidden) { return true; }
        if (node.getAttribute && node.getAttribute("aria-hidden") === "true") { return true; }
        if (node.style && (node.style.display === "none" || node.style.visibility === "hidden")) { return true; }
        return false;
    }

    // UNLIKELY container names (comment threads, chrome, promo/social rails, …)
    // unless the same class/id string also reads as the POSITIVE main-content case.
    var ARTICLE_UNLIKELY_RE = /comment|disqus|replies|sidebar|footer|header|nav|menu|banner|related|promo|newsletter|social|share|card|carousel|hero|breadcrumb|pagination|popup|cookie|subscribe|testimonial|pricing|footnote/i;
    var ARTICLE_POSITIVE_RE = /article|body|content|main|story|post|entry|prose|text/i;

    // The node or any of its nearest 5 ancestors (stopping at <body>) has an
    // UNLIKELY class/id without a POSITIVE one -- checked per-ancestor, so a
    // POSITIVE great-grandparent doesn't rescue an UNLIKELY direct parent.
    function ancestorDisqualifies(node) {
        var current = node;
        for (var depth = 0; current && depth <= 5; depth++) {
            if (classIdDisqualifies(current)) { return true; }
            if (current === document.body) { break; }
            current = current.parentElement;
        }
        return false;
    }

    function classIdDisqualifies(el) {
        // `className` isn't a string on SVG elements (SVGAnimatedString there).
        var className = typeof el.className === "string" ? el.className : "";
        var combined = (className + " " + (el.id || "")).trim();
        if (!combined) { return false; }
        return ARTICLE_UNLIKELY_RE.test(combined) && !ARTICLE_POSITIVE_RE.test(combined);
    }

    // Metadata that lowers the score bar to 20 (from 40 + a cluster-concentration
    // requirement): og:type=article, a JSON-LD Article/BlogPosting node, a byline
    // + dateline pair, or a single <article> that already holds most of the
    // qualifying text.
    function hasStrongArticleEvidence(qualifying, totalQualifyingText) {
        var ogType = document.querySelector('meta[property="og:type"]');
        if (ogType && /article/i.test(ogType.getAttribute("content") || "")) { return true; }
        if (hasArticleJSONLD()) { return true; }
        if (document.querySelector('meta[name="author"], [rel="author"]') && document.querySelector("time[datetime]")) {
            return true;
        }
        var articles = document.querySelectorAll("article");
        if (articles.length === 1 && totalQualifyingText > 0) {
            var inArticle = 0;
            for (var i = 0; i < qualifying.length; i++) {
                if (articles[0].contains(qualifying[i].node)) { inArticle += qualifying[i].len; }
            }
            if (inArticle / totalQualifyingText >= 0.6) { return true; }
        }
        return false;
    }

    function hasArticleJSONLD() {
        var scripts = document.querySelectorAll('script[type="application/ld+json"]');
        for (var i = 0; i < scripts.length; i++) {
            if (/"@type"\s*:\s*"[^"]*(Article|BlogPosting)/.test(scripts[i].textContent || "")) { return true; }
        }
        return false;
    }

    // Mirrors PaywallDetector: schema.org isAccessibleForFree / content_tier, plus
    // the gate markers in the visible text.
    function looksPaywalled() {
        var compact = (document.documentElement.innerHTML || "").toLowerCase().replace(/\s+/g, "");
        if (compact.indexOf('"isaccessibleforfree":false') >= 0) { return true; }
        // content_tier value matched IN the meta tag (not a whole-doc scan).
        var tiers = ["locked", "metered", "premium"];
        for (var t = 0; t < tiers.length; t++) {
            if (compact.indexOf('content_tier"content="' + tiers[t]) >= 0
                || compact.indexOf('content-tier"content="' + tiers[t]) >= 0
                || compact.indexOf('content="' + tiers[t] + '"property="article:content_tier') >= 0) {
                return true;
            }
        }
        var text = (document.body ? document.body.innerText : "").toLowerCase();
        for (var i = 0; i < GATE_MARKERS.length; i++) {
            if (text.indexOf(GATE_MARKERS[i]) >= 0) { return true; }
        }
        return false;
    }

    // Uses ProductPageDetector's generated rule data. Only fires for a SINGLE
    // primary product (a related/recommended rail is fine); never on a search /
    // category grid showing several products at equal primacy.
    //   • A search/browse/category/deals URL is a multi-product listing — vetoed up
    //     front, whatever per-card furniture it carries (the Amazon `/s?k=…` bug).
    //   • Tier 1: structured price markup (a JSON-LD Product offer, OpenGraph product
    //     meta, or a microdata price) is decisive on its own.
    //   • Tier 2: ≥2 combinable retail signals (og:type=product, add-to-cart
    //     affordance, rating, retail URL shape) catch a single product page with no
    //     Tier-1 markup. The listing-URL veto already excludes multi-product grids,
    //     so these signals stay a standalone product classifier.
    // The Swift detector's embedded-app-state-JSON price signal is skipped here; this
    // only decides button visibility, and the app re-classifies properly on save.
    function looksLikeProductPage() {
        // Keep Safari in lockstep with Swift: a deterministic news-host match owns
        // classification before fuzzy/structured product signals. Publisher pages
        // commonly embed priced subscription offers, store cards, ratings, and
        // commerce component state that are secondary to the article itself.
        if (isKnownArticleHost()) { return false; }
        if (urlIsMultiProductListing()) { return false; }
        if (hasJSONLDProductOffer()) { return true; }
        if (parsePriceNumber(metaContent(productRuleArray("productPriceMetaNames"))) !== null) {
            return true;
        }
        if (hasMicrodataPrice()) { return true; }
        var score = 0;
        var minimumScore = PRODUCT_RULES.minimumHeuristicScore || Number.MAX_SAFE_INTEGER;
        var ogType = metaContent(["og:type"]).toLowerCase();
        if (productRuleArray("productOpenGraphTypes").indexOf(ogType) >= 0) { score += 1; }
        if (urlLooksLikeProduct()) { score += 1; }
        if (score < minimumScore && hasAddToCartAffordance()) { score += 1; }
        if (score < minimumScore && hasRatingSignal()) { score += 1; }
        return score >= minimumScore;
    }

    // Exposed so the bare-WKWebView test harness can exercise product gating directly.
    window.__lunaLooksLikeProductPage = looksLikeProductPage;

    // Uses ProductPageRules' generated listing URL data.
    // URL shapes that list many products at equal primacy (search results, browse /
    // category nodes, best-seller and deals grids). A single primary product never
    // lives at such a URL, so it is never a product page whatever per-card furniture
    // it shows.
    function urlIsMultiProductListing() {
        // A recognized single-product URL wins over a stray listing token.
        if (urlLooksLikeProduct()) { return false; }
        var segments = (location.pathname || "").split("/")
            .filter(function (s) { return s.length > 0; })
            .map(function (s) { return s.toLowerCase(); });
        // Search / browse / category / deals path segments (Amazon `/s`, `/b`; eBay
        // `/sch`; generic `/search`, `/category`, `/collections`, …).
        var listing = productRuleArray("listingFirstPathSegments");
        if (segments.length > 0 && listing.indexOf(segments[0]) >= 0) { return true; }
        var firstTwo = segments.slice(0, 2).join("/");
        if (productRuleArray("listingTwoSegmentPaths").indexOf(firstTwo) >= 0) {
            return true;
        }
        // A search query parameter (`?k=`/`?field-keywords=` Amazon, `?q=`/`?query=`/…).
        var searchParams = productRuleArray("searchQueryParameterNames");
        try {
            var params = new URLSearchParams(location.search || "");
            var iter = params.keys();
            for (var next = iter.next(); !next.done; next = iter.next()) {
                if (searchParams.indexOf((next.value || "").toLowerCase()) >= 0) { return true; }
            }
        } catch (e) {}
        return false;
    }

    function hasJSONLDProductOffer() {
        var scripts = document.querySelectorAll('script[type="application/ld+json"]');
        for (var i = 0; i < scripts.length; i++) {
            var parsed;
            try { parsed = JSON.parse(scripts[i].textContent || ""); } catch (e) { continue; }
            if (findProductNodeWithPrice(parsed)) { return true; }
        }
        return false;
    }

    // Recursively finds a JSON-LD node whose @type is (or includes) Product and
    // that carries an offer price — recursing @graph / arrays / nested objects
    // like the Swift walk.
    function findProductNodeWithPrice(node) {
        if (!node || typeof node !== "object") { return false; }
        if (Array.isArray(node)) {
            for (var i = 0; i < node.length; i++) {
                if (findProductNodeWithPrice(node[i])) { return true; }
            }
            return false;
        }
        if (typeContainsProduct(node["@type"]) && offerPrice(node) !== null) { return true; }
        for (var key in node) {
            if (Object.prototype.hasOwnProperty.call(node, key) && findProductNodeWithPrice(node[key])) {
                return true;
            }
        }
        return false;
    }

    function typeContainsProduct(type) {
        if (typeof type === "string") { return type.toLowerCase() === "product"; }
        if (Array.isArray(type)) {
            for (var i = 0; i < type.length; i++) {
                if (typeof type[i] === "string" && type[i].toLowerCase() === "product") { return true; }
            }
        }
        return false;
    }

    // The price on a Product node's offer — `offers` may be a single object, an
    // array, or an AggregateOffer wrapping `offers`/`lowPrice`; some feeds put
    // `price` directly on the product node.
    function offerPrice(node) {
        var offers = node.offers;
        var candidates = [];
        if (!offers) {
            candidates = [node];
        } else if (Array.isArray(offers)) {
            candidates = offers;
        } else if (typeof offers === "object") {
            if (offers.offers) {
                candidates = Array.isArray(offers.offers) ? offers.offers.slice() : [offers.offers];
            }
            candidates.push(offers);
        }
        for (var i = 0; i < candidates.length; i++) {
            var offer = candidates[i];
            if (!offer || typeof offer !== "object") { continue; }
            var raw = offer.price !== undefined ? offer.price : offer.lowPrice;
            if (raw === undefined && offer.priceSpecification && typeof offer.priceSpecification === "object") {
                raw = offer.priceSpecification.price;
            }
            var amount = parsePriceNumber(raw);
            if (amount !== null && amount >= 0) { return amount; }
        }
        return null;
    }

    function hasMicrodataPrice() {
        var el = document.querySelector('[itemprop="price"]');
        if (!el) { return false; }
        var amount = parsePriceNumber(el.getAttribute("content") || el.textContent || "");
        return amount !== null && amount >= 0;
    }

    // Crude numeric parse (symbols/separators stripped) — only a yes/no product
    // signal here, never a displayed or stored price.
    function parsePriceNumber(raw) {
        if (typeof raw === "number") { return isFinite(raw) ? raw : null; }
        if (typeof raw !== "string") { return null; }
        var digits = raw.replace(/[^0-9.,]/g, "").replace(/,/g, "");
        if (!digits) { return null; }
        var value = parseFloat(digits);
        return isNaN(value) ? null : value;
    }

    function hasAddToCartAffordance() {
        var els = document.querySelectorAll('button, a, [role="button"], input[type="submit"]');
        for (var i = 0; i < els.length; i++) {
            var text = ((els[i].textContent || "") + " " + (els[i].getAttribute("value") || "")).toLowerCase();
            var phrases = productRuleArray("addToCartPhrases");
            for (var phraseIndex = 0; phraseIndex < phrases.length; phraseIndex++) {
                if (text.indexOf(phrases[phraseIndex]) >= 0) { return true; }
            }
        }
        // SPA handlers (`onClick={addToCart}`, `data-testid="addToCart"`) name the
        // action even when the button text is rendered later by JS.
        var html = (document.documentElement.innerHTML || "").toLowerCase();
        var markupNeedles = productRuleArray("addToCartMarkupNeedles");
        for (var i = 0; i < markupNeedles.length; i++) {
            if (html.indexOf(markupNeedles[i]) >= 0) { return true; }
        }
        return false;
    }

    function hasRatingSignal() {
        if (document.querySelector('[itemprop="aggregateRating"], [itemprop="ratingValue"]')) { return true; }
        var html = (document.documentElement.innerHTML || "").toLowerCase();
        var needles = productRuleArray("ratingMarkupNeedles");
        for (var i = 0; i < needles.length; i++) {
            if (html.indexOf(needles[i]) >= 0) { return true; }
        }
        return false;
    }

    // Uses ProductPageRules.productPathPatterns: `_p0208315` (SAP Hybris),
    // `/dp/B09…` (Amazon), `/p/123` (Target/Best Buy), `/products/slug` (Shopify),
    // `/itm/123` (eBay).
    function urlLooksLikeProduct() {
        var path = location.pathname || "";
        var patterns = productRuleArray("productPathPatterns").map(function (pattern) {
            return new RegExp(pattern);
        });
        for (var i = 0; i < patterns.length; i++) {
            if (patterns[i].test(path)) { return true; }
        }
        return false;
    }

    // First non-empty <meta> content matching any of `names` (tried against both
    // `property` and `name` attributes).
    function metaContent(names) {
        for (var i = 0; i < names.length; i++) {
            var el = document.querySelector(
                'meta[property="' + names[i] + '"], meta[name="' + names[i] + '"]');
            var content = el && el.getAttribute("content");
            if (content && content.trim()) { return content.trim(); }
        }
        return "";
    }

    // ── Passive product snapshots + the "Was $X" history pill ──────────────────
    // Extraction is independent of the pill-suggestion mode: a snapshot is
    // local, non-refreshing product data, never a save. Generic pages require
    // structured price data; Amazon has one explicit rendered-buy-box tier,
    // because it publishes no structured Product/Offer at all. Either way the
    // price remains mandatory (a ProductInfo never exists without one).

    var TRACKING_QUERY_PARAM_NAMES = ["srsltid", "gclid", "ref"];
    var TRACKING_QUERY_PARAM_PREFIXES = ["utm_"];

    function stripTrackingParams(url) {
        try {
            var parsed = new URL(url);
            var host = parsed.hostname.toLowerCase();
            var toDelete = [];
            parsed.searchParams.forEach(function (_value, key) {
                var lower = key.toLowerCase();
                if (TRACKING_QUERY_PARAM_NAMES.indexOf(lower) >= 0) { toDelete.push(key); return; }
                for (var i = 0; i < TRACKING_QUERY_PARAM_PREFIXES.length; i++) {
                    if (lower.indexOf(TRACKING_QUERY_PARAM_PREFIXES[i]) === 0) { toDelete.push(key); return; }
                }
                if (lower === "tag" && host.indexOf("amazon.") >= 0) { toDelete.push(key); }
            });
            for (var j = 0; j < toDelete.length; j++) { parsed.searchParams.delete(toDelete[j]); }
            return parsed.toString();
        } catch (e) { return url; }
    }

    function canonicalProductURL() {
        var link = document.querySelector('link[rel="canonical"]');
        var href = link && link.getAttribute("href");
        if (href) {
            try {
                var resolved = new URL(href, location.href);
                if (resolved.hostname === location.hostname) { return stripTrackingParams(resolved.href); }
            } catch (e) {}
        }
        return stripTrackingParams(location.href);
    }

    function stringOrNumberField(obj, key) {
        var value = obj && obj[key];
        if (typeof value === "string" && value.trim()) { return value.trim(); }
        if (typeof value === "number" && isFinite(value)) { return String(value); }
        return null;
    }

    // Same walk as findProductNodeWithPrice, but returns the NODE (so its
    // brand/identifiers/name can be read) instead of a boolean.
    function findProductNode(node) {
        if (!node || typeof node !== "object") { return null; }
        if (Array.isArray(node)) {
            for (var i = 0; i < node.length; i++) {
                var found = findProductNode(node[i]);
                if (found) { return found; }
            }
            return null;
        }
        if (typeContainsProduct(node["@type"]) && offerPrice(node) !== null) { return node; }
        for (var key in node) {
            if (Object.prototype.hasOwnProperty.call(node, key)) {
                var nested = findProductNode(node[key]);
                if (nested) { return nested; }
            }
        }
        return null;
    }

    function jsonLDProductNode() {
        var scripts = document.querySelectorAll('script[type="application/ld+json"]');
        for (var i = 0; i < scripts.length; i++) {
            var parsed;
            try { parsed = JSON.parse(scripts[i].textContent || ""); } catch (e) { continue; }
            var found = findProductNode(parsed);
            if (found) { return found; }
        }
        return null;
    }

    // The offer's currency -- mirrors offerPrice's candidate walk.
    function offerCurrency(node) {
        var offers = node.offers;
        var candidates = [];
        if (!offers) {
            candidates = [node];
        } else if (Array.isArray(offers)) {
            candidates = offers;
        } else if (typeof offers === "object") {
            if (offers.offers) {
                candidates = Array.isArray(offers.offers) ? offers.offers.slice() : [offers.offers];
            }
            candidates.push(offers);
        }
        for (var i = 0; i < candidates.length; i++) {
            var offer = candidates[i];
            if (!offer || typeof offer !== "object") { continue; }
            var currency = offer.priceCurrency;
            if (!currency && offer.priceSpecification && typeof offer.priceSpecification === "object") {
                currency = offer.priceSpecification.priceCurrency;
            }
            if (typeof currency === "string" && currency.trim()) { return currency.trim(); }
        }
        return null;
    }

    function jsonLDIdentifiers(node) {
        var offers = node.offers;
        var offerNode = null;
        if (offers && typeof offers === "object" && !Array.isArray(offers)) {
            offerNode = offers;
        } else if (Array.isArray(offers) && offers.length > 0 && typeof offers[0] === "object") {
            offerNode = offers[0];
        }
        var gtinKeys = ["gtin13", "gtin12", "gtin14", "gtin8", "gtin", "isbn"];
        var gtin = null;
        for (var i = 0; i < gtinKeys.length; i++) {
            gtin = stringOrNumberField(node, gtinKeys[i])
                || (offerNode && stringOrNumberField(offerNode, gtinKeys[i]));
            if (gtin) { break; }
        }
        var mpn = stringOrNumberField(node, "mpn") || (offerNode && stringOrNumberField(offerNode, "mpn"));
        var sku = stringOrNumberField(node, "sku") || (offerNode && stringOrNumberField(offerNode, "sku"));
        var productID = stringOrNumberField(node, "productID")
            || (offerNode && stringOrNumberField(offerNode, "productID"));
        var brand = null;
        if (node.brand) {
            brand = (typeof node.brand === "string") ? node.brand : (node.brand.name || null);
        }
        return { gtin: gtin, mpn: mpn, sku: sku, productID: productID, brand: brand };
    }

    // Meta/microdata price + currency -- same tier as looksLikeProductPage's
    // own checks, but keeps the actual value rather than a yes/no.
    function metaPriceAndCurrency() {
        var amountRaw = metaContent(productRuleArray("productPriceMetaNames"));
        if (parsePriceNumber(amountRaw) === null) { return null; }
        var currency = metaContent(["product:price:currency", "og:price:currency", "product:currency"]);
        return { amount: amountRaw, currency: currency || null };
    }

    function microdataPriceAndCurrency() {
        var el = document.querySelector('[itemprop="price"]');
        if (!el) { return null; }
        var raw = el.getAttribute("content") || el.textContent || "";
        if (parsePriceNumber(raw) === null) { return null; }
        var currencyEl = document.querySelector('[itemprop="priceCurrency"]');
        var currency = currencyEl && (currencyEl.getAttribute("content") || currencyEl.textContent || "");
        return { amount: raw, currency: (currency || "").trim() || null };
    }

    function microdataIdentifiers() {
        var props = ["gtin13", "gtin12", "gtin14", "gtin8", "gtin", "sku", "mpn", "productID"];
        var result = {};
        for (var i = 0; i < props.length; i++) {
            var el = document.querySelector('[itemprop="' + props[i] + '"]');
            var value = el && (el.getAttribute("content") || el.textContent || "").trim();
            if (value) {
                var key = (props[i].indexOf("gtin") === 0 || props[i] === "isbn") ? "gtin" : props[i];
                if (!result[key]) { result[key] = value; }
            }
        }
        var brandEl = document.querySelector('[itemprop="brand"]');
        var brand = brandEl && (brandEl.getAttribute("content") || brandEl.textContent || "").trim();
        if (brand) { result.brand = brand; }
        return result;
    }

    // Amazon ASIN / eBay item / Walmart / Target retailer item ids, read
    // straight out of the URL path.
    function retailerItemIDFromURL() {
        var path = location.pathname || "";
        var match;
        if ((match = path.match(/\/(?:dp|gp\/product)\/([A-Z0-9]{6,})/i))) { return match[1]; }
        if ((match = path.match(/\/itm\/(\d{4,})/))) { return match[1]; }
        if ((match = path.match(/\/ip\/[^/]*\/(\d{4,})/))) { return match[1]; }
        if ((match = path.match(/-\/A-(\d+)/))) { return match[1]; }
        return null;
    }

    function isAmazonProductURL() {
        var host = (location.hostname || "").toLowerCase().replace(/\.$/, "");
        return /(^|\.)amazon\.[a-z.]{2,6}$/.test(host)
            && /\/(?:dp|gp\/product)\/[A-Z0-9]{10}(?:[/?]|$)/i.test(location.pathname || "");
    }

    var AMAZON_CURRENCIES = {
        "amazon.com": "USD", "amazon.ca": "CAD", "amazon.com.mx": "MXN",
        "amazon.com.br": "BRL", "amazon.co.uk": "GBP", "amazon.de": "EUR",
        "amazon.fr": "EUR", "amazon.it": "EUR", "amazon.es": "EUR",
        "amazon.nl": "EUR", "amazon.se": "SEK", "amazon.pl": "PLN",
        "amazon.com.tr": "TRY", "amazon.com.be": "EUR", "amazon.ie": "EUR",
        "amazon.co.jp": "JPY", "amazon.in": "INR", "amazon.com.au": "AUD",
        "amazon.sg": "SGD", "amazon.ae": "AED", "amazon.sa": "SAR",
        "amazon.eg": "EGP", "amazon.co.za": "ZAR"
    };

    function amazonCurrency() {
        var host = (location.hostname || "").toLowerCase().replace(/\.$/, "");
        var domains = Object.keys(AMAZON_CURRENCIES);
        for (var i = 0; i < domains.length; i++) {
            if (host === domains[i] || host.endsWith("." + domains[i])) {
                return AMAZON_CURRENCIES[domains[i]];
            }
        }
        return null;
    }

    function amazonDetailValue(labels) {
        var containers = [
            "#productOverview_feature_div", "#prodDetTable", "#richProductInformation",
            "#productDetails_techSpec_section_1", "#productDetails_techSpec_section_2",
            "#productDetails_detailBullets_sections1", "#productDetails_detailBullets_sections2",
            "#detailBullets_feature_div", "#detailBulletsWrapper_feature_div"
        ];
        var rowSelectors = [];
        for (var containerIndex = 0; containerIndex < containers.length; containerIndex++) {
            rowSelectors.push(containers[containerIndex] + " tr");
            rowSelectors.push(containers[containerIndex] + " li");
            rowSelectors.push(containers[containerIndex] + " .a-row");
        }
        var rows = document.querySelectorAll(rowSelectors.join(","));
        for (var i = 0; i < rows.length; i++) {
            var text = (rows[i].textContent || "").replace(/[\u200e\u200f\u202a-\u202e]/g, " ")
                .replace(/\s+/g, " ").trim();
            for (var j = 0; j < labels.length; j++) {
                var label = labels[j];
                var position = text.toLowerCase().indexOf(label.toLowerCase());
                if (position < 0 || position > 3) { continue; }
                var cells = rows[i].querySelectorAll("th,td,.a-span9,.po-break-word");
                var value = cells.length > 1 ? (cells[cells.length - 1].textContent || "")
                    : text.slice(position + label.length).replace(/^\s*[:\-]\s*/, "");
                value = value.replace(/[\u200e\u200f\u202a-\u202e]/g, " ")
                    .replace(/\s+/g, " ").trim();
                if (value && value.toLowerCase() !== label.toLowerCase()) { return value; }
            }
        }
        return null;
    }

    function amazonISBN13FromISBN10(raw) {
        var isbn = (raw || "").replace(/[^0-9X]/gi, "").toUpperCase();
        if (!/^\d{9}[\dX]$/.test(isbn)) { return null; }
        var sum10 = 0;
        for (var i = 0; i < 10; i++) {
            var digit = isbn[i] === "X" ? 10 : parseInt(isbn[i], 10);
            sum10 += (10 - i) * digit;
        }
        if (sum10 % 11 !== 0) { return null; }
        var base = "978" + isbn.slice(0, 9), sum13 = 0;
        for (var j = 0; j < 12; j++) {
            sum13 += parseInt(base[j], 10) * (j % 2 === 0 ? 1 : 3);
        }
        return base + String((10 - (sum13 % 10)) % 10);
    }

    function amazonIdentifiers() {
        var asin = retailerItemIDFromURL();
        var isbn13 = amazonDetailValue(["ISBN-13", "ISBN13"]);
        var gtin = isbn13 && isbn13.replace(/\D/g, "");
        if (!gtin || gtin.length !== 13) {
            var barcode = amazonDetailValue([
                "UPC", "EAN", "GTIN", "Global Trade Identification Number"]);
            var match = barcode && barcode.replace(/\D/g, "").match(/\d{12,14}/);
            gtin = match ? match[0] : null;
        }
        if (!gtin) {
            gtin = amazonISBN13FromISBN10(amazonDetailValue(["ISBN-10", "ISBN10"]));
        }
        var mpn = amazonDetailValue([
            "Item model number", "Part Number", "Model Number", "Manufacturer Part Number"]);
        if (mpn && (!/[0-9]/.test(mpn) || mpn.length > 80)) { mpn = null; }
        var brand = amazonDetailValue(["Brand", "Manufacturer"]);
        if (!brand) {
            var brandNode = document.querySelector(".po-brand .po-break-word, #bylineInfo");
            brand = brandNode && (brandNode.textContent || "").replace(/^\s*Visit the\s+/i, "")
                .replace(/\s+Store\s*$/i, "").trim();
        }
        return { gtin: gtin, mpn: mpn, sku: asin, productID: asin, brand: brand || null };
    }

    function amazonPriceAndCurrency() {
        var selectors = [
            ".apex-pricetopay-value .a-offscreen", ".priceToPay .a-offscreen",
            "#corePriceDisplay_desktop_feature_div .a-price .a-offscreen",
            "#corePrice_feature_div .a-price .a-offscreen", "#price_inside_buybox",
            "#priceblock_ourprice", "#priceblock_dealprice"
        ];
        for (var i = 0; i < selectors.length; i++) {
            var node = document.querySelector(selectors[i]);
            var raw = node && ((node.getAttribute("content") || node.textContent || "").trim());
            var amount = parseLocalizedPriceNumber(raw);
            if (amount !== null && amount > 0) {
                var declared = raw.match(/\b[A-Z]{3}\b/);
                return { amount: String(amount), currency: declared ? declared[0] : amazonCurrency() };
            }
        }
        var box = document.querySelector(
            ".apex-pricetopay-value, .priceToPay, #corePriceDisplay_desktop_feature_div");
        if (box) {
            var whole = box.querySelector(".a-price-whole");
            var fraction = box.querySelector(".a-price-fraction");
            if (whole) {
                var composed = (whole.textContent || "").replace(/\D/g, "")
                    + "." + ((fraction && fraction.textContent || "00").replace(/\D/g, "") || "00");
                var composedAmount = parsePriceNumber(composed);
                if (composedAmount !== null && composedAmount > 0) {
                    return { amount: String(composedAmount), currency: amazonCurrency() };
                }
            }
        }
        return null;
    }

    // Amazon localizes its visible price independently of the page language:
    // 1,299.00 and 1.299,00 are the same amount. Generic structured data uses
    // a machine decimal; this parser is intentionally scoped to Amazon's UI.
    function parseLocalizedPriceNumber(raw) {
        if (typeof raw !== "string") { return null; }
        var digits = raw.replace(/[^0-9.,]/g, "");
        if (!digits) { return null; }
        var comma = digits.lastIndexOf(","), dot = digits.lastIndexOf(".");
        if (comma >= 0 && dot >= 0) {
            digits = comma > dot
                ? digits.replace(/\./g, "").replace(/,/g, ".")
                : digits.replace(/,/g, "");
        } else {
            var separator = comma >= 0 ? "," : (dot >= 0 ? "." : "");
            if (separator) {
                var parts = digits.split(separator);
                var decimalTail = parts.length === 2 && parts[1].length > 0 && parts[1].length <= 2;
                digits = decimalTail ? parts[0] + "." + parts[1] : parts.join("");
            }
        }
        var value = parseFloat(digits);
        return isNaN(value) ? null : value;
    }

    function amazonPrimaryImageURL() {
        var image = document.querySelector(
            "#landingImage, #main-image, #imgBlkFront, #ebooksImgBlkFront, "
            + '[data-a-image-name="mainImage"], [data-fling-refmarker="detail_main_image_block"]');
        if (!image) { return ""; }
        var direct = image.getAttribute("data-old-hires") || image.getAttribute("data-a-hires")
            || image.getAttribute("data-midres-replacement");
        if (direct && /^https?:\/\//i.test(direct)) { return direct; }
        var dynamic = image.getAttribute("data-a-dynamic-image");
        if (dynamic) {
            try {
                var sizes = JSON.parse(dynamic), best = "", bestArea = -1;
                Object.keys(sizes).forEach(function (url) {
                    var size = sizes[url] || [], area = (size[0] || 0) * (size[1] || 0);
                    if (area > bestArea) { best = url; bestArea = area; }
                });
                if (/^https?:\/\//i.test(best)) { return best; }
            } catch (e) {}
        }
        var src = image.currentSrc || image.getAttribute("src") || image.getAttribute("data-src") || "";
        return /^https?:\/\//i.test(src) ? src : "";
    }

    function productSnapshotName() {
        if (isAmazonProductURL()) {
            var amazonTitle = document.querySelector("#productTitle");
            var titleText = amazonTitle && (amazonTitle.textContent || "").replace(/\s+/g, " ").trim();
            if (titleText) { return titleText; }
        }
        var node = jsonLDProductNode();
        if (node && typeof node.name === "string" && node.name.trim()) { return node.name.trim(); }
        var microdataEl = document.querySelector('[itemprop="name"]');
        var microdataName = microdataEl
            && (microdataEl.getAttribute("content") || microdataEl.textContent || "").trim();
        if (microdataName) { return microdataName; }
        var og = metaContent(["og:title"]);
        if (og) { return og; }
        return (document.title || "").trim();
    }

    // The passive product snapshot this page offers, or null with no
    // trustworthy price (structured generically; rendered buy box on Amazon).
    function extractProductSnapshot() {
        var name = productSnapshotName();
        if (!name) { return null; }

        var node = jsonLDProductNode();
        var amazonPage = isAmazonProductURL();
        var amount = null, currency = null, identifiers = {};
        var offerAmount = node ? offerPrice(node) : null;
        if (node && offerAmount !== null) {
            amount = String(offerAmount);
            currency = offerCurrency(node);
            identifiers = jsonLDIdentifiers(node);
        } else if (amazonPage) {
            var amazonPrice = amazonPriceAndCurrency();
            if (!amazonPrice || !amazonPrice.currency) { return null; }
            amount = amazonPrice.amount;
            currency = amazonPrice.currency;
            identifiers = amazonIdentifiers();
        } else if (node) {
            return null;
        } else {
            var found = metaPriceAndCurrency() || microdataPriceAndCurrency();
            if (!found) { return null; }
            amount = found.amount;
            currency = found.currency;
            identifiers = microdataIdentifiers();
        }
        if (!currency) { return null; }

        // Even an Amazon variant that happens to expose JSON-LD still gets the
        // ASIN and plain-table identifiers. This guarantees one keyed identity
        // for every recognized Amazon product URL.
        if (amazonPage) {
            var amazonFields = amazonIdentifiers();
            identifiers.gtin = identifiers.gtin || amazonFields.gtin;
            identifiers.mpn = identifiers.mpn || amazonFields.mpn;
            identifiers.sku = identifiers.sku || amazonFields.sku;
            identifiers.productID = identifiers.productID || amazonFields.productID;
            identifiers.brand = identifiers.brand || amazonFields.brand;
        }

        var retailerItemID = metaContent(["product:retailer_item_id"]) || retailerItemIDFromURL();
        var imageURL = amazonPage ? amazonPrimaryImageURL() : "";
        if (!imageURL) {
            imageURL = metaContent(["og:image", "og:image:secure_url", "twitter:image", "product:image"]);
        }
        return {
            name: name,
            price: amount,
            currency: currency,
            url: canonicalProductURL(),
            gtin: identifiers.gtin || null,
            mpn: identifiers.mpn || null,
            sku: identifiers.sku || null,
            productID: identifiers.productID || null,
            retailerItemID: retailerItemID || null,
            brand: identifiers.brand || metaContent(["product:brand", "og:brand"]) || null,
            imageURL: imageURL || null
        };
    }

    // A compact, structured hand-off document for a product pill tap. Amazon
    // pages routinely exceed the generic 1.5 MB DOM-message ceiling, and a
    // refetch outside Safari is commonly bot-walled. This carries exactly the
    // metadata already extracted from the rendered page instead.
    function productSnapshotHTML(snapshot) {
        if (!snapshot) { return ""; }
        var product = {
            "@context": "https://schema.org", "@type": "Product", name: snapshot.name,
            image: snapshot.imageURL || undefined, brand: snapshot.brand || undefined,
            gtin: snapshot.gtin || undefined, mpn: snapshot.mpn || undefined,
            sku: snapshot.sku || snapshot.retailerItemID || undefined,
            productID: snapshot.productID || snapshot.retailerItemID || undefined,
            offers: { "@type": "Offer", price: snapshot.price, priceCurrency: snapshot.currency }
        };
        return "<!doctype html><html><head><title>" + String(snapshot.name).replace(/[<>&]/g, " ")
            + "</title><script type=\"application/ld+json\">"
            + JSON.stringify(product).replace(/</g, "\\u003c")
            + "</script></head><body><h1>" + String(snapshot.name).replace(/[<>&]/g, " ")
            + "</h1></body></html>";
    }

    // For the WKWebView harness -- see ProductSnapshotJSFixtureParityTests.
    window.__lunaExtractProductSnapshot = extractProductSnapshot;

    // The native round trip that records a page's passive snapshot (and
    // answers the history-pill query), behind a swappable reference -- the
    // WKWebView test harness has no extension host at all.
    var productSnapshotRequest = function (snapshot) {
        if (typeof browser === "undefined") { return Promise.resolve(null); }
        return browser.runtime.sendMessage({ type: "productSnapshot", snapshot: snapshot });
    };
    window.__lunaSetProductSnapshotRequest = function (fn) { productSnapshotRequest = fn; };

    // The price EXACTLY as the native side reported it, in its own currency --
    // never a hardcoded symbol. `Intl` throws on an unrecognised currency code,
    // and formats NaN as "$NaN", so both fall back to the plain pair.
    function formatHistoryPrice(amount, currency) {
        var value = parseFloat(amount);
        if (!isFinite(value)) { return amount + " " + currency; }
        try {
            return new Intl.NumberFormat(undefined, { style: "currency", currency: currency })
                .format(value);
        } catch (e) { return amount + " " + currency; }
    }

    function formatHistoryDate(day) {
        try {
            var parts = (day || "").split("-").map(function (p) { return parseInt(p, 10); });
            var date = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
            return date.toLocaleDateString(undefined, { day: "numeric", month: "numeric", year: "2-digit" });
        } catch (e) { return day || ""; }
    }

    // The history pill is informational only -- pointer-events:none, so it
    // never swallows a tap the underlying page would otherwise get.
    function injectHistoryPill(historyResp, stacked) {
        if (lunaControlsHidden) { return; }
        if (document.getElementById("queue-history-pill")) { return; }
        var label = localizedMessage("wasPriceOnDate")
            .replace("{price}", formatHistoryPrice(historyResp.amount, historyResp.currency))
            .replace("{date}", formatHistoryDate(historyResp.day));
        var pill = document.createElement("div");
        pill.id = "queue-history-pill";
        pill.setAttribute("data-luna-pill-stack-level", stacked ? "1" : "0");
        pill.appendChild(document.createTextNode(label));
        applyStyle(pill, {
            position: "fixed", right: "16px",
            bottom: stacked
                ? "calc(70px + env(safe-area-inset-bottom))"
                : "calc(20px + env(safe-area-inset-bottom))",
            zIndex: "2147483647", background: chipBackground(KIND_TINTS.product),
            color: "#ffffff",
            font: "500 13px/1 -apple-system, system-ui, sans-serif",
            boxSizing: "border-box", display: "inline-flex",
            alignItems: "center", justifyContent: "center", whiteSpace: "nowrap",
            width: "max-content",
            border: "none", borderRadius: "999px", padding: "8px 14px",
            margin: "0", boxShadow: "0 4px 14px rgba(0,0,0,0.25)",
            // This is informational on a tap, but it must receive a long press
            // so a history-only page can still move the shared pill group.
            pointerEvents: "auto", cursor: "grab",
            webkitTapHighlightColor: "transparent", touchAction: "manipulation"
        });
        (document.body || document.documentElement).appendChild(pill);
        updateLunaPillPositioning();
    }

    // Renders whatever the productSnapshot round trip earned: the history
    // pill (stacked above Track when both show; alone when the page is
    // already tracked) and/or the Track pill (skipped once tracked).
    function renderProductPills(context, historyResp, snapshot) {
        if (lunaControlsHidden) { return; }
        var hasHistory = !!(historyResp && historyResp.hasHistory);
        var isTracked = !!(historyResp && historyResp.isTracked);
        if (hasHistory) { injectHistoryPill(historyResp, !isTracked); }
        if (!isTracked) {
            var trackTarget = trackTargetFor(context, snapshot);
            if (trackTarget) { injectLunaButton(trackTarget); }
        }
    }

    // For the WKWebView harness -- drives the render decision directly from a
    // stubbed `productSnapshot` reply, the same shape background.js hands
    // back from the native round trip. See ProductHistoryPillRenderTests.
    window.__lunaRenderProductPills = renderProductPills;

    // ── The alternative-seller pill ─────────────────────────────────────────────
    // "Is this cheaper somewhere else, right now?" -- answered natively by
    // ComparableSellerFinder (stored prices first, then a constrained live
    // fan-out). It occupies the SAME slot the history pill would, because both
    // say something about this product's price and only one of them can be the
    // more useful thing to say: a better price available NOW beats a lower one
    // from the past. The pill never just disappears: a completed search that
    // found nothing reads "No better price found", and a lookup that itself
    // failed (native side dead, round trip rejected, backstop) reads "Unable
    // to find better prices" -- both keep the slot, so the history pill is not
    // rendered behind them.
    var SELLER_PILL_ID = "queue-seller-pill";
    // Longer than the finder's own 18s budget, so a native side that answers
    // late still wins over this backstop and only a DEAD one trips it.
    var COMPARABLE_TIMEOUT = 25000;
    // One-shot: a page gets ONE lookup. Set before any DOM work, for the same
    // reason the setup celebration's flag is (see presentSetupCelebration).
    var sellerLookupStarted = false;

    // The native round trip, behind a swappable reference -- the WKWebView test
    // harness has no extension host at all (`browser` is undefined).
    var comparableSellersRequest = function (snapshot) {
        if (typeof browser === "undefined") { return Promise.resolve({ found: false }); }
        return browser.runtime.sendMessage({ type: "comparableSellers", snapshot: snapshot });
    };
    window.__lunaSetComparableSellersRequest = function (fn) { comparableSellersRequest = fn; };

    // Resolves to the reply, or -- when the native side never answers, rejects,
    // or throws -- to a FAILED marker: a promise that never settles would leave
    // the spinner pill up forever, and a whole-lookup failure must stay
    // distinguishable from a lookup that completed and found nothing (the pill
    // words the two differently).
    function requestComparableSellers(snapshot) {
        var FAILED = { found: false, failed: true };
        return new Promise(function (resolve) {
            var settled = false;
            var finish = function (result) {
                if (settled) { return; }
                settled = true;
                if (result && result.found && result.url) { resolve(result); return; }
                resolve(result && result.failed ? FAILED : null);
            };
            setTimeout(function () { finish(FAILED); }, COMPARABLE_TIMEOUT);
            try {
                comparableSellersRequest(snapshot).then(finish, function () { finish(FAILED); });
            } catch (e) {
                finish(FAILED);
            }
        });
    }

    function sellerPillStyle(stacked, tappable) {
        return {
            position: "fixed", right: "16px",
            bottom: stacked
                ? "calc(70px + env(safe-area-inset-bottom))"
                : "calc(20px + env(safe-area-inset-bottom))",
            zIndex: "2147483647", background: chipBackground(KIND_TINTS.product),
            color: "#ffffff",
            font: "500 13px/1 -apple-system, system-ui, sans-serif",
            boxSizing: "border-box", display: "inline-flex",
            alignItems: "center", justifyContent: "center", whiteSpace: "nowrap",
            width: "max-content",
            border: "none", borderRadius: "999px", padding: "8px 14px",
            margin: "0", boxShadow: "0 4px 14px rgba(0,0,0,0.25)",
            // An informational seller result is still a drag handle. A normal
            // tap remains a no-op; a press-and-hold moves every visible pill.
            pointerEvents: "auto",
            cursor: tappable ? "pointer" : "grab",
            webkitTapHighlightColor: "transparent", touchAction: "manipulation"
        };
    }

    // The waiting state: the same pill shape as the answer will be, with a
    // pulsing dot, so the answer replaces it in place rather than making the
    // page's bottom-right corner jump.
    function injectSellerSpinnerPill(stacked) {
        if (lunaControlsHidden) { return; }
        if (document.getElementById(SELLER_PILL_ID)) { return; }
        var pill = document.createElement("div");
        pill.id = SELLER_PILL_ID;
        pill.setAttribute("data-luna-state", "loading");
        pill.setAttribute("data-luna-pill-stack-level", stacked ? "1" : "0");

        var dot = document.createElement("span");
        applyStyle(dot, {
            display: "inline-block", width: "6px", height: "6px", borderRadius: "999px",
            background: "#ffffff", marginRight: "8px", opacity: "0.6"
        });
        // Web Animations rather than a @keyframes stylesheet: no style element
        // to inject into someone else's page, and a browser without it simply
        // shows a static dot.
        if (typeof dot.animate === "function") {
            dot.animate(
                [{ opacity: 0.3 }, { opacity: 1 }, { opacity: 0.3 }],
                { duration: 1200, iterations: Infinity });
        }
        pill.appendChild(dot);
        pill.appendChild(document.createTextNode(localizedMessage("findingSellers")));
        applyStyle(pill, sellerPillStyle(stacked, false));
        (document.body || document.documentElement).appendChild(pill);
        updateLunaPillPositioning();
    }

    // The answer: tappable, and it navigates to the seller's own page. The URL
    // rides a data attribute so the handler reads what was rendered rather than
    // a captured variable -- the pill is the one source of truth for where a
    // tap goes.
    // The seller's name as the native side gave it. It is the directory's own
    // display name, or the registrable domain -- but an empty one would render
    // as "$59.00 at " with nothing after it, so the URL's host stands in.
    function sellerPillName(sellerResp) {
        var name = (sellerResp.sellerName || "").trim();
        if (name) { return name; }
        try { return new URL(sellerResp.url).hostname.replace(/^www\./, ""); }
        catch (e) { return ""; }
    }

    function fillSellerPill(pill, sellerResp, stacked) {
        var label = localizedMessage("priceAtSeller")
            .replace("{price}", formatHistoryPrice(sellerResp.price, sellerResp.currency))
            .replace("{seller}", sellerPillName(sellerResp));
        while (pill.firstChild) { pill.removeChild(pill.firstChild); }
        pill.setAttribute("data-luna-state", "found");
        pill.setAttribute("data-luna-pill-stack-level", stacked ? "1" : "0");
        pill.setAttribute("data-luna-seller-url", sellerResp.url);
        pill.setAttribute("role", "button");
        pill.appendChild(document.createTextNode(label));
        applyStyle(pill, sellerPillStyle(stacked, true));
        updateLunaPillPositioning();
        pill.addEventListener("click", function () {
            var destination = pill.getAttribute("data-luna-seller-url");
            if (destination) { window.location.href = destination; }
        });
    }

    // Puts the page into the waiting state: the spinner pill, plus the Track
    // pill it stacks above (which is not waiting on anything and should not be
    // held back by this lookup). Returns whether the lookup may proceed.
    function beginSellerLookup(context, historyResp, snapshot) {
        if (sellerLookupStarted) { return false; }
        if (!(context && context.supportsProducts)) { return false; }
        sellerLookupStarted = true;
        var isTracked = !!(historyResp && historyResp.isTracked);
        injectSellerSpinnerPill(!isTracked);
        if (!isTracked) {
            var trackTarget = trackTargetFor(context, snapshot);
            if (trackTarget) { injectLunaButton(trackTarget); }
        }
        return true;
    }

    // The terminal states share the spinner's shape and slot, so the answer
    // replaces it in place: found fills a tappable pill; a completed search
    // that found nothing says so ("No better price found"); a lookup that
    // FAILED outright -- the native side rejected, died, or hit the backstop --
    // says that instead ("Unable to find better prices"). Both non-found
    // states are informational (pointer-events: none) and keep the slot, so
    // the history pill is not rendered behind them; the Track pill was never
    // waiting on this lookup and is already on the page.
    function fillSellerPillTerminalState(pill, state, messageKey, stacked) {
        while (pill.firstChild) { pill.removeChild(pill.firstChild); }
        pill.setAttribute("data-luna-state", state);
        pill.setAttribute("data-luna-pill-stack-level", stacked ? "1" : "0");
        pill.appendChild(document.createTextNode(localizedMessage(messageKey)));
        applyStyle(pill, sellerPillStyle(stacked, false));
        updateLunaPillPositioning();
    }

    function finishSellerLookup(context, historyResp, sellerResp, snapshot) {
        var pill = document.getElementById(SELLER_PILL_ID);
        var isTracked = !!(historyResp && historyResp.isTracked);
        if (!pill) { renderProductPills(context, historyResp, snapshot); return; }
        if (sellerResp && sellerResp.found && sellerResp.url) {
            fillSellerPill(pill, sellerResp, !isTracked);
            return;
        }
        if (sellerResp && sellerResp.failed) {
            fillSellerPillTerminalState(pill, "failed", "sellerLookupFailed", !isTracked);
        } else {
            fillSellerPillTerminalState(pill, "empty", "noBetterPrice", !isTracked);
        }
    }

    // For the WKWebView harness: the two halves of the lookup, observable
    // between them. See ProductHistoryPillRenderTests.
    window.__lunaBeginSellerLookup = beginSellerLookup;
    window.__lunaFinishSellerLookup = finishSellerLookup;
    window.__lunaRequestComparableSellers = requestComparableSellers;
    window.__lunaSellerPillID = SELLER_PILL_ID;

    // Extracts once, sends ONE `productSnapshot` message (recorded passively
    // AND answered against tracked/snapshot history in the same round trip --
    // see SharedProductMatching.historyAnswer), then asks for
    // alternative sellers before rendering. Falls back to the plain Track pill
    // when there's no browser host, no extraction, or the round trip fails.
    function handleProductPage(context) {
        var snapshot = extractProductSnapshot();
        var trackTarget = trackTargetFor(context, snapshot);
        if (!(context && context.supportsProducts) || typeof browser === "undefined") {
            if (trackTarget) { injectLunaButton(trackTarget); }
            return;
        }
        if (!snapshot) {
            if (trackTarget) { injectLunaButton(trackTarget); }
            return;
        }
        productSnapshotRequest(snapshot)
            .then(function (resp) {
                if (!beginSellerLookup(context, resp, snapshot)) {
                    renderProductPills(context, resp, snapshot);
                    return;
                }
                requestComparableSellers(snapshot).then(function (sellerResp) {
                    finishSellerLookup(context, resp, sellerResp, snapshot);
                });
            })
            .catch(function () { renderProductPills(context, null, snapshot); });
    }

    // ── The one-shot setup confirmation ─────────────────────────────────────────
    // The app's onboarding stamps the moment it sent the user to Safari; the native
    // handler stamps this extension's own first run and answers `celebrateSetup`
    // when both are within 24h and it has never confirmed before (the decision
    // lives in Swift — see LunaSetupStatusStore.shouldCelebrateSafariSetup). Here we only
    // render it, tell the native side it was seen, and hand the page back after
    // twenty seconds so it can read as a genuine completion state before a
    // pill can still appear if this page earns one. A document refresh tears
    // it down immediately rather than making it survive navigation.
    var SETUP_CELEBRATION_ID = "luna-setup-celebration";
    var SETUP_CELEBRATION_DURATION = 20000;

    function presentSetupCelebration(context, onDismiss) {
        if (document.getElementById(SETUP_CELEBRATION_ID)) { return; }
        var scheme = (context && context.scheme) || "";
        var appName = (context && context.appName) || "Luna";

        // Recorded HERE — committed to showing it, before a single node is built —
        // and deliberately not after the overlay lands. What follows is arbitrary DOM
        // work against an arbitrary page, and a one-shot whose flag is written last
        // is not one-shot at all when that work fails: the `$APP$` crash below cost
        // every page on the device, not one, precisely because the process died two
        // statements before this message was sent. The confirmation is worth one
        // page's chance; it is not worth an unbounded retry on all of them.
        if (typeof browser !== "undefined") {
            browser.runtime.sendMessage({ type: "setupCelebrationShown" }).catch(function () {});
        }

        // App chrome, not a save — so this one is coloured by the SURFACE this
        // extension belongs to rather than by any page kind.
        var tint = surfaceTint(context);

        var overlay = document.createElement("div");
        overlay.id = SETUP_CELEBRATION_ID;
        applyStyle(overlay, {
            position: "fixed", top: "0", left: "0", right: "0", bottom: "0",
            zIndex: "2147483647",
            // Semi-transparent so the page the extension just proved it can reach
            // stays visible behind the confirmation, tinted with the app's own
            // colour taken most of the way down toward the night sky — the tint
            // has to read as a wash over someone else's page, and three of the
            // four identity colours are far too bright to be one undimmed.
            background: tintRGBA(tintMixed(tint, "#0b0b10", 0.28), 0.85),
            webkitBackdropFilter: "blur(6px)", backdropFilter: "blur(6px)",
            boxSizing: "border-box", display: "flex", flexDirection: "column",
            alignItems: "center", justifyContent: "center", margin: "0",
            padding: "24px", overscrollBehavior: "contain"
        });

        // A third of the window, with the headline centred inside it — the button
        // sits directly below, and the pair is centred in the window as a whole.
        var headline = document.createElement("div");
        headline.appendChild(document.createTextNode(localizedMessage("setupCompleteTitle")));
        applyStyle(headline, {
            // A third of the WINDOW, not of the overlay's padded content box.
            flex: "0 0 33.3333vh", height: "33.3333vh", boxSizing: "border-box",
            display: "flex", alignItems: "center", justifyContent: "center",
            width: "100%", maxWidth: "20em", textAlign: "center",
            // `pre-line` renders the deliberate line break in the localized string.
            whiteSpace: "pre-line", color: "#ffffff",
            font: "700 clamp(28px, 8vw, 44px)/1.24 -apple-system, system-ui, sans-serif",
            // The page behind is arbitrary — dense black-on-white body text reads
            // straight through a semi-transparent scrim, so the headline carries
            // its own separation rather than relying on the tint alone.
            textShadow: "0 2px 18px rgba(0,0,0,0.55)",
            margin: "0", padding: "0"
        });
        // `dvh` follows Safari's collapsing toolbars where `vh` doesn't; assigning
        // an unsupported unit is a no-op, which leaves the `vh` values in place.
        headline.style.flexBasis = "33.3333dvh";
        headline.style.height = "33.3333dvh";
        overlay.appendChild(headline);

        var dismissed = false;
        var timer = null;
        var dismiss = function (runOnDismiss) {
            if (dismissed) { return; }
            dismissed = true;
            if (timer !== null) { clearTimeout(timer); timer = null; }
            if (overlay.parentNode) { overlay.parentNode.removeChild(overlay); }
            if (runOnDismiss && typeof onDismiss === "function") { onDismiss(); }
        };

        // No scheme means no app to return to (the handler always supplies one; a
        // failed native round trip does not) — the confirmation still stands, it
        // just carries no dead button.
        if (scheme) {
            var button = document.createElement("div");
            button.setAttribute("role", "button");
            button.appendChild(document.createTextNode(
                localizedMessage("returnToApp").replace("{app}", appName)));
            applyStyle(button, {
                boxSizing: "border-box", display: "inline-flex",
                alignItems: "center", justifyContent: "center", textAlign: "center",
                // The one filled control on a tinted wash, so it inverts: the
                // app's colour as the WORD on white, rather than a second wash.
                // Taken to its ink-dark mix when the raw tint would be too pale
                // to read on white (the Reader's periwinkle, the Tracker's green).
                background: "#ffffff", color: readableOnWhite(tint),
                font: "600 17px/1 -apple-system, system-ui, sans-serif",
                border: "none", borderRadius: "999px",
                padding: "16px 28px", minHeight: "44px", maxWidth: "100%",
                margin: "0", boxShadow: "0 8px 24px rgba(0,0,0,0.35)",
                cursor: "pointer", webkitTapHighlightColor: "transparent",
                touchAction: "manipulation", webkitAppearance: "none",
                appearance: "none"
            });
            button.addEventListener("click", function () {
                button.textContent = localizedMessage("openingLuna");
                button.style.opacity = "0.7";
                button.style.pointerEvents = "none";
                // Bare scheme, no payload: this reopens the app on whatever it was
                // showing, it does not hand it this page. Leaving the overlay up —
                // we're navigating away, and no pill belongs on a page being left.
                dismissed = true;
                if (timer !== null) { clearTimeout(timer); timer = null; }
                window.location.href = scheme + "://";
            });
            overlay.appendChild(button);
        }

        (document.body || document.documentElement).appendChild(overlay);
        // Refreshing replaces the document anyway, but explicitly dismissing
        // keeps the in-memory state honest during Safari's page-cache and
        // navigation transitions. Do not run the pill callback while leaving.
        window.addEventListener("pagehide", function () { dismiss(false); }, { once: true });
        timer = setTimeout(function () { dismiss(true); }, SETUP_CELEBRATION_DURATION);
    }

    // For the WKWebView harnesses, which have no extension host — see
    // SafariSetupCelebrationTests.
    window.__lunaPresentSetupCelebration = presentSetupCelebration;
    window.__lunaSetupCelebrationID = SETUP_CELEBRATION_ID;
    window.__lunaSetupCelebrationDuration = SETUP_CELEBRATION_DURATION;

    var PILL_ID = "queue-read-button";
    var PILL_POSITION_STORAGE_KEY = "lunaPillPosition";
    var PILL_EDGE_PADDING = 16;
    var PILL_STACK_GAP = 10;
    var PILL_LONG_PRESS_MILLISECONDS = 350;
    var PILL_DRAG_SLOP = 10;
    var LUNA_PILL_IDS = [PILL_ID, "queue-history-pill", SELLER_PILL_ID];
    // A ratio rather than a raw y coordinate preserves the user's intended
    // height across pages, orientation changes, and the one- versus two-pill
    // layouts. `1` is the familiar lower edge used before pills became movable.
    var lunaPillPosition = { side: "right", verticalFraction: 1 };
    var lunaPillDrag = null;
    window.__lunaPillID = PILL_ID;
    window.__lunaPillPositionStorageKey = PILL_POSITION_STORAGE_KEY;

    function renderedLunaPills() {
        var pills = [];
        for (var i = 0; i < LUNA_PILL_IDS.length; i++) {
            var pill = document.getElementById(LUNA_PILL_IDS[i]);
            if (pill) { pills.push(pill); }
        }
        return pills;
    }

    function validLunaPillPosition(value) {
        if (!value || (value.side !== "left" && value.side !== "right")) { return null; }
        var fraction = Number(value.verticalFraction);
        if (!isFinite(fraction)) { return null; }
        return { side: value.side, verticalFraction: Math.max(0, Math.min(1, fraction)) };
    }

    // An inert element at the fixed origin exposes the safe-area insets and
    // lets us translate client coordinates back to CSS positioning coordinates.
    function lunaPillViewportProbe() {
        var probe = document.getElementById("luna-pill-safe-area-probe");
        if (!probe) {
            probe = document.createElement("div");
            probe.id = "luna-pill-safe-area-probe";
            probe.setAttribute("aria-hidden", "true");
            applyStyle(probe, {
                position: "fixed", left: "0", top: "0", width: "0", height: "0", margin: "0",
                paddingTop: "env(safe-area-inset-top)", paddingBottom: "env(safe-area-inset-bottom)",
                visibility: "hidden", pointerEvents: "none", zIndex: "-1"
            });
            (document.body || document.documentElement).appendChild(probe);
        }
        return probe;
    }

    // Fixed elements use layout-viewport coordinates. The visual viewport
    // tells us which part of that coordinate space is on screen.
    function lunaPillViewport() {
        var viewport = window.visualViewport;
        var hasViewport = viewport && viewport.width > 0 && viewport.height > 0;
        return {
            top: hasViewport ? viewport.offsetTop : 0,
            height: hasViewport ? viewport.height : window.innerHeight,
            left: hasViewport ? viewport.offsetLeft : 0,
            width: hasViewport ? viewport.width : window.innerWidth,
            scale: hasViewport ? viewport.scale || 1 : 1
        };
    }

    function lunaPillStackLayout(pills, scale) {
        // The action pill is level 0. The informational history/seller pill
        // declares level 1 only while it stacks above that action. Sorting by
        // descending level therefore lays the visual group from top to bottom.
        var ordered = pills.slice().sort(function (a, b) {
            var aLevel = parseInt(a.getAttribute("data-luna-pill-stack-level") || "0", 10) || 0;
            var bLevel = parseInt(b.getAttribute("data-luna-pill-stack-level") || "0", 10) || 0;
            return bLevel - aLevel;
        });
        var gap = PILL_STACK_GAP / scale;
        var height = gap * (ordered.length - 1);
        var rects = ordered.map(function (pill) {
            var rect = pill.getBoundingClientRect();
            height += rect.height;
            return rect;
        });
        return { pills: ordered, rects: rects, height: height, gap: gap };
    }

    function lunaPillVerticalRange(viewport, groupHeight) {
        var style = getComputedStyle(lunaPillViewportProbe());
        var safeTop = parseFloat(style.paddingTop) || 0;
        var safeBottom = parseFloat(style.paddingBottom) || 0;
        var min = viewport.top + (safeTop + PILL_EDGE_PADDING) / viewport.scale;
        var max = viewport.top + viewport.height - (safeBottom + PILL_EDGE_PADDING) / viewport.scale - groupHeight;
        return { min: min, max: Math.max(min, max) };
    }

    function updateLunaPillDragFraction(event, drag, viewport, origin) {
        var range = lunaPillVerticalRange(viewport, drag.groupHeight / viewport.scale);
        var top = event.clientY - origin.top - drag.offsetY / viewport.scale;
        lunaPillPosition.verticalFraction = range.max === range.min
            ? 0 : Math.max(0, Math.min(1, (top - range.min) / (range.max - range.min)));
    }

    function persistLunaPillPosition() {
        if (typeof browser === "undefined" || !browser.storage || !browser.storage.local) { return; }
        // Storage is deliberately extension-wide rather than page-local: every
        // eligible site restores this exact placement after a reload or a new tab.
        try {
            var value = {}; value[PILL_POSITION_STORAGE_KEY] = lunaPillPosition;
            // WebKit returns a promise here. Keep the defensive catch because a
            // private-browsing storage failure must never make a page pill fail.
            var pending = browser.storage.local.set(value);
            if (pending && typeof pending.catch === "function") { pending.catch(function () {}); }
        } catch (e) {}
    }

    function loadLunaPillPosition() {
        if (typeof browser === "undefined" || !browser.storage || !browser.storage.local) { return; }
        try {
            var pending = browser.storage.local.get(PILL_POSITION_STORAGE_KEY);
            if (!pending || typeof pending.then !== "function") { return; }
            pending.then(function (stored) {
                var position = validLunaPillPosition(stored && stored[PILL_POSITION_STORAGE_KEY]);
                if (!position) { return; }
                lunaPillPosition = position;
                updateLunaPillPositioning();
            }, function () {});
        } catch (e) {}
    }

    function installLunaPillDrag(pill) {
        if (pill.__lunaPillDragInstalled) { return; }
        pill.__lunaPillDragInstalled = true;
        pill.addEventListener("click", function (event) {
            // iOS normally suppresses click after a prevented pointer-up, but
            // keep that guarantee explicit so a long press can never also open
            // Luna (or a seller) as the finger lifts.
            if (!pill.__lunaSuppressNextClick) { return; }
            pill.__lunaSuppressNextClick = false;
            event.preventDefault();
            event.stopImmediatePropagation();
        }, true);
        pill.addEventListener("pointerdown", function (event) {
            if (event.isPrimary === false || lunaPillDrag) { return; }
            var pills = renderedLunaPills();
            if (!pills.length) { return; }
            var viewport = lunaPillViewport();
            var layout = lunaPillStackLayout(pills, viewport.scale);
            for (var i = 0; i < layout.pills.length; i++) { layout.pills[i].style.transition = "none"; }
            var groupTop = layout.pills[0].getBoundingClientRect().top;
            lunaPillDrag = {
                pointerID: event.pointerId,
                source: pill,
                originX: event.clientX,
                originY: event.clientY,
                offsetY: (event.clientY - groupTop) * viewport.scale,
                groupHeight: layout.height * viewport.scale,
                active: false, hasMoved: false,
                timer: setTimeout(function () {
                    if (!lunaPillDrag) { return; }
                    lunaPillDrag.active = true;
                    closeLunaMenu(false);
                    pill.style.cursor = "grabbing";
                    if (typeof pill.setPointerCapture === "function") {
                        try { pill.setPointerCapture(lunaPillDrag.pointerID); } catch (e) {}
                    }
                }, PILL_LONG_PRESS_MILLISECONDS)
            };
        });
    }

    function stopLunaPillDrag(event, cancelled) {
        if (!lunaPillDrag || event.pointerId !== lunaPillDrag.pointerID) { return; }
        var drag = lunaPillDrag;
        clearTimeout(drag.timer);
        lunaPillDrag = null;
        drag.source.style.cursor = "";
        if (!drag.active || !drag.hasMoved || cancelled) { return; }
        drag.source.__lunaSuppressNextClick = true;
        event.preventDefault();
        event.stopPropagation();
        var viewport = lunaPillViewport();
        var origin = lunaPillViewportProbe().getBoundingClientRect();
        var midpoint = origin.left + viewport.left + viewport.width / 2;
        lunaPillPosition.side = event.clientX < midpoint ? "left" : "right";
        updateLunaPillDragFraction(event, drag, viewport, origin);
        persistLunaPillPosition();
        updateLunaPillPositioning(true);
    }

    window.addEventListener("pointermove", function (event) {
        if (!lunaPillDrag || event.pointerId !== lunaPillDrag.pointerID) { return; }
        var drag = lunaPillDrag;
        var viewport = lunaPillViewport();
        if (!drag.active) {
            var distance = Math.hypot(event.clientX - drag.originX, event.clientY - drag.originY);
            if (distance * viewport.scale > PILL_DRAG_SLOP) {
                clearTimeout(drag.timer);
                lunaPillDrag = null;
            }
            return;
        }
        event.preventDefault();
        event.stopPropagation();
        drag.hasMoved = true;
        updateLunaPillDragFraction(event, drag, viewport, lunaPillViewportProbe().getBoundingClientRect());
        updateLunaPillPositioning();
    }, { passive: false, capture: true });
    window.addEventListener("pointerup", function (event) { stopLunaPillDrag(event, false); }, { passive: false, capture: true });
    window.addEventListener("pointercancel", function (event) { stopLunaPillDrag(event, true); }, { passive: false, capture: true });

    // Lays every page-level pill out as one drag target. Re-applying this is
    // harmless: injection, a seller lookup changing its text, and rotation all
    // change the measured dimensions of a stack.
    function updateLunaPillPositioning(animated) {
        closeLunaMenu(false);
        var pills = renderedLunaPills();
        if (!pills.length) { return; }
        var viewport = lunaPillViewport();
        // Counter WebKit's pinch scale before measuring the stack.
        pills.forEach(function (pill) {
            pill.style.transformOrigin = "top left";
            pill.style.transform = "scale(" + (1 / viewport.scale) + ")";
        });
        var layout = lunaPillStackLayout(pills, viewport.scale);
        var range = lunaPillVerticalRange(viewport, layout.height);
        var top = range.min + (range.max - range.min) * lunaPillPosition.verticalFraction;
        var padding = PILL_EDGE_PADDING / viewport.scale;
        for (var i = 0; i < layout.pills.length; i++) {
            var pill = layout.pills[i];
            installLunaPillDrag(pill);
            pill.style.transition = animated ? "top 0.18s ease" : "none";
            pill.style.top = top + "px";
            pill.style.bottom = "auto";
            var rect = layout.rects[i];
            var left = lunaPillPosition.side === "left" ? viewport.left + padding
                : viewport.left + viewport.width - padding - rect.width;
            pill.style.left = left + "px";
            pill.style.right = "auto";
            top += rect.height + layout.gap;
        }
    }

    // Safari can pan or resize the visual viewport without a layout resize.
    // Coalesce viewport events so a gesture lays out the stack once per frame.
    var lunaPillViewportFrame = null;
    function scheduleLunaPillPositioning() {
        if (lunaPillViewportFrame !== null) { return; }
        lunaPillViewportFrame = window.requestAnimationFrame(function () {
            lunaPillViewportFrame = null;
            updateLunaPillPositioning();
        });
    }
    window.addEventListener("resize", scheduleLunaPillPositioning);
    if (window.visualViewport) {
        window.visualViewport.addEventListener("resize", scheduleLunaPillPositioning);
        window.visualViewport.addEventListener("scroll", scheduleLunaPillPositioning);
    }
    loadLunaPillPosition();
    // Small test hooks exercise the real layout path without requiring an
    // extension host (SafariJSTestHarness has no browser.storage).
    window.__lunaPillPosition = function () { return lunaPillPosition; };
    window.__lunaSetPillPosition = function (value) {
        var position = validLunaPillPosition(value);
        if (!position) { return false; }
        lunaPillPosition = position;
        updateLunaPillPositioning();
        return true;
    };

    var LUNA_MENU_ID = "luna-action-menu";
    var lunaMenuCleanup = null;
    var lunaThemeQuery = window.matchMedia ? window.matchMedia("(prefers-color-scheme: dark)") : null;

    function applyLunaGlass(element) {
        var dark = lunaThemeQuery && lunaThemeQuery.matches;
        applyStyle(element, {
            color: dark ? "#ffffff" : "#12121a",
            background: dark ? "rgba(30,30,36,0.82)" : "rgba(255,255,255,0.82)",
            border: dark ? "1px solid rgba(255,255,255,0.22)" : "1px solid rgba(255,255,255,0.8)",
            webkitBackdropFilter: "blur(24px) saturate(180%)",
            backdropFilter: "blur(24px) saturate(180%)",
            boxShadow: "0 8px 28px rgba(0,0,0,0.24), inset 0 1px 0 rgba(255,255,255,0.2)"
        });
    }
    if (lunaThemeQuery && lunaThemeQuery.addEventListener) {
        lunaThemeQuery.addEventListener("change", function () {
            [PILL_ID, LUNA_MENU_ID].forEach(function (id) {
                var element = document.getElementById(id);
                if (element) { applyLunaGlass(element); }
            });
        });
    }

    function closeLunaMenu(restoreFocus) {
        if (lunaMenuCleanup) { lunaMenuCleanup(); lunaMenuCleanup = null; }
        var menu = document.getElementById(LUNA_MENU_ID);
        if (menu) { menu.remove(); }
        var pill = document.getElementById(PILL_ID);
        if (pill) {
            pill.setAttribute("aria-expanded", "false");
            if (restoreFocus) { pill.focus({ preventScroll: true }); }
        }
    }

    function openLunaTarget(target, pill) {
        pill.setAttribute("aria-label", localizedMessage("openingLuna"));
        pill.style.opacity = "0.7";
        pill.style.pointerEvents = "none";
        if (typeof target.openLuna === "function") { target.openLuna(); return; }
        var open = function () { window.location.href = target.url(); };
        if (!target.captureContent) { open(); return; }
        var html = typeof target.captureHTML === "function" ? target.captureHTML() : capturedHTML();
        if (html && html.length <= 1500000 && typeof browser !== "undefined") {
            browser.runtime.sendMessage({ type: "saveContent", url: location.href, html: html })
                .then(open).catch(open);
        } else { open(); }
    }

    function showLunaMenu(pill, target) {
        if (document.getElementById(LUNA_MENU_ID)) { closeLunaMenu(true); return; }
        var menu = document.createElement("div");
        menu.id = LUNA_MENU_ID;
        menu.setAttribute("role", "menu");
        menu.setAttribute("aria-label", localizedMessage("lunaActions"));
        menu.setAttribute("popover", "manual");
        applyStyle(menu, {
            position: "fixed", top: "0", bottom: "auto", left: "0", right: "auto",
            zIndex: "2147483647", boxSizing: "border-box",
            display: "flex", flexDirection: "column", width: "200px", height: "auto",
            margin: "0", padding: "6px", borderRadius: "22px", overflow: "hidden",
            font: "500 16px/1.2 -apple-system, system-ui, sans-serif"
        });
        applyLunaGlass(menu);
        function addAction(key, action) {
            var item = document.createElement("div");
            item.setAttribute("role", "menuitem");
            item.setAttribute("tabindex", "0");
            item.setAttribute("data-luna-action", key);
            item.textContent = localizedMessage(key);
            applyStyle(item, {
                display: "flex", alignItems: "center", minHeight: "44px", boxSizing: "border-box",
                margin: "0", padding: "10px 14px", borderRadius: "16px", cursor: "pointer",
                color: "inherit", background: "transparent", font: "inherit", touchAction: "manipulation"
            });
            item.addEventListener("click", function (event) {
                event.stopPropagation(); closeLunaMenu(false); action();
            });
            item.addEventListener("keydown", function (event) {
                if (event.key === "Enter" || event.key === " ") { event.preventDefault(); item.click(); }
            });
            item.addEventListener("focus", function () { item.style.background = "rgba(128,128,128,0.18)"; });
            item.addEventListener("blur", function () { item.style.background = "transparent"; });
            menu.appendChild(item);
        }
        addAction("openInLuna", function () { openLunaTarget(target, pill); });
        addAction("hideLuna", function () {
            lunaControlsHidden = true;
            LUNA_PILL_IDS.forEach(function (id) {
                var element = document.getElementById(id);
                if (element) { element.remove(); }
            });
        });
        (document.body || document.documentElement).appendChild(menu);
        if (typeof menu.showPopover === "function") { try { menu.showPopover(); } catch (_) {} }
        var anchor = pill.getBoundingClientRect();
        // On iOS, client rects shift with the visual viewport as Safari pans.
        var origin = lunaPillViewportProbe().getBoundingClientRect();
        var viewport = lunaPillViewport();
        var gap = 8 / viewport.scale;
        menu.style.transformOrigin = "top left";
        menu.style.transform = "scale(" + (1 / viewport.scale) + ")";
        var rect = menu.getBoundingClientRect();
        var left = (lunaPillPosition.side === "left" ? anchor.left : anchor.right - rect.width) - origin.left;
        menu.style.left = Math.max(viewport.left + gap,
            Math.min(left, viewport.left + viewport.width - rect.width - gap)) + "px";
        var top = anchor.top - origin.top - rect.height - gap;
        if (top < viewport.top + gap) { top = anchor.bottom - origin.top + gap; }
        menu.style.top = Math.max(viewport.top + gap,
            Math.min(top, viewport.top + viewport.height - rect.height - gap)) + "px";
        pill.setAttribute("aria-expanded", "true");
        var outside = function (event) {
            if (!menu.contains(event.target) && !pill.contains(event.target)) { closeLunaMenu(false); }
        };
        var keys = function (event) {
            if (event.key === "Escape") { event.preventDefault(); closeLunaMenu(true); return; }
            if (["ArrowDown", "ArrowUp", "Home", "End"].indexOf(event.key) < 0) { return; }
            event.preventDefault();
            var items = Array.from(menu.children);
            var index = items.indexOf(document.activeElement);
            var next = event.key === "Home" ? 0 : event.key === "End" ? items.length - 1
                : (index + (event.key === "ArrowUp" ? -1 : 1) + items.length) % items.length;
            items[next].focus({ preventScroll: true });
        };
        var viewportChanged = function () { closeLunaMenu(false); };
        document.addEventListener("pointerdown", outside, true);
        document.addEventListener("keydown", keys, true);
        window.addEventListener("resize", viewportChanged);
        window.addEventListener("scroll", viewportChanged);
        if (window.visualViewport) {
            window.visualViewport.addEventListener("resize", viewportChanged);
            window.visualViewport.addEventListener("scroll", viewportChanged);
        }
        lunaMenuCleanup = function () {
            document.removeEventListener("pointerdown", outside, true);
            document.removeEventListener("keydown", keys, true);
            window.removeEventListener("resize", viewportChanged);
            window.removeEventListener("scroll", viewportChanged);
            if (window.visualViewport) {
                window.visualViewport.removeEventListener("resize", viewportChanged);
                window.visualViewport.removeEventListener("scroll", viewportChanged);
            }
        };
        menu.firstChild.focus({ preventScroll: true });
    }

    function injectLunaButton(target) {
        if (!target || lunaControlsHidden || document.getElementById(PILL_ID)) { return; }
        var btn = document.createElement("div");
        btn.id = PILL_ID;
        btn.setAttribute("role", "button");
        btn.setAttribute("tabindex", "0");
        btn.setAttribute("aria-label", localizedMessage("lunaActions"));
        btn.setAttribute("aria-haspopup", "menu");
        btn.setAttribute("aria-expanded", "false");
        btn.setAttribute("aria-controls", LUNA_MENU_ID);
        btn.setAttribute("data-luna-pill-stack-level", "0");
        btn.setAttribute("data-luna-tint", target.tint || QUEUE_INDIGO);
        applyStyle(btn, {
            position: "fixed", right: "16px", bottom: "calc(20px + env(safe-area-inset-bottom))",
            zIndex: "2147483647", boxSizing: "border-box", display: "inline-flex",
            alignItems: "center", justifyContent: "center", borderRadius: "50%", padding: "0",
            height: "52px", minHeight: "52px", width: "52px", minWidth: "52px", margin: "0",
            cursor: "pointer", webkitTapHighlightColor: "transparent", touchAction: "manipulation",
            webkitAppearance: "none", appearance: "none"
        });
        applyLunaGlass(btn);
        var icon = document.createElement("span");
        icon.setAttribute("aria-hidden", "true");
        var iconURL = typeof browser !== "undefined" && browser.runtime.getURL
            ? browser.runtime.getURL("luna-action-icon.png") : "luna-action-icon.png";
        applyStyle(icon, { display: "block", width: "32px", height: "32px", backgroundColor: "currentColor",
            webkitMaskImage: 'url("' + iconURL + '")', maskImage: 'url("' + iconURL + '")',
            webkitMaskSize: "contain", maskSize: "contain", webkitMaskRepeat: "no-repeat", maskRepeat: "no-repeat",
            webkitMaskPosition: "center", maskPosition: "center", pointerEvents: "none" });
        btn.appendChild(icon);
        btn.addEventListener("click", function () { showLunaMenu(btn, target); });
        btn.addEventListener("keydown", function (event) {
            if (["Enter", " ", "ArrowDown"].indexOf(event.key) >= 0) { event.preventDefault(); showLunaMenu(btn, target); }
        });
        (document.body || document.documentElement).appendChild(btn);
        updateLunaPillPositioning();
    }

    // The native handler supplies the containing app’s URL scheme.
    function ownSchemeTarget(context, sourceURL) {
        var scheme = context && context.scheme;
        if (!scheme) { return null; }
        return scheme + "://read?url=" + encodeURIComponent(sourceURL);
    }

    function readTarget(context) {
        if (!(context && context.supportsArticles)) { return null; }
        return {
            label: localizedMessage("readInLuna"),
            tint: KIND_TINTS.article,
            captureContent: true,
            url: function () { return ownSchemeTarget(context, location.href); }
        };
    }

    // The "Track in Luna" button target for a recognized product page. Sends
    // compact structured metadata when a snapshot is available; the generic
    // rendered-DOM capture remains the fallback for other product pages.
    function trackTargetFor(context, snapshot) {
        if (!(context && context.supportsProducts)) { return null; }
        return {
            label: localizedMessage("trackInLuna"),
            tint: KIND_TINTS.product,
            captureContent: true,
            captureHTML: snapshot ? function () { return productSnapshotHTML(snapshot); } : null,
            url: function () { return ownSchemeTarget(context, location.href); }
        };
    }


    // For the WKWebView harnesses (no extension host), which drive the real
    // targets rather than hand-building one — see SafariSurfaceTintTests.
    window.__lunaInjectLunaButton = injectLunaButton;
    window.__lunaReadTarget = readTarget;
    window.__lunaTrackTarget = trackTargetFor;

    function removeLunaButton() {
        closeLunaMenu(false);
        var existing = document.getElementById(PILL_ID);
        if (existing && existing.parentNode) { existing.parentNode.removeChild(existing); }
        updateLunaPillPositioning();
    }

    function hostMatches(host, roots) {
        for (var i = 0; i < roots.length; i++) {
            if (host === roots[i] || host.slice(-("." + roots[i]).length) === "." + roots[i]) { return true; }
        }
        return false;
    }

    // The unlocked article HTML to hand the app, trimmed to fit native messaging's
    // size budget. A raw `documentElement.outerHTML` of a modern news page (WSJ) is
    // dominated by inline <script>/<style>/<svg> and easily exceeds the 1.5 MB cap —
    // which silently dropped the hand-off, so the app re-fetched the URL and re-locked.
    // Dropping those non-article nodes shrinks it by an order of magnitude while keeping
    // the rendered body AND the JSON-LD (`application/ld+json`) `articleBody` the app's
    // extractor falls back on. Falls back to the raw outerHTML if the clone fails.
    function capturedHTML() {
        try {
            var root = document.documentElement;
            if (!root) { return ""; }
            var clone = root.cloneNode(true);
            var drop = clone.querySelectorAll(
                'script:not([type="application/ld+json"]), style, noscript, svg, '
                + 'iframe, template, link, canvas');
            for (var i = 0; i < drop.length; i++) {
                var el = drop[i];
                if (el.parentNode) { el.parentNode.removeChild(el); }
            }
            return "<!doctype html>" + clone.outerHTML;
        } catch (e) {
            try { return document.documentElement ? document.documentElement.outerHTML : ""; }
            catch (e2) { return ""; }
        }
    }

    function applyStyle(el, style) {
        for (var key in style) {
            if (Object.prototype.hasOwnProperty.call(style, key)) {
                el.style[key] = style[key];
            }
        }
    }
})();
