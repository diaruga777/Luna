# LunaSafari — Safari Web Extension

Tracks the URL of the active Safari tab and persists it so the SaveLink intent can save "the page I'm looking at" without any UI.

## Floating Luna control

The page action is a 52px circle containing the containing app's handmade,
transparent Action Extension icon. `scripts/update_safari_extension_branding.sh`
resizes that existing artwork to `luna-action-icon.png`; the content script uses
its alpha as a `currentColor` mask. Ink and the translucent surface follow
`prefers-color-scheme`, including changes while the page is open. The circle
keeps the existing long-press drag placement.

Tapping opens a web popover with **Play Video** (when this target can present a
video and Play in Safari is enabled), **Open in Luna**, and **Hide**. Play opens
the existing system-controls video popup. Matching a URL, resolving its video,
opening the menu, or navigating to another post never opens the player
automatically. Open invokes the target's save/model
handoff separately from playback and stays in Luna Reader for all content kinds,
even when Play in Safari is disabled. The plugin queue message defaults
`returningToSource` to false: it stamps no return marker and answers a plain
`pluginmodel` link. These opens reveal the app normally without holding its
launch splash. The in-page player's download action explicitly sets the flag
to true and keeps its return to Safari. Hide removes the floating controls and cancels
pending playback for the whole document, including SPA navigation; refreshing
restores them. The menu supports keyboard activation, arrow navigation, Escape,
and outside-tap dismissal, and stays within the visual viewport. Its blurred,
translucent CSS surface approximates glass; native UIKit Liquid Glass is not
available in a webpage.

The player and menu use Safari's manual popover top layer so page stacking,
clipping, and transforms cannot bury them. A video load error keeps the popup
visible with an explanation and its Open in Luna action, instead of silently
removing the popup. Core retries failed plugin loading/ingestion at most twice
with a 1.5-second delay; rejected runtime/bridge loads are evicted from the
cache. Catalog, bridge, and source loading have eight-second backstops, so
a native request that never answers also recovers. The initial native context
also gets bounded retries. Navigation API,
pageshow, and visibility events supplement the URL timer so returning from a
player/app handoff promptly evaluates the new URL. Core still resolves through
installed plugins only, and only media from the exact opened post can play.

## Flow

```
background.js (tabs.onActivated / tabs.onUpdated)
  → browser.runtime.sendNativeMessage("application.id", {url})
  → SafariWebExtensionHandler (extension process, NSExtensionRequestHandling)
  → App Group UserDefaults (group.com.hsanabria.luna): lastSafariURL, lastSafariURLDate
  → read by SafariURLStore (app; the Provide Context intent's fresh-URL save)
```

## Key files

- `LunaSafari/Resources/manifest.json` — MV3; `background.page` (event page — iOS kills MV3 service workers) **with `"persistent": false`** and a numeric-keyed `icons` map — both are REQUIRED by App Store Connect upload validation (ITMS error 90849 otherwise); permissions `nativeMessaging`, `tabs`, and `storage` (the latter keeps pill placement across sites); `host_permissions: <all_urls>` (needed to read tab URLs; user grants "All Websites").
- `LunaSafari/Resources/background.js` — listens `tabs.onActivated` + `tabs.onUpdated` (active tab, url change or load complete), dedupes, sends native message.
- `LunaSafari/Resources/annoyances.css` + `annoyances.js` — declarative, all-frame
  `document_start` suppression for cookie consent and intrusive popovers; intentionally
  leaves ordinary inline/display ads intact.
- `LunaSafari/SafariWebExtensionHandler.swift` — principal class (`NSExtensionPointIdentifier = com.apple.Safari.web-extension` in `LunaSafari/Info.plist`); writes through the linked `SafariURLStore` / `SafariRecentHistoryStore` / `SafariContentStore` / `LunaSetupStatusStore`.

Target: `LunaSafari`, bundle `com.hsanabria.luna.safari`, app-extension product embedded in Luna.app/PlugIns. Resources flatten into the appex root — that suits Safari (manifest.json must be at the bundle root on iOS) but it is Xcode's synchronized-group resource copy doing it, indiscriminately, to nested folders too. **`_locales/en/messages.json` must NOT be left flattened**: `browser.i18n.getMessage` reads only `_locales/<locale>/messages.json`, and a root-level copy makes every key resolve to `""` — which is what once rendered the in-page pill as a text-less indigo stub (its width is its label plus padding) and dropped the extension's own name. `scripts/update_safari_extension_branding.sh` (an `alwaysOutOfDate` build phase on all four Safari targets) re-copies the `_locales` tree from `$SRCROOT`, deletes the flattened stray, and only then rewrites `extensionName` per host app. `content.js` additionally carries an inline English default for every string it renders, so an empty lookup degrades to correct copy instead of an empty pill; `SafariPillLabelTests` covers both halves — the fallbacks (and their parity with `messages.json`) and the built appex's directory layout.

## Where the work runs

**Extraction runs in shared Swift, in every process. It is never re-implemented
for Safari.**

Each Safari appex links its app's kit, the same dynamic framework the app
embeds, and writes through the same stores the app reads. What it actually
USES is a Foundation-only floor:

| module used | what it buys the appex |
| --- | --- |
| `LunaAppConfig` | the App Group id (`AppConfig` reads the Info.plist key) |
| `LunaModels` | `ProductIdentifiers` / `ProductIdentityMatching`, the shared identity primitives |
| `LunaStorage` | the App Group containers the app also writes |
| `LunaURLClassification` | URL shape rules + `WebFetchConstants` (the Safari UA and byte cap) |
| `LunaMediaResolve` | "post URL → direct CDN asset", the in-page player's one round trip |
| `LunaPriceCompare` | the alternative-seller fan-out, its bundled seller directory and lean page parser — and, through it, `LunaPriceMetadata` |

All Foundation-only, no UIKit, on all four host copies (the per-kind gates are
runtime, so the Downloader's extension reaches the price engine too and simply
never calls it).

- **`LunaMediaResolve`** is the ONE implementation of "post URL → direct CDN
  asset" (`SocialMediaResolver`, `YouTubeMediaResolver`, the per-platform
  parsers, `MediaAsset.direct`, `MediaAsset.isDirectlyPlayable`). The app, the
  share extension, the action extension and the Safari native handler all call
  it. It was split out of `LunaMediaDownload` for exactly this: resolution is
  Foundation + `URLSession`, while the download machinery around it pulls UIKit,
  Photos, ActivityKit and SwiftSoup. Keeping resolution in its own Foundation
  tier is what lets the appex answer a media message without touching that
  machinery, and it keeps one implementation for every process.
  `LunaMediaDownload` `@_exported import`s it, so no call site outside the
  extension names the split.
- **`SafariWebExtensionHandler` is an adapter and nothing more**: parse the
  message, call the shared code, serialize the answer.
  `SafariVideoOverlayContractTests` fails the build if that file ever mentions
  `URLSession`, `JSONSerialization`, a string-splitting parse, or a platform
  endpoint — and if any other `LunaSafari/*.swift` file starts naming
  `MediaAsset` or a platform's JSON keys.

**Only the central `LunaSafari` target runs the plugin platform**
(`claudedocs/plugins.md`, its §12 "Safari"): the other three Safari appexes do
not, even though all four compile the same
`SafariWebExtensionHandler`/`content.js` source — the split is a per-target
FILE (`SafariPluginMessages+Luna.swift` vs `+None.swift`), not a compile-time
guard and not a link edge. `LunaPluginKit` and `LunaBundledPlugins` are in
`LunaKit` alone, so the three sibling appexes could not reach them either
way. `content.js`'s pill decision runs a plugin walk FIRST, evaluating a
matched plugin's `classify`/`ingest` in the page's own isolated world via
`plugin_host.js`. Central Luna uses only installed plugins for these decisions;
the standalone extensions use the Swift-parity heuristics below. For X, the
central plugin resolves the exact status before offering media controls: a broad
classification alone cannot open a player, and text/photo-only results cannot
open one. Once ingest confirms a playable video, the player must not require a
second DOM-based verdict from X's delayed or missing tweet markup.

**What genuinely has to be JavaScript**, and why:

| In the page | Why it can't be Swift | What pins it |
| --- | --- | --- |
| Page/platform recognition (`recognizedPlatformPage`, `currentRedditIsPost`, `currentYouTubeIsVideo`) | Needs the live URL + DOM at the moment the user is looking at it; the host lists come from Swift | `platform_hosts.generated.js`, generated from `PlatformRecognizer.rules`; `PlatformHostsJSParityTests` |
| Has-video / static-image signals (`hasVideoOrAnimatedImageSignal`, `redditPostHasMedia`) | Reads the rendered DOM (`<video>`, `og:` tags, `shreddit-post`) | `SafariRedditGatingTests`, `SafariArticleHeuristicTests` |
| Article / product classification | Same — rendered DOM | `news_hosts.generated.js`, `product_rules.generated.js`; `ProductPageRulesJSParityTests`, `ProductPageJSFixtureParityTests` |
| The pill and the video overlay | In-page UI has to be in-page | `SafariPillLabelTests`, `SafariVideoOverlayTests` (the overlay, driven directly), `SafariMediaPillTests` (how a page GETS one: which target it earns, playback only after selecting Play Video) |

**The rule for the next platform.** New extraction logic goes into
`LunaMediaResolve` once and every surface gets it for free — there is no Safari
leg to add. If a platform ever genuinely needs page-context work (say a
session-bound token that only exists on the live page), the JavaScript should
capture the **minimal raw input** and hand it to shared Swift, which does all the
parsing and processing; and that JS piece must then be either generated from its
Swift source or pinned by a parity test that fails on drift — never a silent
hand-mirror.

### Pill placement

There is no side-swap chevron beside the in-page pills. Press and hold any visible
Luna pill, then drag the group vertically; releasing on either half of the screen
snaps it to that edge. The `lunaPillPosition` record in `browser.storage.local`
stores the snapped side plus a normalized vertical position, so it survives page
reloads and carries to every eligible site. A normalized value (rather than a
pixel offset) preserves the intended height through rotation and different Safari
viewport sizes. The stack follows the visual viewport as Safari zooms, pans or
resizes it. The pills and their action menu counter-scale with the viewport so
controls keep their screen size. The stack clamps inside the top and bottom safe
areas with 16pt of extra padding. The 10pt gap between stacked product pills
also stays constant as the page zooms. `ProductHistoryPillRenderTests` covers
drag installation, side placement, and stack geometry through zoom and pan.

## The in-page setup confirmation

The first time an app's extension ever runs after that app sent the user off to
enable it, the content script takes the whole window instead of offering a pill:
"Nice! / You're all set up" over a tinted semi-transparent scrim, with a "Return
to `<app name>`" button. It dismisses itself after 20s and hands the page back, so
a pill can still appear if that page earns one. A page refresh dismisses it
immediately. Once the overlay is attached, its native handler sends the App Group
Darwin notification `safariCelebrationPresented`, which `LunaSetupStatusStore`
still re-posts in-process. Onboarding used to listen for it there to stop its
Safari setup-guide PiP video without waiting for Safari to return to the
foreground; that guide was retired once the in-app Safari instructions moved to
the hosted setup page (there is nothing left to narrate in Safari), so nothing
in the app currently observes this notification.

The premise it disproves is worth stating, because it shapes everything here: a
Safari extension's **JavaScript** cannot read the container app's state, but its
**native handler** runs in an appex holding the App Group entitlement, and
`sendNativeMessage` bridges the two. So this is not a new capability — it is the
same channel `buttonContext` and `recordExtensionRun` already used.

Four App-Group keys, all **per app** rather than shared (unlike the
`setup.safari.hasRun.*` completion markers, which the three faceted apps
deliberately share): an extension may only ever hand off to its OWN containing
app, so central Luna's tap must not make the Reader's extension offer to return
the user to an app they never left.

| key | written by | when |
| --- | --- | --- |
| `setup.safari.setupTapAt.<app>` | app | `AppOnboardingViewController.openSafariSetup`, before the hop |
| `setup.safari.setupTapAppName.<app>` | app | same moment, with `LunaApp.displayName` |
| `setup.safari.firstRunAt.<app>` | extension | `recordExtensionRun`, **only if absent** |
| `setup.safari.celebrationShown.<app>` | extension | as soon as the overlay is COMMITTED to, before its DOM is built |

The rule — all three of: tap within 24h, first run within 24h, never shown — is
`LunaSetupStatusStore.shouldCelebrateSafariSetup`, which the extension asks
directly; its own two writes are `recordSafariExtensionRun` and
`recordSafariCelebrationShown` on that same store.
`SafariSetupCelebrationTests` owns the rule, the overlay, and both halves of the
hand-off (including that an appex bundle id resolves to its host app's surface
and scheme — the keys only meet if it does).
`resetAllRunEvidence` clears all four, including the extension's two: an extension
first-runs exactly once, so a reset that left `firstRunAt` behind could never show
the confirmation again.

The flag is written **before** the overlay's nodes are built, not after they land.
That ordering is load-bearing rather than incidental: a one-shot whose flag is
written last is not a one-shot at all if the rendering in between can fail, and
here failure was not hypothetical. `"Return to $APP$"` in `messages.json` used
web-extension i18n **placeholder syntax** (`$NAME$`, and likewise `$1`…`$9`) with
no `placeholders` dictionary to resolve it; WebKit's `localizedStringForKey` then
dereferenced a null JSON object and **segfaulted the Web Content process**. Safari
showed "A problem repeatedly occurred" on every site, forever, because the crash
landed two statements before the flag was sent — so the next page decided to
celebrate again. The token is now `{app}`, substituted by `content.js` itself, and
`SafariPillLabelTests.testNoLocalizedMessageCarriesPlaceholderSyntax` fails the
build on any `$` in the catalog that lacks a `placeholders` entry. Nothing in JS
can catch a process-level crash, so the only defences are keeping `$` out of the
catalog and bounding a bad render to one page.

Three things constrain the design, none of them fixable in code:

- **Website permission, not the extension toggle, gates it.** Enabling the
  extension in Settings doesn't run content scripts; host access starts at Ask. The
  confirmation therefore appears when access is granted, which may be several taps
  after the switch. This is the same gate `recordExtensionRun` evidence has always
  been behind (the background script needs `tab.url`), so it adds no new failure
  mode — the hosted setup page the user was sent to already walks through the
  Allow step, so nothing further has to narrate it once they're in Safari.
- **The return hop must be a tap.** An appex cannot open a URL
  (`NSExtensionContext.open` is not available to a Safari web extension handler on
  iOS), and Safari only honours app-scheme navigation under user activation — an
  automatic `window.location = "lunareader://"` is dropped silently. Hence a
  button. Expect Safari's "Open in Luna?" confirmation; only a hosted universal
  link would avoid it, and there is no Luna-owned page in real Safari (the
  onboarding lesson's `.lunaPage` is a native mock, and the lesson sends the user
  to `en.wikipedia.org`).
- **It is independent of pill eligibility**, deliberately: the lesson proves the
  extension runs on an ordinary page, and that page is frequently one the app would
  never offer a pill on (Wikipedia in Downloader). It also ignores `mode: "never"`,
  which silences pills rather than the proof that setup worked.

The button opens a **bare** scheme (`lunareader://`, no `?url=`) — `SceneDelegate`'s
`route` matches nothing and simply leaves the app on whatever it was showing.

## Annoyance suppression (not an ad blocker)

The extension hides cookie dialogs and intrusive overlays before first paint without
turning Luna into a general ad blocker. `manifest.json` declaratively loads
`annoyances.css` and `annoyances.js` at `document_start` on every HTTP(S) frame (including
about:blank child frames). This is separate from the later, programmatic `content.js`
injection used by the Luna action pill.

- **Before-paint layer:** `annoyances.css` contains a compact set of stable CMP container
  selectors (OneTrust, Cookiebot, Didomi, Sourcepoint, TrustArc, Osano, CookieYes,
  Complianz, Klaro, and common cookie/consent banner names). Safari applies it before page
  content renders, so known dialogs do not flash while JavaScript waits for hydration.
  Every one of those consent selectors sits behind ONE prefix,
  `:root:not([data-luna-cookies-allowed])` — see "The cookie off switch" below. The
  generic `.luna-annoyance-hidden` sink the script hides through is a separate, ungated
  rule: it only ever carries elements the script itself decided about.
- **Privacy-preserving consent:** `annoyances.js` clicks a CMP's explicit reject action or
  an exact localized `Reject all` / `Necessary only` equivalent (English, French, German,
  Spanish, Italian, Dutch, Portuguese, Polish, Danish, Norwegian, Swedish). The label set
  is **exact-match, and that is the safety property** — no substring or fuzzy matching,
  and never a vague action such as “Continue” or “Save.” It
  retries briefly because server-rendered banners can exist before their framework has
  attached click handlers. When no safe reject action exists, the notice is hidden and
  scrolling is restored, but Luna does not fabricate a consent string or enable optional
  cookies. IAB TCF `__tcfapi` injection is deliberately out of scope.
- **Never an accept, checked at the sink:** `clickRefusal` is the single place any consent
  control is activated, and it vetoes anything whose label reads as an accept
  (`accept`/`agree`/`allow`/`akzept`/`accetta`/`aceptar`/`akkoord`/…, at word starts so
  “disagree” survives) unless an explicit refusal word negates it (“continue **without**
  accepting”, “**nie** zgadzam się”). The curated label list already excludes accept
  actions; the veto exists because a CMP *selector* and a two-step flow resolve to whatever
  markup a publisher actually shipped — a reject id put on an accept button gets no click.
- **Two-step refusals, named CMPs only:** when a first layer offers no reject button at
  all, `TWO_STEP_FLOWS` may open that CMP's own settings pane and click its own documented
  refuse-all control (today: OneTrust `#onetrust-pc-btn-handler` →
  `.ot-pc-refuse-all-handler`, with the pane itself in the pre-paint hide so it never
  flashes). Both halves are fixed markup and both go through the accept veto. Nothing
  searches a preference centre for a plausible-looking button, and no flow is added on a
  *shape* — Quantcast's `.qc-cmp2-summary-buttons [mode="secondary"]` is deliberately
  absent, because publishers configure that slot as either “DISAGREE” or “MORE OPTIONS”;
  its DISAGREE variant is caught by the label pass, which reads what the button says.
- **The cookie off switch** — "Decline cookies for me", Settings → Safari, **Luna and
  Reader only, ON by default**. The whole consent half is gated; the rest of the layer is
  not. Three things make it work:
  - **`annoyanceSettings`, its own message.** `annoyances.js` runs at `document_start` and
    a content script cannot call `sendNativeMessage`, so the answer comes through
    `background.js`. It is NOT a rider on `buttonContext`: that one is sent by
    `content.js` at `document_idle`, a whole page load too late to decide whether a banner
    may be clicked. `background.js` caches the answer for the background page's lifetime
    and refreshes it on `tabs.onActivated` and at startup (mirroring `syncBypassRuleset`),
    so `all_frames: true` costs one native round trip per page rather than per iframe.
  - **The answer arrives late, so consent actions WAIT.** While the gate is pending a
    recognized banner is remembered and left alone — and the pre-paint CSS keeps it hidden
    — so the user sees no flash whichever way the answer lands. `processConsent` returns
    `true` on every branch, including "off": this IS consent UI, so the generic popover
    pass must never reconsider it. Off then flips ONE attribute on `<html>`
    (`data-luna-cookies-allowed`), which the stylesheet's consent rule is keyed on, and
    un-hides anything already hidden as consent. An attribute rather than a competing
    "revert" stylesheet because an extension stylesheet's cascade origin relative to a
    JS-injected one is not something the page gets to assume; one attribute either matches
    or it does not.
  - **Every failure resolves to ENABLED** — no answer within 1s, a rejected relay, or no
    `browser` object at all (which is the bare `WKWebView` the tests drive; there,
    `window.__lunaCookieAutoDecline` set before the script runs is the seam, and
    `window.__lunaSetCookieAutoDecline(false)` flips it afterwards). Declining is the
    shipped behavior and what a user who never opened Settings gets.

  Per-app scoping is the same argument as suggestion visibility: the key
  (`safariCookieAutoDeclineEnabled`) lives in the App-Group suite all four apps share, so
  the native handler reads it **only** when `hostHandlesArticles` and answers `true`
  otherwise — the Downloader's and Price Tracker's suppression stays always-on and they
  show no control, and a Reader "off" cannot reach them. Absent means ON on both sides;
  nothing writes a default. `SafariAnnoyanceGateContractTests` pins the key, the message
  name and the reply field across all four files, including the background relay hop.
- **Late and unfamiliar UI:** a MutationObserver begins at `document_start`, before the
  first page paint, and handles DOM-hydrated CMPs plus open shadow roots. Its generic
  popover fallback requires overlay structure (`dialog`/`aria-modal`, an overlay
  name plus fixed positioning, or substantial fixed viewport coverage) AND either
  annoyance language (newsletter/subscribe/register/email-capture copy, push
  notifications, app-install prompts, surveys, ad-block nags, ad interstitials) OR the
  general email-capture signal — an `input[type=email]` (or `autocomplete=email`/
  `name*=email`) with no password or one-time-code field. The email-field signal
  catches newsletter/email modals whose copy matches none of the text patterns (or is
  in an unmatched language); it stays safe because the protected-dialog guard has
  already excluded anything with a password/OTP or login/checkout/billing wording.
- **Pinned nag bars, found by POSITION rather than by name.** A subscription ribbon a
  publisher holds against the bottom of the viewport for the whole article fails both
  halves of the test above: at ~90pt it covers far too little of the screen for the
  coverage gate, and its class is either meaningless (`ribbon red`) or a CSS-module
  content hash (`eL2b8AyM`), so no selector can be written for it. Forbes ships exactly
  this, and the whole layer used to hide **nothing** on such a page. Two changes:
  - `isOverlay` accepts a **pinned bar** — full width, at least 40pt tall, held within
    10% of the viewport height of the top or bottom edge. Area is the wrong question
    for a bar: it follows the reader down the page and cannot be dismissed, and its
    area is small *because* it is a bar. The 10% slack is because another pinned bar
    (an ad slot, a toolbar) commonly sits between the nag and the edge.
  - `sweepViewportEdges` **hit-tests the viewport edges** — `elementsFromPoint` at
    three columns across five rows — and considers whatever is stacked there. Fixed
    cost, no dependence on markup convention. It is trailing-throttled to one pass per
    500ms and answers to `scroll` as well as mutations, because a sticky bar reaches
    its pinned position by scrolling with no mutation to observe.

  Everything the sweep finds still goes through the same ladder as any other
  candidate, so **the ads boundary is unchanged**: an ad slot pinned in the identical
  position at the identical size carries no ask, matches no annoyance language, and is
  left alone. What the bar rule adds is reach, not permission.
- **Site chrome is exempt, checked at `processPopover`.** A publisher's pinned header
  sells things — "subscribe to our newsletter" sits in half the web's masthead — and
  its menu panel is usually a nameless div *inside* the `<header>`. Hiding either takes
  the site's own navigation away. `holdsSiteChrome` therefore vetoes an element that
  is `nav`/`header`/`[role=navigation]`/`[role=banner]`, contains one, or sits inside
  one **and is itself a cluster of links** (4 or more). That last clause is what
  separates a menu panel from a nag ribbon a publisher happens to render inside its
  header: a ribbon asks one thing and links once or twice. Measured on Forbes, whose
  full-viewport account/menu drawer lives inside `<header>` and reads like a nag.
- **Never the page itself:** every identity signal above is a SUBSTRING match, and
  publishers put transient modal/overlay STATE classes on the document — NYT's consent
  vendor (Ethyca Fides) adds `fides-overlay-modal-link-shown` to `<body>`, Bootstrap adds
  `modal-open` — so `<body>` starts matching the `[class*="overlay" i]` /
  `[class*="modal" i]` overlay probes. A publisher page also always carries cookie wording
  and a reject button *somewhere* inside it, so the whole document then reads as a valid
  consent root. That is what blanked NYT in Safari (correct page painted, then
  `display:none` landed on `<body>`). `holdsPageContent` therefore rejects
  `<body>`/`<html>` and anything containing `main`/`article`/`[role=main]`, enforced at the
  single `hide()` sink AND in `semanticConsentRoot`'s candidate loop — the latter matters
  because a consent root short-circuits the popover scan of everything below it, so
  claiming the document would also hide the real banner from consideration. Regression:
  `testDocumentBodyIsNeverTreatedAsTheConsentRoot`.
- **Safety boundary:** no network rule or cosmetic selector targets ad slots, ad iframes,
  sponsored cards, or generic `ad` classes. Inline ads therefore remain visible. Login,
  one-time-code, checkout, billing, and payment dialogs are protected. A generic popover
  appearing immediately after a pointer/touch/key interaction is also preserved, so Luna
  does not erase a dialog the user intentionally opened; cookie consent remains suppressed.
- **Scroll recovery:** after suppressing an overlay, the script removes common scroll-lock
  state only from `<html>` / `<body>`. It does not rewrite the article DOM.
- **Tests:** `SafariAnnoyanceSuppressionTests` evaluates the production JS in a bare
  `WKWebView` and verifies OneTrust rejection, generic necessary-only selection,
  newsletter-overlay suppression, preservation of inline advertising and login UI, and
  the immediate-user-action guard. The gate is covered from both sides against the REAL
  stylesheet inlined into the fixture (so `display` reflects the CSS rule, not just the
  hidden class): default → not painted and declined, off → painted, untouched and
  unclicked, a late off answer → reveals what was already hidden, and a newsletter
  popover → suppressed either way. One table test per mechanism covers the localized
  labels, the CMP-specific selectors, the OneTrust two-step and the accept veto.

## Content eligibility and handoffs

The same extension also presents a page button — but ONLY for the page kinds its
containing app handles, and Open in Luna deep-links into that app via its own
scheme (`claudedocs/surface-support.md`): the central Luna app's extension shows
all three content kinds (via `luna://`); Reader handles articles, Downloader
handles media, and Price Tracker handles products. The shared circular menu
replaces the earlier labeled pills. The
native handler's `buttonContext` reply carries `scheme` +
`supportsArticles`/`supportsMedia`/`supportsProducts`, derived from the
extension's own bundle-id suffix (the bare `<prefix>.safari` id is the central
app). There is no cross-app routing, no installed-marker checks, and no App
Clip/App Store fallback in the pills anymore — the target app is the host and is
installed by definition. This is independent from the iOS 27+ Action Button
shortcut setup; keep it available on earlier iOS versions.

### Colour: a pill is its KIND's, chrome is its APP's

Every in-page surface carries one of Luna's four identity colours
(`LunaSurfacePalette.baseColor` — Luna indigo `#5856D6`, Reader periwinkle
`#ADB5F6`, Downloader amber `#CC7609`, Price Tracker green `#07FF9D`), and which
one it takes follows a single rule: **a pill is coloured by the CONTENT KIND it
would save; app chrome is coloured by the APP showing it.**

The two readings agree everywhere it matters, and only one of them is
expressible. A single-content app shows exactly one kind of pill, so the
Downloader's is always amber and the Price Tracker's always green — while the
central Luna app, the only host that shows all three, colours each pill by the
save it would make, which is the answer to "which of my apps is this button for".
So `KIND_TINTS` (article → the Reader's, media → the Downloader's, product → the
Price Tracker's) hangs off the target factories: `readTarget`/`downloadTargetFor`/
`trackTargetFor` each name their tint, `injectLunaButton` retains the tint on `data-luna-tint` for the target
and player, while the circular control itself uses adaptive monochrome ink, and a target that forgets one
falls back to the Luna indigo. The video player's Open in Luna button takes the target's tint; the "Unlocked with Luna" toast takes the article tint
(only article-capable hosts unlock at all).

The **setup confirmation** is the exception that proves the rule: it belongs to
the app rather than to any page — it is deliberately shown on pages that would
earn no pill — so it is coloured by `surface`, which is why that field rides the
`buttonContext` reply (handler → `background.js` relay → page) alongside `scheme`.
Its wash is the app colour mixed most of the way down toward the night sky, since
three of the four are far too bright to sit undimmed over someone's article.

**Text colour is a function of the fill, never a constant.** The four identity
colours span nearly the whole brightness range, so white would be unreadable on
the Price Tracker's near-neon green and the Reader's pale periwinkle. Both
languages pick the winner at the same threshold — WCAG relative luminance 0.19,
where white and `#12121a` tie on contrast — `tintForeground` in `content.js` and
`LunaSurfacePalette.ink(on:)` in Swift. That is what lets the fill go on being
*exactly* the app's colour rather than a tempered version of it. The two
informational chips (the "Was $X" history pill and the alternative-seller pill)
are the one place the tint is a cast rather than a fill: they report a price
instead of offering an action, so they stay the dark chip they have always been
with the tint mixed 22% into it — filling them would make them read as a second
button.

`content.js` hand-copies the four hex values (JavaScript reaches no Swift
module), and `SafariSurfaceTintTests` holds the
copy, the kind mapping, the text-colour rule and the resulting contrast against
`LunaSurfacePalette`. The Downloader's onboarding Safari lesson replicates the
player panel in UIKit and reads the same palette
(`SafariVideoOverlayReplicaTests`).

### Move page pills out of the way

Whenever at least one page-level pill is visible, Luna adds a **44 × 44 point**
chevron control beside the bottommost one — the smallest Apple touch target. It
starts to the pill's left at the right screen edge and points left; tapping it
mirrors every visible page pill to the left edge, then puts the control to the
right of that same bottom pill and points it right. This includes the action pill,
the non-interactive history chip, and every alternative-seller state, so a product
stack stays together. Its accessibility label names the direction it will move.

The video player is explicitly not part of this system: it is a full-screen popup
with its own layout, and moving page pills neither shifts nor changes it.
`ProductHistoryPillRenderTests.testMoveControlMirrorsEveryPillAndKeepsA44PointHitTarget`
pins the placement, mirrored stack, icon direction, and hit size.

`LunaSafari/Resources/content.js` is loaded **both** ways: it is a **declared
`content_scripts` entry** (`run_at: document_idle`, top frame, `js:
[news_hosts.generated.js, platform_hosts.generated.js, product_rules.generated.js,
content.js]` so the shared data globals load first in the same isolated world) AND it is
still injected **programmatically** by `background.js` (`scripting.executeScript` on every
`tabs.onUpdated`/`status:complete` http(s) page). The declared entry is the reliable path
— on iOS a non-persistent background event page can miss/defer `scripting.executeScript`,
which would drop BOTH the pill AND the in-page `revealArticle` unlock while leaving
background native-messaging (URL tracking / manual share) working; the declared script
runs like `annoyances.js` regardless. The programmatic call is a harmless fallback:
`content.js` self-guards with `window.__queueContentScriptRan`, so whichever injection
wins the race runs setup once and the other no-ops. **ITMS-90849
gotcha**: the manifest `description` must stay **≤ ~112 chars** — a 127-char description
failed App Store validation with the opaque code 90849 (NOT content_scripts/scripting, which
were red herrings).

Article flow:
1. content.js asks background `{type:"buttonContext"}`; background relays to the native handler,
   which returns the app's `SafariSuggestionMode` (`never` / `all` / `onlyLocked`, default
   `all`) from the App Group (`SafariSuggestionSettings`, key `safariSuggestionMode`).
2. If `never`, the host app doesn't handle articles, or the page isn't an article, or
   (`onlyLocked`) the page isn't locked, it does nothing. There are two article paths.
   On a **known** news/article host (`isKnownArticleHost` — see "Shared news-host list"
   below), positive article metadata (`pageDeclaresArticle`: `og:type=article`, or an
   `Article`/`NewsArticle`/`BlogPosting` JSON-LD node) makes it an article outright,
   mirroring the app's `NewsSites` fast-path; only a host page carrying **no** article
   declaration falls back to the structural index veto (so a publisher homepage still
   gets no pill). On an **unknown** host the index veto runs first and the DOM scorer
   (`looksLikeArticle`) decides. The index veto is: 4+ `<article>` elements, a whole-page
   link density above 0.5, or explicit landing/collection/search/site JSON-LD paired
   with at least five distinct headline-sized destination links.

   **The app has this veto too now.** `ListingPage` (LunaHTMLClassification) is the
   Swift twin of `looksLikeNonArticleIndex`, added because the pipeline had no index
   test at all: a page that got no pill here could still be offered by the recents
   tray and sent to the archive reader (`claudedocs/url-pipeline.md`).
   `SafariIndexVetoParityTests` runs one fixture set through both — the production
   `content.js` in a bare `WKWebView` (via `window.__lunaLooksLikeNonArticleIndex`)
   and `ListingPage` directly — and fails if they disagree, the same drift guard
   `ProductPageJSFixtureParityTests` gives the product detector. Only the HTML half
   is comparable: the Swift side adds a URL-only search-results shape, since it
   classifies URLs the extension only ever sees as a loaded document.

   **A page that declares an article is exempt from every purely STRUCTURAL veto, on
   every host.** The two shapes live in one shared `hasStructuralListingShape()` (4+
   `<article>`, link density > 0.5) which returns false outright for a declaring page,
   because neither shape says anything about a page's kind: real articles routinely embed
   a related-story `<article>` rail (Business Insider ships six; a Paris Review interview
   ships thirteen "more from this issue" cards) and go link-dense once metered. The
   exemption used to be gated on the known-news list, which left every declared article
   OFF that list vetoed by markup carrying no such meaning — a rail of cards is not a
   property of the host. `looksLikeArticle` carried its OWN copy of those two lines
   (which is why fixing the veto alone changed nothing on theparisreview.org) and now
   calls the shared helper, so they can't drift apart again. The same exemption covers
   the scorer's `input[type=password]` disqualifier: a document-wide password test is not
   "this page is a login form" — publishers ship an inline sign-in form in the site
   header (Paris Review carries two, one per breakpoint) and a metered page puts one
   under the teaser. A page's own LISTING declaration still vetoes even when it also
   claims to be an article, and on an unknown host the prose scorer still has to find
   real prose afterwards, so a thin metered teaser off the host list stays pill-less
   (`SafariArticleHeuristicTests.testUnknownHostWithThinTeaserIsNotArticle`,
   `testUnknownHostArticleWithCardRailAndHeaderSignInIsArticle`,
   `testUndeclaredPageWithCardRailAndSignInIsNotArticle`, `testSignInPageIsNotArticle`).

   A page is "locked" for `onlyLocked` when its host is a known
   hard-paywall site (`isKnownHardPaywallHost`) OR it shows paywall markers (`looksPaywalled`
   — a JS mirror of `PaywallDetector`: gate markers + `isAccessibleForFree` + `content_tier`).
3. Otherwise it injects a "Read in Luna" capsule button in the article tint (the
   Reader's periwinkle `#ADB5F6` — see "Colour" above). Tapping
   it opens `<ownScheme>://read?url=<encoded>` (`LunaDeepLink`) — the extension's own
   containing app.

**Shared news-host list (`isKnownArticleHost` / `isKnownHardPaywallHost`).** The main app
recognizes news/article sites by URL host alone — `afr.com` and ~450 others in
`NewsSites.hardPaywall` / `.free` (`LunaURLClassification`), matched by host suffix
(`KnownSite.matches`) with zero DOM inspection — which is why the app classifies a metered
site's truncated teaser as an article while a DOM-only scorer cannot. The extension shares
that exact data through the generated `LunaSafari/Resources/news_hosts.generated.js`
(`self.__LUNA_NEWS_HOSTS`), which `background.js` injects immediately before `content.js`.
`NewsSitesJSParityTests` regenerates it (`TEST_RUNNER_RECORD_NEWS_HOSTS=1`) from the Swift
arrays and, without that flag, fails the suite if the committed file drifts — so the two
sides can never disagree on which hosts are article/news sites. A known article host that
declares an article (`pageDeclaresArticle`) is an article outright — no prose score needed,
matching the app's fast path; a known host with no article declaration falls back to the
structural index veto, so a publisher's root or section page still does not get a reader
pill. What the list does NOT decide is whether publisher furniture can veto a declared
article: that exemption is host-independent (see the article flow above), so the list is
purely additive — it rescues thin teasers, it is not a prerequisite for being read as an
article. A known hard-paywall host also counts as "locked" for the `onlyLocked` mode. This
is the single generalized rule — no site is hardcoded in the extension; `afr.com` and
`businessinsider.com` are simply entries in the shared list.

**Shared platform-host list (`recognizedPlatformPage`).** `PlatformRecognizer`
(`LunaURLClassification`) is the single Swift source of truth for platform recognition
(X, Bluesky, Reddit, TikTok, Instagram, Facebook) — every real classification decision
in the app (ingest, media-download gating, paywall-bypass gating, pasteboard
suggestions) goes through it. The extension shares its host lists through the generated
`LunaSafari/Resources/platform_hosts.generated.js` (`self.__LUNA_PLATFORM_HOSTS`),
injected by `background.js` immediately before `content.js` (same slot as
`news_hosts.generated.js`). `PlatformHostsJSParityTests` regenerates it
(`TEST_RUNNER_RECORD_PLATFORM_HOSTS=1`) from `PlatformRecognizer.rules` and, without
that flag, fails the suite if the committed file drifts. Only the host lists are
generated data; the path-shape requirements content.js needs beyond a host match —
Bluesky's `/profile/<author>/post/<rkey>` shape (`blueskyPostID`), Reddit's post/gallery/
share-link gate (`currentRedditIsPost`, mirroring `PlatformRecognizer.reddit`'s
`recognizes`) — are hand-written JS mirroring the Swift structural checks, guarded by
`PlatformHostsJSFixtureParityTests`' URL-matrix comparison against `PlatformRecognizer`
directly (in a bare `WKWebView`, not just the raw host-list diff). Spotify, Apple Music,
and Apple Podcasts are NOT platforms — `ContentPlatform` has no such cases (see
`content-platforms.md`) — so content.js recognizes none of them; it used to invent all
three independently, which showed a "Download in Luna" pill the app could never act on.

**Article heuristic (`looksLikeArticle`).** The fallback prose scorer for pages that are not
rescued by the shared host list — a lightweight Readability-style scorer, JS-only, since it
only decides button visibility; the app re-classifies properly on save via `LunaIngest`. The
index/listing veto above runs before both the host fallback and this scorer.
- Hard negatives (any one disqualifies the page): `hasStructuralListingShape()` — 4+
  `<article>` elements (a teaser feed) or whole-page link density (all `<a>` text ÷
  `document.body.innerText`) above 0.5; a
  `docs`/`documentation`/`api`/`reference`/`sdk`/`changelog` first-or-second URL path
  segment, OR `<pre>`/`<code>` text outweighing the qualifying candidate text (see
  below); an `input[type=password]` (login/signup gates). **The structural pair and the
  password gate are skipped for a page that declares an article** — see the exemption
  under the article flow above; without it, publisher furniture (a card rail, a header
  sign-in form) disqualified real articles outright.
- Candidates: every `<p>`, plus the deduped parent of each `div > br` pattern
  (old-school/book-style pages with no `<p>` at all) — never a `<pre>`. Each is dropped
  if it's nested in an `<li>`, cheaply hidden (inline `display:none`/`visibility:hidden`,
  `hidden`, `aria-hidden="true"`), has its own link density above 0.2, or it (or one of
  its nearest 5 ancestors, stopping at `<body>`) has a class/id matching an UNLIKELY
  pattern (comment/sidebar/nav/promo/social/…) without also matching a POSITIVE one
  (article/content/main/story/…).
- Scoring: surviving candidates with `innerText.length >= 140` contribute
  `sqrt(len - 140)`; their lengths also roll up per `parentElement` to find
  `largestClusterShare` (the biggest single parent's share of all qualifying text).
- Verdict is two-tier: with strong evidence (`og:type=article`, a JSON-LD
  `Article`/`BlogPosting` node, a byline + `time[datetime]` pair, or a single
  `<article>` holding ≥60% of the qualifying text) the bar is `score > 20`; otherwise
  `score > 40 AND largestClusterShare >= 0.5` (rejects link-dense/teaser pages whose
  raw text total is large but scattered across many small siblings).
- SPA retry: if the initial check falls through to "not an article," a single
  `setTimeout` re-runs just the article branch (re-checking `onlyLocked`/
  `looksPaywalled` too) after 2500ms, for bodies that hydrate late.
- Testability: every top-level `browser.*` call is wrapped in
  `if (typeof browser !== "undefined")` so content.js can be evaluated standalone in a
  bare `WKWebView` (no extension host); it exposes `window.__lunaLooksLikeArticle` for
  exactly this. See `LunaTests/SafariArticleHeuristicTests.swift`.

**Per-app URL schemes.** Each app registers ONLY its own scheme — `luna://`
(the central Luna app), `lunareader://`
(Reader), `lunadownloader://` (Downloader), `lunapricetracker://` (Price Tracker) — via
`$(LUNA_URL_SCHEME)` in the shared `Luna/Info.plist`, a per-app-target build setting in
`project.pbxproj` (literal values: the schemes are mirrored as literals in `LunaDeepLink`
and content.js, so they deliberately do NOT derive from `LUNA_NAMESPACE`). A deep link
therefore opens exactly the app it names. `LunaDeepLink.articleURL(from:)` accepts any of
the four schemes (the OS only delivers what the running app registered);
`LunaDeepLink.ownScheme` reads the running bundle's registered scheme for links that must
reopen the current app (e.g. the Live Activity photos-permission action URL).

App side: `SceneDelegate.openReader` ingests the URL (`handleSavePress`) then centers its
saved card. A Safari/app-scheme handoff never opens the saved source URL in an in-app browser;
the only deep link that may launch web UI is the explicit `price-add-seller` route from the
share/action extensions. The "Locked Only" mode and the in-app paywall handling still share one
detector (`PaywallDetector`) whenever the user intentionally opens a reader card.

Downloader-platform flow:
1. content.js asks background `{type:"buttonContext"}`; background relays to the native
   handler, which returns the same suggestion mode plus:
   - `isDownloaderHost` — true only for the `*.downloader.safari` extension bundle.
   - `readerInstalled` / `downloaderInstalled` / `priceTrackerInstalled` — see
     "Installed-app detection" above.
2. Before article heuristics run, content.js recognizes Downloader-platform hosts (X,
   Bluesky, Reddit, TikTok, Instagram, Facebook) via `recognizedPlatformPage` — see
   "Shared platform-host list" below. These pages are never classified as articles by
   text length, even when a caption/comment body is long.
3. On a recognized platform URL, the button says "Download in Luna" — shown only when
   the host app handles media (Downloader / central Luna). The **in-page video player**
   (below) opens only after the user taps the pill and selects Play Video.
   The menu also keeps Open in Luna available independently of playback.
   The deep link `<ownScheme>://read?url=...`
   remains Reddit's pill action. An unplayable resolve leaves other pages alone.
4. **Static-image posts are not proactively suggested.** The Downloader still accepts
   those URLs if the user adds/saves them manually, but the Safari extension only shows
   the "Download in Luna" pill when a platform page is not a static-image post. Explicit
   video/player metadata, `<video>` nodes, and GIF/GIFV/video URLs are treated as
   downloadable/animated; preview-image-only posts are suppressed.
   **Instagram first requires a content permalink** (`currentInstagramIsPost`):
   `/p|reel|reels|tv/<shortcode>`, optionally prefixed by an author. A host match
   alone is not content: password-report/reset, login, challenge, inbox, profile,
   and feed pages must not earn a pill just because they lack photo metadata.
   They remain in the platform branch, so they cannot fall through to an article
   or product pill. This visibility gate leaves other hosts' text, price, and media
   checks unchanged, and keeps metadata-free post permalinks eligible while they
   hydrate. `SafariInstagramEligibilityTests` covers the full pill decision.
   **A video-only URL SHAPE outranks that heuristic** (`pathIsInherentlyVideo`,
   the `INHERENTLY_VIDEO_PATH_SEGMENTS` table): Instagram serves a reel with
   markup identical to a photo post — `og:type` is literally `article`, the only
   media meta is the JPG thumbnail, and no `og:video`/`twitter:player` appears
   anywhere in the document, its `<video>` being hydrated by script long after
   content.js runs — so the static-image signal matched and every reel lost its
   pill while the same link downloaded fine when shared in. `/reel/`, `/reels/`
   and `/tv/` (with a shortcode after them; a leading username segment is
   allowed, as Instagram's own `og:url` uses it) are video-only surfaces and skip
   the heuristics. Instagram `/p/` deliberately does NOT: it carries photos as
   well as videos, and there the static-image verdict is the right one. Since
   Instagram publishes no server-side video signal at all, a VIDEO under `/p/`
   remains suppressed — the only way to tell would be to re-check the DOM after
   hydration, which only Reddit does today.
5. **X requires an individual status and evidence from that status itself.**
   Central Luna's X plugin verifies the requested status ID in the resolved
   payload and uses only that status's assets. Its confirmed video/GIF offers
   Play Video even without a rendered tweet or timestamp; selecting that menu
   action opens the player. The per-plugin automatic-player opt-in can also open it
   as soon as those assets resolve. Static photos and ordinary
   short text do not open it; reply/quote videos cannot qualify the opened post.
   The plugin decision watches URL changes and rejects stale results.
   In standalone extensions, `handleXPage` gates built-in decisions before any
   pill or player can appear. Home, search, profiles, notifications and malformed status
   paths get neither control, with no article/product fallback. The opened
   `article[data-testid="tweet"]` is identified by its own timestamp permalink;
   quoted posts, replies, recommendations and page-wide metadata cannot provide
   its video or text evidence. Its own video/player earns the media pill with
   a Play Video menu action (unless disabled). Text over 280 Unicode code points,
   numbered threads, expanded-text controls and X Article bodies earn a reader
   pill, which opens Luna without presenting a player. Ordinary short text and
   photo-only tweets earn neither. Text handoffs use the thread resolver instead
   of capturing the surrounding conversation as article HTML.
   A 500ms X-only check handles delayed hydration and SPA navigation, removes
   stale controls and cleans up the old player.
   A dismissed player stays closed until Play Video is selected again. Existing
   app capability and suggestion/player settings still apply.
   `SafariXEligibilityTests` exercises these paths through the complete decision.
6. **Reddit is post-page + animated-media gated** (mirrors `PlatformRecognizer.reddit`, which
   now `recognizes:` only a post). The pill appears ONLY on an individual post permalink
   (`/comments/<id>`, `/r|user|u/<name>/comments/<id>`, `/gallery/<id>`, a
   `redd.it/<id>` short link, or Reddit's own app-native share link `/r/<sub>/s/<token>`,
   `currentRedditIsPost`) — never on the home feed, a subreddit listing, or a
   comment-history listing (a subreddit literally named "comments" is still a feed) —
   AND only when the post's primary content is animated image/video. `redditPostHasMedia()`
   qualifies on the server-rendered `<shreddit-post post-type="video|gif|gifv">`
   (disqualifying static `image`/`gallery` plus `text`/`link`/`poll`/`crosspost`),
   `og:video`/player metadata, GIF/GIFV/video URLs, or the old-reddit `#siteTable`
   row for `v.redd.it` / animated URLs. Static `i.redd.it` image posts do not show
   the pill. Because feeds must never get ANY pill, a reddit host that is not a post
   short-circuits `content.js` before plugin claims and product/article heuristics.
   New Reddit is a client-side-navigating SPA, so
   `content.js` retries on hydration (bounded) and runs a ~1s soft-nav watcher (reddit
   hosts only) that drops/re-adds the pill as the URL changes between feed and post.

### The in-page video player

On a media-handling host (central Luna / Downloader), a recognized media page
does not send the user to the app to watch what they are already looking at: an
overlay plays the post's video right there, with one Download button under it.

**It can be turned off, and off means the page is left alone.** Taking over a
media page uninvited is the point of the feature and exactly why it needs a
switch: Settings → Safari → "Play in Safari", in the two media apps only,
default ON. The app writes `safariVideoPlayerEnabled` into the App Group, the
appex reads that key by its own literal name — the app shell that writes it is
not package code either appex compiles — and answers
`videoPlayer` on the `buttonContext` reply, and `videoOverlayTargetFor` returns
the plain hand-off target when the answer is `false` — so the circular menu omits Play Video and keeps Open in Luna with its
plain deep link that stays in the app, and nothing opens over the page. **An absent key means
ON**: the player is the shipped behavior and a user who has never opened
Settings has written nothing, so no default is ever written anywhere.
`SafariMediaPillTests` covers both halves of the off state and
`SafariVideoOverlayContractTests` pins the key across all three processes.

**Automatic opening is opt-in per media plugin.** By default, recognizing a
media page only offers the Luna pill; its Play Video menu action opens the popup.
In Luna Reader, each media plugin has an **Open player automatically in Safari**
switch in Settings → Plugins → the plugin. The same switch is available during
file/paste import, each bundle member's review, and generated-draft review. It
starts off for new installations and existing installations without a saved choice.
Updates preserve the choice; deleting and reinstalling starts off again.

The preference is user-owned `PluginState.autoShowSafariPlayer`, separate from
plugin-authored settings. The Safari catalog includes it and its cache stamp
changes with the preference. Automatic presentation waits for successful ingest
and a playable video/GIF URL, using the producing plugin's preference if another
plugin declined or rewrote the URL. Audio-only and photo-only results cannot open
the video popup. The global suggestion and player off switches still apply.

Automatic opening runs once for a resolved page URL, including a fresh visit or
SPA navigation. Closing the popup leaves it closed on that page and keeps the pill
available for another Play Video selection. Resolving or opening the player does
not save anything or launch Luna; Open in Luna remains a separate handoff.

```
content.js (pill menu → Play Video)
  → runtime.sendMessage {type:"resolveMedia", url, title}
  → background.js relay → sendNativeMessage
  → SafariWebExtensionHandler: SocialMediaResolver().resolveAssets(for:)   ← the app's own resolver
      ├─ ResolvedMediaCache (App Group)  ← the FULL [MediaAsset]
      └─ reply {assets:[{url, kind, thumbnailURL?}]}  ← only what a <video> can stream
  → content.js opens the popup and sets <video src> if a playable asset exists
```

**Shape.** A dimmed, blurred fixed backdrop (tap to close); a panel at
`calc(100vw - 24px)` capped at 640px, near the full width and **only as tall as
its contents**; an X at the top left; the stage; a full-width Download button
beneath, filled with the media kind's tint (see "Colour" above). Built the same way the pill and the setup confirmation are — plain
elements, every style assigned through `applyStyle` (CSSOM property assignment,
so a page's `style-src` CSP can't strip it), all text via `createTextNode`,
`<div role="button">` rather than `<button>`, `z-index: 2147483647`, idempotent
by element id. **There is no Share button**: the thing worth sharing is the video
file, which does not exist until it has been downloaded — sharing happens in the
app afterwards.

**The popup's HEIGHT is the clip's, clamped at both ends.** A 9:16 reel in a 16:9
letterbox is mostly black bars, so the stage takes the media's own aspect ratio —
but it never goes *below* the 16:9 it opens at (a wide clip gets exactly the panel
that shipped; the opening shape is a floor, not a starting point) and never past
what is on screen. The stage is the only part of the panel whose size ever
changes; the rest (padding, header, button) is measured at run time and is what
the ceiling subtracts, so a wrapped label or a large accessibility font is already
accounted for.

The clamp is taken from **`window.visualViewport`, and this is the whole subtlety
of the feature**. Both obvious answers are wrong: `100vh`/`100dvh` is the *large*
viewport (laid out as though Safari's toolbars were retracted), and
`position: fixed` is laid out against that same box — so the backdrop's own height
is no better an answer than `100vh`. A panel sized by either runs under the
address bar on a real device while every simulator test still passes.
`visualViewport` is the one thing that reports the box that is on screen right
now, so the backdrop is pinned to it (`top`/`height` from `visualViewport
.offsetTop`/`.height`, `bottom: auto`) and the flex centring inside it is then
centring in what the user can actually see. The safe-area insets are subtracted on
top of that, as the backdrop's PADDING (`calc(14px + env(safe-area-inset-top))`
and the bottom equivalent): they describe the unsafe part of exactly that box, and
resolve to 0 on any page that isn't `viewport-fit=cover`. A toolbar collapsing, a
rotation or a pinch re-runs both (`visualViewport`'s `scroll` moves the backdrop,
`resize` also re-clamps the stage).

**The aspect ratio comes from the media, and the panel tries to know it before
anything streams.** Two kinds of source, and they are not equal: an ANSWER (the
media's own size) always beats a GUESS (something the page implied), and a guess
may only replace another guess. In arrival order:

| when | source | authority |
| --- | --- | --- |
| panel construction | the page's `og:video:width`/`height` or `twitter:player:*` | guess |
| panel construction | any other `<video>` already on the page reporting an intrinsic size | guess |
| panel construction | the page's `og:image:width`/`height` — the post's COVER, not the clip | guess |
| the resolve reply | `MediaAsset.declaredPixelSize`, read from the asset URL | answer |
| the poster decodes | the poster image's `naturalWidth`/`naturalHeight` | guess |
| stream readiness | the element's `videoWidth`/`videoHeight` | answer |

The resolve leg is the one that made the difference: several platforms name the
rendition in the CDN path (X serves `…/vid/avc1/720x1280/…`), and reading it
costs nothing and lands a whole network round trip before `loadedmetadata`. It
is read in **LunaMediaResolve**, next to `isDirectlyPlayable` and for the same
reason — the handler is an adapter and parses nothing — and rides the reply as
`width`/`height`. The cover and poster guesses exist for Instagram, which
declares no video whatsoever and whose cover is generated at the clip's own
aspect; being guesses, they can never overwrite what the stream reports.

`preload="metadata"` is only advisory on iOS, so content.js explicitly calls
`load()` after insertion and rereads the intrinsic size on `loadedmetadata`,
`loadeddata`, `canplay`, `durationchange`, and `playing`; a Play or Download tap
is never the first opportunity to size the panel.

**A size is applied without animation only while the panel is still ARRIVING**
(the first 700ms, `PLAYER_INSTANT_SIZING_MS`). That used to be "the first size",
which assumed the first size is always early — and on a platform that declares
nothing anywhere, iOS can withhold the element's metadata until the Play tap, at
which point an unanimated resize is the panel snapping under the user's thumb.
Everything after the arrival window settles instead.
`SafariVideoOverlayTests`' shape section pins all of it, and
`SafariVideoOverlayContractTests.testTheHeightIsClampedToTheVisualViewport` pins
the one part no rendering test can (a bare `WKWebView` has no browser chrome to
be wrong about).

**Why the resolve happens before the user needs to tap play.** The overlay opens
in a loading state and sets `src` when the answer arrives, so the play tap on the
native controls is a genuine user gesture driving playback directly — which is
what lets it play unmuted inline.

A Safari → Luna → Safari bounce can reconstruct the content-script DOM even
though the tab never left its page. The native handler reuses that page's existing
fresh `ResolvedMediaCache` entry for ten minutes, so the replacement player gets
its source immediately and runs the same sizing path again. It does not persist a
panel size; the size is always re-derived from the live media element.

**The Download hand-off: why an app launch at all, and what it is allowed to
cost.** ActivityKit only ever shows an activity the APP's own process requested
(`Activity.request`), and a Safari web extension cannot request one — so a
download that reports progress on the Lock Screen cannot be started by the appex,
however much of it the appex has already resolved. That is the whole reason the
page navigates to `<scheme>://resolvedmedia?ret=safari` instead of the extension
simply downloading. The launch therefore does exactly four things and nothing
else:

1. **Persist the save.** `PendingResolvedMediaDownloads.drain` reserves the
   save row synchronously — the same `reserveSaveAttempt` that is the
   sync half of an ordinary save press — before anything that can fail or take
   time. It is what survives if the user never comes back, and it gives the
   download job the row's identity instead of leaving a `SavedMediaStore` record
   under a random UUID with no row beside it. In the same breath it OWES the
   row's metadata (`PendingIngestCompletions.owe`, LunaStorage) and — whenever
   the record carries that metadata, which is the normal case — pays the debt
   from the record instead of fetching. See "Finishing the save" below.
2. **Start the transfer** from the assets the extension already resolved
   (`startResultWithResolvedAssets`).
3. **Request the Live Activity** — the point of the exercise.
4. **Leave.** Asset-size preflight continues under the same short app
   background-execution lease every media download uses; once the named
   background `URLSession` task is registered the system owns the transfer.
5. **Finish anything the record could not answer for itself**, in the
   background, with the user already back in Safari.

The app's own UI never gets a turn: the `resolvedmedia` route holds the launch
splash (`AppLaunchTransition.holdForHandoff`), so the visit reads as one launch
image rather than a flash of a deck, and the hold retires when the scene
backgrounds or after 4s if the return never happens.

Then `UIApplication.shared.open` on the **original https URL** — never the
canonicalized save URL. iOS has no "return to the previous app" API, so this
opens the default browser at that page; the tab the pill was tapped in never
navigated away (a custom-scheme navigation doesn't replace the document), so in
practice the user comes back to Safari with that page in front of them, usually
in a new tab.

A failure is not a reason to strand someone in an app whose UI says nothing about
this download, so every outcome that reports itself through a Live Activity —
started, already downloaded, deferred to Wi-Fi, refused, failed with a message —
returns to Safari. Only a drain that produced nothing anywhere keeps them here.

The queued record carries a one-minute copy of the return intent
(`returnToSourceUntil`) because launch/foreground recovery can consume the queue
before `openURLContexts` is delivered. A lifecycle drain does **not** act on that
marker — it REMEMBERS the URL for the deep link that has not landed yet
(`PendingResolvedMediaReturnPolicy` decides which, `PendingResolvedMediaDownloads`
holds the memory). Bouncing on a fresh marker alone also fired when the user
opened the app from the Home Screen seconds after a Download tap, which is the
one launch nobody asked to leave.

**Finishing the save: the metadata came with the record.** The row the hand-off
reserves starts `.pending` — no title, no kind. Leaving it that way until the next
launch/foreground `ingestAllPending` sweep would put a blank item in the deck for
however long it takes the user to open the app, which is exactly what a hand-off
that goes straight back to Safari is supposed to avoid. There are two ways it gets
finished, and the normal one costs no network at all:

- **The record already knows.** The appex had to resolve this post to render the
  in-page player, and it queues what it learned beside the assets. So
  `persistSave` finishes the row from the record itself
  (`completeFromHandoff` → the same `savePlatformMetadata` a metadata pass would
  write): the title the extension sent, plus `platform`/`platformItemID` from
  `PlatformRecognizer`, which is pure URL parsing, plus the CREATOR the page
  stated (below). No second round trip for an answer the app was handed, and the
  row is complete before the transfer starts. Skipping the classifying pipeline
  is safe HERE only because a queued record always carries playable assets
  (`PendingResolvedMediaStore.append` refuses an assetless one), so the URL is a
  video post — never one of the long-form X posts that read as articles.
  The row THUMBNAIL is the one field still left to the download: a thumbnail
  needs image BYTES, and the transfer fetches that poster for its own card
  anyway.
- **The record does not know** — the resolve had not finished when Download was
  pressed, or the URL matches no platform rule. Then the row stays owed and the
  app finishes it ITSELF, in the background, with the user already on the page.

The debt is the mechanism behind both. The reservation and the DEBT are written
together (`PendingIngestCompletions.owe`, LunaStorage, App-Group backed, 3-day
lifetime) before anything that can fail or take time — that is the recoverable
state — and completing from the record simply settles it in the same breath.
Otherwise, once the bounce has happened the drain posts `requestRun()`, and
`BackgroundIngestCompletion` (LunaSaves — this is why the debt lives one
tier down in LunaStorage: the media module cannot name `SavesIngestor`)
runs the ordinary non-interactive ingest per owed row, each under its own
`BackgroundExecutionLease`, ended as soon as that row reaches a verdict. That
pass finds the transfer already running rather than starting a second one.

**When the granted window expires mid-ingest**, the lease's `onExpiration`
cancels the ingest at the one safe point (`SavesIngestor.ingest` checks
`Task.isCancelled` after the pipeline, before it persists anything): nothing is
written, the row stays `.pending`, and the debt stays queued with its attempt
count bumped. It resumes with no user action at the next wake — the background
`URLSession` running this very download wakes the process when it finishes, and
a launch works the queue too. `ingestAllPending` is unchanged and is still the
net for a process that was killed outright; it is just no longer what the
normal path depends on.

**The page's own CSP governs the media load**, so this only ever plays a
same-platform asset — and every platform we resolve allows its own CDN
(instagram.com allows `*.cdninstagram.com` in `media-src`, x.com allows
`*.twimg.com`, tiktok.com's `default-src` covers `*.tiktokcdn*.com`, youtube.com
ships no `media-src` at all).

**The page's own player is paused while the overlay is up.** Every platform this
pill appears on autoplays its own video, and an overlay does not stop it — the
user would hear two soundtracks. The overlay pauses exactly the `<video>`s that
were playing when it opened and resumes those on dismiss; one the user had
already paused stays paused. The user may request the panel before the page's
own player exists, so that pause cannot be a one-shot sweep: a capture-phase
`play` listener on the document (`play` does not bubble) pauses — and remembers —
anything outside the panel that starts playing for as long as the panel is up.
This also catches a reel that hydrates and starts playing after the requested
overlay has opened.

**Failed playback leaves the page clear.** An empty or rejected resolve,
the handler's 20s budget, or the JS 25s backstop never displays the popup.
A CSP refusal or expired CDN URL that raises a `video` `error` event keeps
the popup visible with a playback failure message and Open in Luna action.
The circle remains available for a later Play Video retry after closing it.

**Reddit keeps exactly today's treatment** — the plain pill, navigating into the
app — and does not enter the overlay path (`evaluateRedditPage` keeps building
`downloadTargetFor` before plugins can claim the page). Reddit hosts video and
audio as two independent DASH streams. A browser handed the video URL plays it
silently; muxing is the download pipeline's job (`MediaMuxer`). This is expressed twice, deliberately:
as the routing above, and as `MediaAsset.isDirectlyPlayable` in LunaMediaResolve
(no separate audio track, not a still), which the handler filters its reply
through — so the extension never names a platform to get this right.

**Download.** The page never holds a `[MediaAsset]`: it says
`{type:"queueResolvedDownload", url}`, and the handler promotes its own cached
record — the **full** asset set, including a split audio stream the player could
not use — into `PendingResolvedMediaStore`. The page then navigates
`<scheme>://resolvedmedia?ret=safari`, a payload-free link exactly like
`rescue`. `SceneDelegate.route` drains via `KindWiring.drainPendingResolvedMedia`
→ `PendingResolvedMediaDownloads.drain` (LunaMediaDownload) →
`LiveMediaDownloadManager.startWithResolvedAssets`, then bounces back to Safari
through the same `SafariReturnPolicy` a media pill save uses. The drain also runs
at launch and on foreground, because an appex-initiated app open can silently
fail; Reader and Price Tracker answer the same deep link with a no-op (their
handler gates `resolveMedia` on `hostHandlesMedia`, so nothing can ever queue for
them). Store lifetimes: the cache is 1 hour / 12 entries (CDN URLs expire
anyway), the pending queue is 3 days with take-semantics.

Product-page flow:
1. content.js mirrors `ProductPageDetector` (`looksLikeProductPage`). The declarative
   evidence (score threshold, OpenGraph/price names, product and listing URL shapes,
   cart phrases, and rating markers) has one Swift source of truth in
   `ProductPageRules.swift`; `product_rules.generated.js` carries those exact values
   into Safari. `ProductPageRulesJSParityTests` fails if the generated artifact is
   stale, while `ProductPageJSFixtureParityTests` runs representative markup through
   both production classifiers to catch control-flow drift. It fires only
   for a SINGLE primary product (a related/recommended rail is fine), never on a
   search / category grid showing several products at equal primacy:
   - **Listing-URL veto** (`urlIsMultiProductListing`, mirrors
     `ProductPageDetector.urlIsMultiProductListing`): a search/browse/category/deals
     URL (Amazon `/s?k=…`, `/b`, `/gp/bestsellers`; eBay `/sch`; generic `/search`,
     `/category`, `/collections`, or a `?k=`/`?q=`/`?query=` search param) is a
     multi-product listing and is rejected up front, whatever per-card furniture it
     carries. This is the fix for the "Track in Luna" pill wrongly appearing on
     Amazon search results.
   - Tier 1 — a JSON-LD `Product` offer price / OpenGraph `product:price` meta /
     microdata `itemprop=price` is decisive alone.
   - Tier 2 — ≥2 combinable retail signals (og:type=product, add-to-cart affordance,
     rating signal, retail URL shape) catch a legitimate single product page that has
     no Tier-1 markup. The listing-URL veto already excludes multi-product grids, so
     Tier 2 stays a standalone classifier. The Swift detector's embedded-app-state-JSON
     price signal is deliberately not mirrored (visibility heuristic only; the app
     re-classifies on save).
   Checked after the platform check and BEFORE the article heuristics, so a wordy
   retail page never shows "Read in Luna".
2. On a product page the button says "Track in Luna" — shown only when the host app
   handles products (Price Tracker / central Luna), deep-linking
   `<ownScheme>://read?url=<source>` with `captureContent: true`. Before deciding which pill(s) to show, `content.js`
   extracts a passive product SNAPSHOT and sends it (see "Passive product snapshots"
   below); the reply decides whether Track shows at all. A product tap saves a compact
   synthetic JSON-LD document built from that snapshot, not the whole rendered DOM:
   current Amazon pages can exceed the 1.5 MB native-message ceiling, and refetching
   them outside Safari is routinely bot-walled.

### Passive product snapshots + the "Was $X on <date>" history pill

Every time a product-handling extension (Price Tracker / central Luna) sees a product
page, `extractProductSnapshot()` (next to `looksLikeProductPage`) pulls `{name, price,
currency, keyed identifiers, imageURL, canonical URL}` from the SAME structured tiers the
classifier already checked — JSON-LD `Product`/offer, OpenGraph `product:price:*`, or
microdata. Amazon is the deliberate retailer-specific tier: its rendered buy box,
storefront currency, details table, ASIN and primary-image block supply the same
mandatory metadata even though Amazon publishes no JSON-LD Product/OG price and often
no OG image. Other pages with no structured price still yield no snapshot.
Identifiers are keyed (`gtin`, `mpn`, `sku`, `productID`, `retailerItemID`, `brand`),
never flattened, so matching scope rules (an ASIN only matches `amazon.*`, an SKU only
the same host, …) stay applicable downstream. The canonical URL strips the same
tracking params (`utm_*`, `gclid`, `srsltid`, `ref`, Amazon's `tag`) `content.js`
already knows about from `GoogleShoppingProductParser`.

One message, `{type: "productSnapshot", snapshot}`, does BOTH jobs in a single round
trip: the native handler (gated `hostHandlesProducts`) validates and PERSISTS the
observation through `LunaStorage.ProductSnapshotStore` — the SAME store the app,
the share extension and the action extension write, not a Safari-local copy
(`saves.sqlite`'s `product_snapshots` and `product_snapshot_keys` tables,
deduped by (canonical url, day), pruned past 365 days / 5000 records;
see `claudedocs/price-tracking.md`'s "Product snapshots"). Then it ANSWERS the
history-pill query by matching the page against (a) the user's own price trackers,
read straight out of `saves.sqlite` via `SavesStore.activePriceTrackers()` — this
appex reaches `LunaStorage` through its kit and holds the App Group
entitlement, so there is no mirror file and nothing to regenerate — and (b) the observations whose keyed
SQLite rows share one of this page's identifiers, using the SAME precedence
`SnapshotMatcher` uses app-side (GTIN → retailer-id/host-family → mpn+brand →
sku+host → canonical URL; no fuzzy name — a name is not an identifier), through
`LunaPriceCompare.ProductPageMatching`, which is also where the tracker's
matcher-shaped projection `PriceHistoryIndexEntry` lives. `LunaSafari
/SharedProductMatching.swift` is now only the reduction to a pill's one line;
the projection exposes only the last 365 days of tracked history to both this
path and `ComparableSellerFinder`, from its one shared retention constant.
`SharedProductMatchingParityTests` runs one fixture matrix through both matchers.
The reply is
`{hasHistory, isTracked, amount, currency, day}`: `isTracked` skips the Track pill
entirely (`renderProductPills`); `hasHistory` — the lowest matched price strictly
BELOW the page's current price, same currency only, ties broken by earliest date —
shows a second, **non-interactive** (`pointer-events: none`) pill, `Was $79.99 on
1/12/25`, stacked above Track when unsaved, alone when already tracked, absent
entirely when tracked with no cheaper history. Observations are NEVER saves: no
save row, no scheduled refresh, no alert — they exist to seed a tracker's
history at the moment it is CREATED (`claudedocs/price-tracking.md`) and to answer
this query. There is no background sweep folding them into existing trackers; the
read happens once, on the save path.
Two capture details that were bugs first: the validator SANITIZES the raw
price text the meta/microdata tiers send (`"$1,299.00"` used to fail
`Decimal(string:)` and drop the whole record, silently), and the suggestion mode
`"never"` silences PILLS only — `offerLunaButton` still records the passive
observation through `recordProductSnapshotSilently` (the mode was never about the
price record).

### The alternative-seller pill ("$59.00 at Acme")

A second message on the same product pages, `{type: "comparableSellers", snapshot}`,
asks the one question the history pill cannot: **is this cheaper somewhere else right
now?** It is deliberately a SECOND round trip rather than a rider on `productSnapshot`
— that reply is answered from local SQLite rows and is instant, while this one may take
seconds, and a page should not wait to learn what Luna already knows.

```
content.js (after the productSnapshot reply)  → spinner pill + Track pill
  → runtime.sendMessage {type:"comparableSellers", snapshot}
  → background.js relay → sendNativeMessage
  → SafariWebExtensionHandler → ComparableSellerFinder.answer(forPageSnapshot:)
      ├─ 1. the tracker rows + the snapshot tables, <24h                    ← no network
      ├─ 2. else SellerFanOut(.constrained) over URLSession                 ← LunaPriceCompare
      │      └─ results written back via ProductSnapshotStore.record
      └─ reply {found, price, currency, sellerName, url}
  → content.js fills the pill in place — found / "No better price found" /
    "Unable to find better prices" — all three replace the spinner in its slot
```

Natively (`LunaSafari/ComparableSellerFinder.swift`, gated `hostHandlesProducts`) it
runs two legs in order:

1. **What is already stored.** The user's own tracker rows and the
   passive snapshot rows, matched to this page by `ProductPageMatching`'s tiers.
   Costs no network, and after one visit to a rival's page it is usually enough.
2. **A constrained fan-out**, only if leg 1 has nothing: `SellerFanOut` with
   `.constrained` (6 candidate retailers, 3 results, no web-search layer, **no
   name-only matches**), fetched with a bare ephemeral `URLSession` carrying
   `WebFetchConstants.safariUserAgent` and its byte cap — `LunaPriceCompare`
   depends on no fetch tier at all, and the engine takes its fetching injected
   precisely so this environment exists. A page declaring **no GTIN and no MPN skips this leg
   entirely**: with name-only matching off, the run could only end in refusals after
   spending 15s and six retailers' bandwidth. Everything it fetches is written back
   through `ProductSnapshotStore.record` — a fan-out result IS an observation — so it
   prunes with everything else and feeds the "Was $X" pill on the next visit.

`FreshComparablePrices` (LunaPriceCompare) is the whole decision, and all four of its
conditions are refusals: **>24h stale** (the pill claims a price is better *now*, and
a year of snapshot material cannot support that), **a different currency** (Luna has
no FX source anywhere — see the unpopulated `PriceDaySnapshot.fxRate`), **not strictly
cheaper** than the page, or **the page's own retailer**. Ties break on the registrable
domain so the same inputs never name two different shops. An index point records a
DAY, not an instant, so it is dated to that day's UTC start — which makes "fresh"
exactly "recorded today", since today's start is always under 24h ago and yesterday's
never is.

Budgets nest: the fan-out's `.constrained` 15s sits inside the finder's 18s, which
sits inside the handler's 20s, which sits inside the page's 25s backstop. Only a dead
appex reaches the outermost one.

In the page, `beginSellerLookup` puts up a spinner pill (a pulsing dot via the Web
Animations API — no stylesheet injected into someone else's document) in the SAME slot
the history pill would take, plus the Track pill, which is not waiting on anything.
`finishSellerLookup` then fills that pill in place with one of THREE terminal states —
the pill never just vanishes:

- **found** — `<price> at <Seller>`, `role="button"`, `pointer-events: auto`, the
  destination on a `data-luna-seller-url` attribute so the tap reads what was
  rendered;
- **empty** (`"No better price found"`) — the search COMPLETED and found nothing
  cheaper (`{found: false}`, or a found answer with no URL to send the tap to);
- **failed** (`"Unable to find better prices"`) — the LOOKUP itself died: the
  relay's catch (`{found: false, failed: true}` — only the catch sets `failed`, which
  is what keeps the two non-found states distinguishable), a thrown request, or the
  page's 25s backstop.

The two non-found states are informational (`pointer-events: none`) and KEEP the
slot, so the history pill is not rendered behind them — the seller pill and the
history pill never coexist: both speak about this product's price, and only one can
be the more useful thing to say. The Track pill was never waiting on the lookup and
is already on the page. One lookup per page, its flag set before any DOM work.
`ProductHistoryPillRenderTests` drives all of it through the shared
`SafariJSTestHarness` web view.

### Return to Safari for in-page video downloads

The pill menu's Open in Luna action stays in Luna for every kind. Only the
in-page player's resolved download requests `ret=safari`. Legacy media `read`
links carrying the flag remain supported. Once
`SavesIngestor.handleSavePress` returns and the download has started, the Live
Activity is up, and `SceneDelegate` decides via the pure
`SafariReturnPolicy.shouldReturn` (LunaURLClassification) whether to reopen the original https page —
`UIApplication.shared.open`, never a private `x-safari-https://`-style scheme, and
never the `URLUnwrapper`-resolved URL. A failed or unsupported save keeps the user in
the app to see the error surface. Article and product saves also remain in Luna:
their reader and Price Tracker cards are the destination. The policy rejects a return
flag for either kind as defense in depth for stale deep links. Known limitation: the
media bounce opens the user's DEFAULT browser (Safari unless changed) and typically a
NEW tab, not the tab the pill was tapped from — there's no supported "return to the
previous app" API.

Paywall unlock + toast:
- The native handler answers `bypassEnabled` true only for article-handling hosts
  (Reader and the central Luna app) — unlocking is article handling, so the
  Downloader / Price Tracker extensions never enable the declarative Referer
  ruleset (background.js) or the in-page overlay cleanup (content.js
  `revealArticle`). No user preference.
- `revealArticle`'s cleanup is structure/attribute-driven, not a site list: besides the
  named overlay selectors it removes generic component-driven walls (`[data-component-type*=paywall]`,
  `pw-modal`/`paywall-backdrop`/`registration-wall`-style containers, `[id*=paywall]`) and
  un-clamps any element that STILL holds substantial prose but is inline-clamped with a
  genuine "faded teaser" signature — a `max-height` limit AND a visual fade
  (`mask-image`/`linear-gradient`/`filter:blur`); bare `overflow:hidden` or a bare
  `max-height` is ubiquitous layout styling and is deliberately NOT matched (force-
  revealing those rewrote a complex SPA's own layout containers and blanked NYT — the
  un-clamp now clears only the clamp/fade properties, never height/display/visibility).
  Every removal is `articleChars`-guarded — a node holding the real story is REVEALED,
  never deleted. This dismantles a metered wall that overlays/clamps the body (e.g.
  Business Insider's `pw-modal-backdrop` + `inline-backup-paywall` + clamped
  `[data-content-container]`) in Safari itself. It cannot restore body text a site
  DELETES client-side; that case still relies on the pill → in-app reader (which
  re-extracts the body from the server HTML). Note the network `blockers` ruleset only
  helps when the wall's metering script sits at a URL the rule matches — sites that
  bundle metering into their main app JS (BI now does) can't be blocked without breaking
  hydration, so the DOM cleanup is the durable path there.
- **Do not blame the block rules for a blank page.** Twice now a blank NYT tab was
  diagnosed as "the per-site block rules break hydration on a site whose unlock also
  needs `useragentCustom`, so don't emit them" (45589c52, reverted; then 5b2085ec, also
  reverted). Both were wrong: the blank was `annoyances.js` putting `display:none` on
  `<body>` (see the annoyance section above), and neither `content.js` nor the `blockers`
  ruleset was involved — bisected in a real WKWebView against the live article. The
  rules earn their keep on exactly this site: NYT ships the FULL article body in its
  embedded client state (verified — 16 `ParagraphBlock` nodes, ~4.6k chars) and its
  metering JS truncates the RENDER to the first 7 paragraphs plus a subscribe pitch. So
  blocking `nytimes.com/meter.js`, `svc/onsite-messaging/query` and `mwcm.nyt.com/*.js`
  is what lets the rest render in Safari — and dropping those rules truncates what the
  "Read in Luna" pill captures, which the app then accepts as a readable body (a trusted
  prefetch clears the 1200-char threshold without the paywall re-check), i.e. a
  truncated in-app article. Re-verify against the live site before touching them again.
- **A wall that redirects has nothing to reveal — so leave the page.** Some publishers
  don't overlay a wall on the article; they server-side redirect to their own subscribe
  page (News Corp Australia: `…/subscribe/news/1/?dest=<article>`), so Safari's address
  bar shows the interstitial and the article is not in the DOM at all. Before the
  cleanup runs, `escapeSubscribeInterstitial` navigates to the article the interstitial
  itself names, with an `?amp` flag (`withAMPFlag`, the same transform as Swift's
  `AMPQueryBypass.ampQueryURL` — those sites serve the AMP rendering un-metered, and
  the `blockers` ruleset already kills `amp-subscriptions-*.js` on them). It is
  deliberately narrow, because it MOVES the user: only on a known news host (the shared
  `__LUNA_NEWS_HOSTS` list — no new site table), only on a SUBSCRIBE-family path (never
  sign-in / register / checkout, where hopping to a `?next=` target would abandon
  something the user started), only to a same-site absolute http(s) target that isn't
  itself an interstitial (the open-redirect guard, mirroring
  `NewsAggregatorUnwrapper.interstitialTarget`), and once per destination per tab via
  `sessionStorage` so a site that bounces straight back can't ping-pong.
  `location.replace`, so Back returns where the user came from. Target sources: a
  `dest=`-style param, else `og:url` with `og:type=article`. Test hooks:
  `window.__lunaSubscribeInterstitialTarget` / `__lunaWithAMPFlag`
  (`SafariSubscribeInterstitialTests`, in a bare WKWebView).
- **AMP subscriber gating.** `revealArticle` also unhides `amp-subscriptions` content:
  such a document ships the story AND the pitch and lets the runtime pick after load,
  so `[subscriptions-section="content"]` has the attribute removed in place while the
  gate nodes (any other `subscriptions-section` value, `[amp-access-hide]`) are
  removed. Mirrors `AMPQueryBypass.extractableHTML` (Swift, silent tier) and upstream's
  `amp_unhide_subscr_section`; removing a real gate counts as an unlock for the toast.
- When a reveal actually unlocks something (page had paywall markers, or the cleanup
  removed/revealed a paywall node — the generic UNHIDE class sweep doesn't count),
  content.js shows a brief "Unlocked with Luna" toast: a capsule in the article tint,
  centered
  above the button's corner (bottom ≈84px + safe area, so the two never overlap),
  fading out after ~3s. The "Read in Luna" button still appears independently.

The setting lives in Settings → Shortcut & Safari ("Read in Luna Button" on Reader,
"Download Button" on Downloader, and "Track in Luna Button" on Price Tracker — a
3-segment control), alongside the media apps' "Play in Safari" toggle (the in-page
player's off switch, above). That screen is offered to any app that has something
on it: an article app (the pill's mode), a media app (the player), or any device
that can set up the Action Button shortcut. **Nothing about the extension is version gated** — `nativeMessaging`
needs no particular iOS, so the pills, the unlocking, and the recent-URL history the util
card offers run everywhere Luna does. On a device with no Action Button shortcut to set up
(`ShortcutSettingsScreen.deviceHasShortcutSetup`: iOS 27 AND Action Button hardware) this
screen keeps only the Safari-button setting and renames itself "Safari"; the shortcut,
On-Screen URLs and Double Save sections are hidden, since all three are behaviors OF that
shortcut. `background.js` relays
`buttonContext`/`buttonMode`; content scripts can't call `sendNativeMessage` directly.

## Enabling (simulator/device)

Settings → Apps → Safari → Extensions → Luna → enable + allow all websites. Verify via Luna app Settings screen ("Safari extension status" shows last tracked URL).
