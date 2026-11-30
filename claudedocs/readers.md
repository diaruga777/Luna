# Readers

> **Location: `LunaReaderUI`/`LunaReaderEngine`** — the entire reader stack
> lives in these SwiftPM library targets, linked by the `Luna` (main app),
> `LunaShare` (share extension), and `LunaAction` targets alike, so the
> share-sheet reader is the EXACT same code. The reader stack is free of
> CloudKit: the main-app
> social/CloudKit share stack
> (`AppReaderProviders`/`SendToFriendSheet`/`ReaderShareSheet`) stays main-app-only
> and is injected via `ReaderShareProviding`
> (`LunaReaderUI/ReaderProviders.swift`). The share extension passes a nil provider;
> the action extension injects a lightweight `LunaReaderUI/ExtensionReaderShareProvider`
> (friend-share via the App Group queue, no CloudKit) so its reader has a working
> share button/footer. SwiftSoup is linked to both extension
> targets too (they ingest the shared URL via `ArticleFetcher` + `ArticleExtractor`).
> `LunaModels` holds the models/helpers the reader stack needs: `ArticleContent`,
> `LunaDeepLink`, `NonTextualContent`.

TWO reading modes for extracted articles, with read-aloud, nested inline readers, and position memory. Hosted by `LunaReaderUI/ReaderViewController.swift` — a container with a segmented switcher (icons via `LunaDesignSystem/ReaderModeIcons`: `doc.richtext` for the extracted scroll reader / `forward.fill` for RSVP speed reading / a latitude-longitude `globe` for Original) plus a **separate audio toggle** that turns read-aloud on/off for whichever mode is showing. At the Reader card root, the switcher occupies the bottom-center only while card chrome is dismissed, replacing the mini carousel with a short translation + fade; standalone and extension hosts retain their own inline/nav placement. The retired standalone **chunk-highlight ("highlight") mode now lives as the RSVP reader's "Phrases" sub-mode** (see below); a persisted `.highlight` reader mode resolves to RSVP opened in Phrases (`ReaderViewController.opensRSVPInPhrases`, one-shot; `ReaderSettings.lastReaderMode` also maps the legacy value). A third **Original** segment (a locally saved `.webarchive` snapshot or an imported source document) is appended **only when the save actually has one** — `availableModes = baseModes + (SavesStore.hasOriginalSource(for:) ? [.original] : [])`. Saves with no real web page (mail/email imports — no web archive AND no source file) therefore never show Original. It persists `lastReaderMode` per article AND globally (`ReaderSettings.lastReaderMode`) — a new article with no per-article preference opens in the global last-used mode. Changing mode/audio replaces the active child directly. RabbitHole layers create and attach only the selected reader child; switching modes removes that child and installs the requested one without keeping hidden reader views in the hierarchy. Scroll readers begin their full-content load as soon as they become visible. Tracks read state (marks `.opened` on open; children call back `onFinishedReading` → `.read`). Scroll mode (including Reader cards in Luna Core) requires an explicit bottom pull: the completion lane says “Pull up to mark read,” changes to “Release to mark read” after 72pt of native rubber-band overscroll beyond the adjusted bottom inset, and completes only on release. Merely reaching the bottom, restoring a position, or bouncing after a fling never marks read. Retreating below the threshold or cancelling the drag cancels the action; progressive-prefix content cannot arm it. UIKit owns the scrolling resistance and spring-back, including for short articles via `alwaysBounceVertical`. For read articles (including reopened ones), another pull changes the pill to “Pull up to mark unread,” then “Release to mark unread” at the same threshold. Releasing an armed pull marks the article unread and clears pending or completed archive markers; an insufficient, retreated, or cancelled pull restores the “Read” pill. At rest, read articles retain the completion pill. VoiceOver can activate the current pull prompt to mark read or unread. RSVP and read-aloud completion remain unchanged. Completion never dismisses the reader: it visibly draws a trait-aware check into a persistent interactive Liquid Glass “Read” pill below scroll content or in RSVP’s link-pill lane. On tap — and automatically after a beat the first time per app install — the pill expands to “Sent to archive,” then collapses back without disappearing. Completion persists `pendingArchiveAt`; the card remains active for the foreground session, then the Reader app promotes that timestamp to `archivedAt` on background, or during the next cold launch after a force-quit. Scrolling/paging back does not retract a completion. A **floating glass share button** (bottom-right) lifts to clear that mode's footer (`floatingShareBottomInset(for:audioOn:)` — scroll mode only reserves room when read-aloud is on; RSVP is not in that table at all, it hangs off the speed reader's own controls — see "the speed reader's vertical layout" below), and fades out while the end-of-article share footer is scrolled into view (`ScrollReaderViewController.onShareFooterVisibilityChanged`), fading back in otherwise.

**Position carry-over across mode switches** (`ReaderPositionTracking` protocol, `ReaderProviders.swift`): before tearing the outgoing child down, the host reads its `currentReadingWordIndex` and passes it as `resumeWordIndex` to the next child. Scroll plain-mode's reported index is **gated so opening/closing alone never moves the carried position** — the bug was recomputing `firstFullyVisibleWordIndex` on every switch, which drifted the index even when the user did nothing. The decision is a PURE, unit-tested function (`ReaderResumePositionResolver.reportedWordIndex(resumeIndex:scrolledPastThreshold:firstFullyVisibleIndex:)`, `LunaModels/ReaderResumePositionResolver.swift`): the scroll reader records the content offset at open and reports the freshly-computed first FULLY-visible word (`firstFullyVisibleWordIndex` — first line not clipped by the top edge) ONLY if the user scrolled past a threshold (`scrolledPastThresholdPoints = 44pt` from the open offset); else it returns the incoming `resumeWordIndex` UNCHANGED (a no-op). (Active read-aloud / chunk playback still reports the live playback word. A FRESH open with no carried index — straight from the list — has no position to protect, so it reports the first-visible word so the first switch resumes correctly.) Entering scroll mode scrolls the carried word to 25% from the top (`scrollWord(_:toFractionFromTop:)`, clamped, no overscroll). Highlight/audio start playback at the word (follow-scroll centers it). RSVP reports/accepts its `currentIndex`. First open (no switch) keeps the persisted defaults (lastScrollOffset / lastWordIndex). Tests: `ReaderResumePositionResolverTests`.

**Both readers keep a column on a wide screen.** The scroll reader caps its prose
at `LunaLayout.readableWidth` (680pt), centered. RSVP needed more than a cap: its
focal column was a fraction of the VIEW, so on an iPad it flung the fixation point
a third of a metre from where the eye was resting, and the surrounding prose spread
past what one fixation can take in — which is the entire premise of the mode.
Everything in RSVP now lays out inside one centered `contentColumn` (capped at
600pt): the focal/ORP column, the phrase panel, the context labels, and the link
pill. Inside a carousel card neither cap ever binds, because the card is already
narrower than both.

**Audio session (PiP-safe)**: the silent speed readers NEVER instantiate a speech synthesizer or touch `AVAudioSession` (instantiating `AVSpeechSynthesizer` can interrupt Picture-in-Picture). RSVP's synthesizer is `lazy` (read-aloud only); `.playback` is activated only when read-aloud actually plays, and deactivated with `.notifyOthersOnDeactivation` on pause/exit (in both RSVP and `SpeechController`) so other audio/PiP RESUMES.

- **Scroll**: plain scrolling text (audio off) or read-aloud word-follow (audio on).
- **RSVP** (`LunaReaderUI/RSVPViewController.swift`): a centered speed reader with a **Words/Phrases sub-segmented control** sitting just below the top-level switcher (`subModeControl`, persisted in `ReaderSettings.rsvpMode`). Both sub-modes share the focal-word index (switching keeps your place), the scrubber / ±25-word skip / ±25 wpm controls, and read-aloud.
  - **Words**: the classic one-word-at-a-time display on the focal column with the ORP letter tinted inside a compact focus reticule, and word-length-aware timing (`RSVPEngine`). Context shows only while paused. During timed playback the final word receives its full display interval before completion. Opening a fresh, single-word or single-phrase article leaves it unread.
  - **Phrases**: a whole phrase shown over **two lines** in a glass reticule panel (`GlassStyle.focusPanel()`) in a **smaller proportional font** (`makePhraseFont`), with the surrounding prose **always visible above and below and updating as the phrase advances**. Phrase grouping + per-phrase timing come from `LunaReaderEngine/ChunkPlanner.swift` driven by `LunaReaderEngine/ReadingHeuristics.swift` (best-practice chunking: break at sentence/clause boundaries and before phrase-starting prepositions/conjunctions, never end a chunk on a determiner/preposition; dwell longer on long/complex/numeric words, skim function words). With read-aloud on, whole sentences are spoken and the **currently-spoken word is highlighted within the displayed phrase** (the phrase follows the speech word-to-word).
  - **Eye tracking**: an opt-in toggle in the reader's top-left corner pauses the SILENT speed reader when your gaze leaves the focal word (or the screen), with a dwell tolerance that shrinks the further the gaze travelled. Off by default; suppressed while read-aloud is on; overridden by pressing play while looking away. See `claudedocs/eye-tracking.md`.

The Reader carousel gives every card a stable title region using the normal 30pt
reader-title font and the saved page's asynchronously cached favicon (a globe while
loading). Scroll and Original/web-archive modes keep their title in the scroll
view's top content-inset region while chrome is dismissed. With chrome present,
the fixed card header always shows, regardless of scroll offset. The handoff uses
one moving banner/icon/glyph presentation between the pinned and scrolling positions,
including fractional and small nonzero offsets; the live copies stay hidden until
it finishes. Continued scrolling moves the travelling copy with the passage.
Fully offscreen endpoints stop just outside the clip so deep reading offsets keep
the same visible animation duration. RSVP and library previews use the fixed card header. An
offset within that title region is normalized to zero when Scroll or Original persists,
so reopening shows the title in full instead of restoring a clipped fragment. That
canonical zero is converted back to UIKit's inset-relative top offset on restore
(`-adjustedContentInset.top`); applying it as raw zero would hide the title again.
Hiding Scroll chrome widens the card and extends its viewport to the screen's top,
so neither text nor the scrolling masthead is clipped by a reserved header band.
Embedded RabbitHole layers fill that host viewport without adding another window
safe-area frame inset; standalone readers retain their own safe-area layout.
Scroll-driven changes keep the text and title column fixed for the displayed passage, then widen incoming lines gradually;
tap-driven changes may wrap the wider title to a different height.
The tap's TextKit transition resolves that destination inset up front and aligns
the passage near the viewport center. Both copies'
backgrounds begin at the card's top edge,
while the favicon is vertically centered against one-, two-, or three-line titles.
The host applies that stable inset when each card controller is constructed, including
an off-window card staged for a ±2 scrubber eclipse, so its title is already present
with final geometry before it crosses onto the screen. The card's bounds are the
authoritative width for both copies: the nested scroll view can retain a provisional
screen-wide width for one parent layout pass, but that stale width must never reach
the visible title or change its line breaks after first paint.
**A title too long for the three-line cap is never truncated away — and is shrunk
before it is split.** `ReaderTitleOverflow.fit` (LunaReaderUI) sweeps nine type sizes
from the nominal 30pt down to 80% of it (`defaultMinimumScale`) and stops at the
LARGEST one whose whole headline wraps inside the cap, so a title that overruns by a
word simply comes down a notch instead of breaking across two type sizes, and a title
is never shrunk further than it has to be. Only a headline that overruns even at the
80% floor spills: the part past the cap is split off at its wrap point
(`ReaderTitleOverflow.split` — CoreText line ranges, so the break is never mid-word)
**at that smallest size**, so the head carries as much of the headline as the cap can
hold, and the remainder is shown directly below the title in smaller 17pt type, led by
an ellipsis, as the headline's continuation rather than a second one. Both copies fit
at the same card-derived width, so they stay pixel-identical and the handoff above
still changes nothing onscreen; the header simply grows, and the reader's top content
inset with it. Because the label's own font is the shrunken one, the sweep always
starts from a separately held nominal font (`baseTitleFont`) — running it against the
label would compound the shrink on every re-layout. VoiceOver still reads the whole
headline as one label.
RSVP has no scroll surface, so its pinned title stays visible through immersion and
its layout never changes. `ReaderHostFactory(includesArticleTitle: false)` still
suppresses the scroll reader's old attributed-string title to avoid a third copy.
Fullscreen, share-extension, and non-carousel readers keep the original inline title.

Reader and Downloader carousel cards share the same restrained glass rim: a 1.5pt
effect ring with a 0.5pt low-contrast highlight. On a portrait phone-shaped host,
the first 100pt of downward article travel progressively dismisses the chrome.
The card, masthead, deck and surrounding controls share a paused animator.
Reversing a partial drag retraces it. Releasing settles to the nearer endpoint.
A tap during that settle reverses the running animation. Pulling past the title
and releasing the rubber band leaves the chrome visible.
After dismissal, upward travel restores chrome over the final 100pt to the top.
A drag can also reverse while the previous text column is still visible.
Momentum also tracks the top band and settles if the scroll stops inside it. At the bottom, a
drag waits for release to restore the card and keep the article end in view.
The last half-viewport, capped at a quarter of the scroll range, remains
reserved for the bottom restore. Layout compensation is excluded from travel.
Tests: `ScrollDirectionImmersionTrackerTests`.

**Wide Scroll can open from a tap or a vertical reading gesture on a rail card.**
Once expanded, iPad and wider-than-tall hosts keep chrome dismissed while scrolling;
a plain tap restores the rail. Compact portrait phones retain their directional
scroll behavior. RSVP keeps its play/pause chrome behavior, and Original/web mode
does not gain text width expansion.

Dismissing Scroll chrome expands the card to the safe width, with a 16pt outer
inset on wide windows and no extra outer inset on compact windows. Wide rail
cards also take the unused space above their previews. Restoring chrome returns
the selected article to the rail or the compact deck. Scroll-driven changes preserve the character ranges and column widths of lines
already in view, together with the prefix above them. The following four lines
ease toward the destination's readable width. These fragment widths
are fixed while scrolling. Reversing a dismissal keeps the displayed lines at
their current widths until card chrome is back, then returns to the card column.
New lines enter at their final horizontal position. On compact phones, when the
laid-out article exceeds twelve viewport heights, a scroll dismissal keeps the
existing text column centered as the card grows. This avoids typesetting the
whole document during a gesture. Returning to the card releases the fixed width.
`ScrollStableTextContainer` uses a binary lookup over the captured prefix, so deep
reading positions do not require a linear scan for each new line. Short-lived
line views preserve existing text through the card's animation, then drawing
returns to live TextKit. Selection, links, attachments, accessibility and WordMap
continue to use the same layout.
The live canvas can remain wider than a contracting card to avoid UITextView
shifting its drawing origin; incoming lines are centered at the actual card's
readable width. The final centered canvas is established before the card's
animation, so live incoming lines cannot inherit the card edge's horizontal
motion. Its pan recognizer stays on the full card viewport. A real window
resize releases this policy and anchors the passage. The scrolling masthead keeps
its existing text geometry during scroll-driven changes.
Both masthead copies render their banner at the chrome-less card width and a fixed
height derived from the resting header; only the surrounding crop changes with
chrome. The image is revealed without rescaling or moving horizontally. Tap reflow
uses a separate fixed-size banner canvas and moves individual CoreText title glyphs
between their fitted positions, including headline overflow and sender metadata.
Header glyph presentations inherit their source visibility, so an invisible
fixed header cannot reappear during viewport preparation.
Taps release the preserved lines and use `TextViewportReflowTransition`, which
builds a second TextKit layout for the destination width before the 0.32s transition,
chooses the offset that minimizes vertical glyph travel with extra weight near
the viewport center, and temporarily animates per-glyph images. The offset
accounts for the card's movement on screen. A retained canvas also reflows when
its width already matches the destination but its line policy differs. Every glyph
whose old→new path intersects the viewport translates to its real destination;
clipping follows the card's rounded viewport. Reduce Motion skips the glyph overlays.
Tests: `ArticleCardsChromeTests`, `ReaderHeaderGlyphTransitionTests`,
`ArticleTextRendererProgressiveTests`, `ScrollDirectionImmersionTrackerTests`, and
`CardCarouselExpandedImmersionTests` cover title wrapping, fixed banner geometry,
incoming widths from both edges, gradual boundary retirement, stationary animation
frames, non-space scripts, tap reflow after scrolling, and live resizing.

Original mode applies the same stable top content inset directly to its WKWebView.
Archive **capture** enables content JavaScript and waits for the DOM/CSS/font/layout
signature to settle, because some publishers install their layout from deferred
scripts. Capture uses Luna's generic junk blocker, generic paywall cleanup, bundled
per-site cleanup, and per-host metering-script rules.

**The archive is captured from the HTML that produced the reader, and only ever from
that.** Ingestion writes the resolver's winning HTML to
`OriginalArchives/<id>-reader-source.html` (`SavesStore.saveReaderSourceHTML`,
excluded from backups, deleted the moment its `.webarchive` exists) BEFORE starting the
up-to-20s capture, so a surface that dies mid-flight still leaves the right capture
input behind — the share extension always dies, and `backfillMissingWebArchives` picks
the file up on the next app launch. A LIVE navigation is reserved for a save with no
recorded source at all (legacy rows; the Safari text-only action snapshot, which carries
no HTML); it is NOT a fallback for a failed capture. That fallback was the bug: whenever
the reader content came from a bypass the live page is a DIFFERENT document — the Paris
Review's Steinbeck interview reads out of a 49k-character pre-paywall Wayback snapshot
while the live page serves a 12k teaser under an un-dismissible subscribe card (598KB of
real article vs a 17MB archive of the wall) — so a live capture produced an "original"
the user never read and could not get past. With no archive at all, Original falls back
to the styled `ArticleContent` snapshot, which IS the version that drove the reader. The
archive.today reader records its extracted snapshot the same way, in case its own
web-view capture fails.
The generic WebKit CSS only targets structural wall containers—not arbitrary
`paywall` classes, because Condé Nast uses that class on the readable article
paragraphs themselves. DOM cleanup observes late child insertion for the full page
lifetime so a hydrated paywall cannot replace the article after first paint.
Archive capture keeps the post-layout DOM and injected CSS but strips publisher
`script` elements/resources, frames, inline event handlers, meta refreshes, and CSP
before persistence. Replay applies the same sanitization in memory to legacy archives,
adds a structural-wall/contrast safety stylesheet, and runs with content JavaScript
disabled in a non-persistent web session. It also verifies that the archive contains
the article that Luna extracted and checks the rendered article typography after load.
That content check (`WebArchiveSanitizer.containsReadableArticle`) is CONTIGUOUS, not a
word-set overlap: a metered teaser IS the article's opening, and prose reuses vocabulary
heavily enough that the Paris Review live capture — holding the first 28% of a
5,000-word interview — matched 68% of the distinct words sampled from the interview's
END, so the old "42% of the first 240 words appear somewhere" gate accepted it. Instead
it takes 48-character verbatim probes from blocks spread evenly across the whole saved
article (first block to last, inclusive) and requires ≥60% present; the same two
archives score 8/8 and 1/8. Matching compares letters and digits with all separators
dropped, so a `<br>` or `&nbsp;` the two sides serialize differently cannot fail an
identical passage. This also repairs items saved before the capture fix: an existing
archive of a wall simply stops being shown.
An absent, unsafe, content-mismatched, or visibly unstyled archive is replaced by a
self-contained HTML snapshot built from the saved `ArticleContent` (including local
images and links), with a no-network/no-script CSP and explicit light/dark palettes.
Original mode therefore never loads the live publisher URL and cannot flash readable
content before a paywall takes over.
A layer restored with `.original` compares the actually mounted child (rather than
mistaking the restored mode value for an already-mounted reader), so a cold launch
loads the saved web archive immediately without requiring a mode round trip.

The scroll reader (`ScrollReaderViewController`) backs Scroll only via `init(audioEnabled:)`: audio → `SpeechController`; else plain. The footer routes play/pause/skip/speed to the speech engine.

## Adaptive article layout

Reader opts into `CardCarouselMetrics.readerGrid` at window widths of 700pt or
more. In portrait tablet windows, two complete columns fit across two rows.
The previews scroll horizontally with native deceleration and keep their selection
and scale as they move.
Previews use plain rounded surfaces without the glass rim. The duplicate
thumbnail strip is hidden, and the top controls sit at the window edges.
Only visible columns and a small buffer are mounted, even in large libraries.

Tapping plain preview content or scrolling vertically on it selects that article
and expands it into the available reading area. Links, selection, and controls
retain their own actions. Dismissing the reading view returns the article to its
original row and preserves the library's exact horizontal position. Empty space
between previews has no tap action. Narrow windows retain the single-card deck.

Dismissed Scroll cards now use the full safe width on compact iPhone windows,
with the text view's own 20pt margin. Wide windows retain 16pt outside the card
and a maximum 680pt text column. In expanded Scroll mode, when the side margin
has room for the favicon, the headline aligns with the first glyph of the byline
and body. The banner still spans the viewport. Tap-driven expansion and contraction use
the TextKit glyph transition. Scroll-driven changes preserve the visible lines while
incoming text adopts the new width.
The same character stays at its reading height during a live window resize;
Reduce Motion restores that anchor without creating animated glyph views.

Layout follows the window's bounds, horizontal size class, and asymmetric safe
areas. A regular-width inner display can show the two-row grid from 560pt of
usable width; compact phone windows still use one card. Reader's card area and
floating controls respect each horizontal safe-area inset independently.

### iPhone Duo

Build Reader with Xcode 27.1 / iOS 27.1 to opt into Duo's full display area.
`ReaderDisplayLayout` queries UIKit's active division and occlusion reserved
regions. The reading-mode control chooses the nearest unobstructed position,
avoiding the fold, camera, and Settings/Share buttons. Scrolling article content
remains continuous across the fold, following Apple's guidance for articles.
Geometry is recalculated on layout and size-class changes. UIKit's module-version
and runtime availability guards preserve builds with stable Xcode 26.2.

The Duo simulator runtime is iOS 27.1 (24A94401). Tests cover regular-width
inner displays, compact windows, asymmetric insets, vertical and horizontal
folds, camera collisions, and returning to a flat display. Lune is unchanged.

Validation: Xcode 27.1 builds and launches Reader on the iPhone Duo simulator;
23 focused geometry, text reflow, and wide-reader expansion tests pass there.
The stable Xcode 26.2 build also passes. Simulator pose controls were unavailable
while the host Mac was locked, so inner-display/fold geometry is verified by
tests; the outer display was inspected in a simulator screenshot.
Current iOS 26.2 validation: 88 of 89 focused tests pass. The remaining
`testCrossKindEclipseIntoReaderRevealsATitleCopy` failure also reproduces on unchanged
`main` (`c0b9803b7`), before reaching its title assertions. Tap expansion/contraction
and directional scrolling were also checked in the simulator.

## Scroll reader (+ split-web link handling)

HTML article saves preserve explicit line breaks within paragraphs and quotes. A
standalone horizontal rule becomes a short divider in Scroll mode, and an explicit
blank line between blocks adds space. Scroll also renders bold markup and explicit
relative text enlargement using the selected reader font. The converter reads
markup and supported inline font declarations. Publisher stylesheet margins and
pseudo-elements such as `::first-letter` require the Original view when available.
The formatting is stored with the extracted blocks, so older saves need fresh
extraction to pick it up.

- `LunaReaderUI/ScrollReaderViewController.swift` — full-screen `UITextView`, serif type, attributed text from `ArticleTextRenderer`. Link taps intercepted via `textView(_:primaryActionFor:defaultAction:)` → opens the split instead of Safari. Bolt button → RSVP.
- `LunaReaderUI/ArticleTextRenderer.swift` — blocks → `NSAttributedString` (title, headings, quotes, bullets, `.link` attributes from stored UTF-16 ranges).
- `LunaReaderUI/SplitWebOverlayViewController.swift` is the nested reader card.
  Link activation resolves the link glyph/pill center and runs
  a real custom UIKit presentation driven by `InlineReaderEclipseScene`: a black circle
  expands from that point while a second
  reader-sized black surface fades in below and translates upward. Its corona and
  diamond-ring flare meet at the center of the incoming reader's content edge, below
  the tabs. The flare and rounded-card corona reuse the exact public root-carousel
  visuals and keyframe timing. Only after totality does the already-laid-out
  new page fade in and the covered reader's tab spring upward from behind the front
  card; existing tabs animate to their new positions and widths at the same time.
  Dismissal and nested pops run that choreography in reverse: content and
  the newest tab sink into totality before the eclipse drops and contracts back to the
  source link. Reduce Motion uses a short ordered crossfade.
- The hidden-bar child `UINavigationController` still owns the linked-page stack.
  Every embedded Scroll/RSVP link reports its source point through
  `onLinkActivatedAtPoint`, so every depth uses the same eclipse rather than a stock
  navigation push. `InlineReaderPageViewController` keeps the existing cached article
  probe, themed-web fallback, and reader-mode switching, and now reports extracted or
  WebKit titles for tab updates.
- **On a wide screen a nested reader is a second CARD, not a tab.**
  `InlineReaderPlacement` decides, and every reader that can activate a link routes
  through one `InlineReaderOpener` — three copies of that decision is how a
  phone-only behaviour survives onto an iPad. `.overlay` is everything below, and
  is unchanged. `.column` (offered by a host with room for two columns; on the
  deck, `ArticleCardsViewController.hasRoomForColumn`) slides the outer card into
  the left column — restoring its card chrome and resting footprint rather than
  leaving it immersed — and pops the linked page as its own card on the right,
  where its nested layers keep stacking. The left card keeps every touch: scroll
  it, and a link tapped in it joins the RIGHT card's stack
  (`inlineReaderPushIntoOpenColumn`) instead of opening a third card. Closing the
  right card returns the left one to center.
  - A column is a **child** of its host, not a modal. A presentation container is
    a full-screen view that swallows every touch outside the presented frame —
    exactly the touches the card next door needs. `InlineReaderEclipseScene`
    already ran against any container, so the same eclipse plays either way
    (`animateColumnAppearance` / `animateColumnDismissal`).
  - Both columns are the same card: the left one is MOVED, never resized, so the
    right column is derived from it by one offset. The paired layout is offered
    only when two aspect-fit cards fit without shrinking the root card.
  - A column carries its OWN controls — one floating glass bar inside its card's
    bottom edge with close, the mode switcher, read-aloud and share. The deck's
    screen-level pill row belongs to the card next door, which is still being
    read, and read-aloud in particular has to be reachable on both cards for the
    exclusivity rule below to mean anything. The bar sits at the BOTTOM because
    the top of a reader is where the first line is.
  - **Two columns, one moving word** (`ReaderPlaybackArbiter`). Read-aloud was
    already exclusive — every in-app voice goes through the single
    `AudioPlaybackCenter`, which plays one item at a time. The silent speed
    reader's word timer is per-instance, so paired columns would both march, and a
    silent column would keep marching while the other was spoken. RSVP claims on
    both of its play paths, the scroll reader on both of its read-aloud paths, and
    the holder is asked to stop whichever engine it is actually running. It only
    ENFORCES while paired (`isPaired`, set by the deck): Luna deliberately keeps
    read-aloud going when you navigate away, so an unconditional rule would
    silence a backgrounded article the moment you opened another card.
  - While paired, the deck refuses to immerse, page or scrub, and the archive
    tray refuses to open — a paired layout IS the surfaced state. A rotation that leaves
    the screen too narrow for two columns closes the column rather than stranding
    it half off screen. Covered by `InlineReaderColumnTests` and
    `ReaderPlaybackArbiterTests`.
- The inline surface has no Close, Save, or duplicate mode control. Its only local
  chrome is the ancestor-tab strip outside and above the reader card, inset on both
  sides by the card's 22pt corner radius. Each system-background tab (white in light,
  black in dark) has a Liquid Glass top/side rim with deeply rounded top corners and
  square bottom corners hidden behind the front card. Deeper tabs overlap ancestors.
  Tabs hug their favicon/title content while room remains, share width when constrained,
  then become horizontally scrollable at the favicon minimum and initially align to the
  rightmost content. Tabs
  preserve their button instances while metadata changes so in-flight favicon fetches
  are not cancelled. Each contains an asynchronously fetched favicon (with a visible
  globe badge while it loads) plus a truncating title; when squeezed to
  the minimum, the title hides and the favicon remains. Selecting a tab unwinds to that
  reader (the outermost tab dismisses the overlay). `InlineReaderTabMetrics` is the
  pure, unit-tested fit/scroll sizing policy.
- `ReaderChromeControlling` lets the fixed outer reader chrome retarget itself to the
  innermost inline page. The exact same segmented control and audio button stay in place;
  they switch the inline page's Scroll/RSVP/Original mode and read-aloud state, then return
  to the outer reader on dismissal. The same share button targets the innermost URL/title.
  The modal stays inside the root card's resting footprint: its tabs consume the top
  42 points, and its `CarouselCardView` begins below them with its height shortened by
  the same amount. Its presentation frame always comes from the carousel's resting-card
  geometry, never the live outer card bounds that extend to the screen bottom during
  immersion. This leaves the persistent controls unobstructed while the immersed
  outer card remains visible below through a very light blur when it is scrollable.
  Scroll and Original/Web pages use a host-managed horizon-point indicator at the
  inline card's trailing edge; the root card host retakes its indicator from the
  presentation controller's completed-dismissal callback (not the short-lived animator).
  The root card's horizon indicator moves to the screen's safe trailing edge when
  card chrome is dismissed and stays visible between scrolls. The portion above
  the dot uses a slightly wider, stronger Luna tint to show reading progress,
  including restored positions and live reflow. Returning to card chrome restores
  the scroll-triggered fade. RSVP and content that fits without scrolling have
  no indicator.
  `InlineReaderEclipseScene.sceneFrame` clips both directions to the card content edge,
  never the tabs. Inline scrolling has normal rubber-banding and never dismisses a reader.
- The old split snapshots/peek views are no longer created. The outgoing live reader
  remains underneath a custom presentation controller that deliberately retains it,
  and its scroll position is restored on dismissal.
  When the reader is still embedded in the root card carousel, link activation also
  calls the same carousel immersion path as scrolling down, fading the side cards,
  rims, and scrub strip in step with the opening eclipse. Animation work is limited
  to pre-laid-out views, transforms, opacity, and a tiny drawn flare; favicon and
  extraction network work stays asynchronous. Simulator-only "Split High"/"Split Low"
  buttons still exercise high/low source origins.
  After the reverse eclipse, a root scroll reader already at its top, or a paused root
  RSVP reader, also surfaces the carousel back into card view. That carousel chrome
  restoration now begins with the reverse eclipse (and reverses if UIKit cancels the
  dismissal); the completed-dismissal callback remains responsible for committing the
  stable chrome target and other state-machine cleanup.

## RSVP reader (ReadMaxx-style) — Words + Phrases sub-modes

- `LunaReaderEngine/RSVPEngine.swift` — pure logic, unit-tested. Tokenizes blocks into `RSVPWord`s (the shared word space both sub-modes index). Hyphenated compounds always become separate RSVP frames (`well-being` → `well-`, `being`), leaving the hyphen only on the preceding fragment; unhyphenated tokens longer than the 15-character focal-column budget are hard-wrapped separately. ORP index by length: 1→0, 2–5→1, 6–9→2, 10+→3. `duration(at:wpm:)` (Words timing) = 60/wpm × length factor (≤5: 1.0, 6–9: 1.3, 10+: 1.6) × pause factor (paragraph end 2.5, sentence end 1.8, clause `,;:` 1.3). The engine precomputes suffix timing weights so `remainingDuration(from:wpm:)` returns the exact Words-mode estimate in O(1).
- `LunaReaderEngine/ChunkPlanner.swift` + `LunaReaderEngine/ReadingHeuristics.swift` — pure, unit-tested phrase engine driving the **Phrases** sub-mode (no `WordMap`/NSRange — it builds directly from the `RSVPEngine` word stream). `ChunkPlanner.chunks(words:)` groups words into phrases (≤5 words / ≤30 chars, never ending on a determiner/preposition, breaking before phrase starters and at clause/sentence ends); `duration(for:wpm:)` weights per-word time by `ReadingHeuristics.difficultyFactor` (function words 0.6, long/≥4-syllable 1.35–1.7, numeric ≥1.4) plus a punctuation pause, floored at `minimumDisplay` (0.28s) so phrases stay legible at high WPM. `ReadingHeuristics` holds the function-word sets (binders / phrase-starters), a vowel-group syllable estimate, and the difficulty model.
- `LunaReaderUI/RSVPViewController.swift` — hosts both sub-modes (`subModeControl`, default from `ReaderSettings.rsvpMode`). **Words**: word positioned so the ORP letter (tinted in the reading accent) sits on a fixed focal column (40% width), inside two three-character-wide hairlines that fade accent → gray → transparent (`GlassStyle.rsvpFocusReticule()`, `layoutFocusReticule`); context shows only while paused. Two 3pt inward ticks point from the lines toward the glyph, but no vertical line crosses behind it. **Phrases**: the chunk's words shown over two lines (`phraseLabel`, `numberOfLines = 2`, smaller proportional font, shrink-to-fit safety net) behind a glass `phrasePanel` (`GlassStyle.focusPanel()`), with `previousContextLabel`/`nextContextLabel` ALWAYS visible and re-filled on every advance (excluding the words in the focus panel); with audio on, `willSpeakRangeOfSpeechString` advances the displayed phrase to follow the spoken word and tints that word. Shared across both: tap = play/pause; scrubber (accent tint, pauses while scrubbing) — scrubbing/skip snap to the containing phrase in Phrases; **±25-word skip buttons**; ±25 wpm buttons (persisted via `ReaderSettings.baseWPM`, 100–900, default 300); the play/pause control pins both its layout and glass background to a true 60×60 circle; a locale-aware short time-remaining + WPM status (`5m 8s · 300 wpm`) that recalculates on speed and position changes from each sub-mode's real timing schedule; light haptic at sentence/paragraph ends; resume via `SavedItem.lastWordIndex` saved on pause/close.
  - **Skip = ±25 words, playback-state-preserving** (`skip(by:)`): target = `RSVPEngine.skipTarget(currentIndex:by:wordCount:)` (pure, clamped to `0…lastWord`, unit-tested for both ends / ±25 / short / empty docs). It captures `wasPlaying`, tears down the active engine (WPM timer in silent mode, synthesizer in read-aloud mode) WITHOUT flipping the play/pause glyph, seeks (`currentIndex` + displayed word + scrubber + status), then restores the exact prior state — resumes from the new word (`scheduleNext`/`speakCurrentSentence`) if it was playing, stays paused otherwise. Never toggles play/pause, never restarts from the beginning, never desyncs the displayed word from the engine; the audio session is left untouched so read-aloud resumes seamlessly.

### Link-hold mini RSVP preview

Long-pressing an inline link in Scroll, or the current link pill in RSVP, opens
`LunaReaderUI/LinkRSVPPreview.swift`: a compact glass RSVP reader that exists only for
the lifetime of that finger unless locked. It appears and starts playback immediately
on the press, finger stationary — the interaction's delegate makes every ordinary
non-pan recognizer sharing the touch (including the host carousel's long-press) require
the link-only press's failure, so none can recognize mid-hold and cancel the preview;
pans stay independent so a drag that starts on a link still scrolls. The carousel does
not install `UIContextMenuInteraction` on card ancestors: its private stationary
touch-duration driver can gate action delivery for a descendant long press until the
finger moves. Card menus instead use the carousel's ordinary long-press recognizer and
programmatically present `UIEditMenuInteraction`, preserving Archive/Delete and media
menus without delaying the link preview. A small glass capsule
floats above the card with an up chevron and "More actions", signalling the drag-up
menu; it hides while the menu is up and once the card locks. It resolves the linked
article from the saved item, preload cache, or a fresh extraction. Playback begins with the complete page title
(`Resuming: <title>` when its word index is nonzero) held for at least 1.4 seconds, then
continues at the saved position. The focus region is permanently two lines high; only the
title uses both lines, shrinking and finally ellipsizing if necessary, so switching to the
single-line ORP word display never changes popover geometry. Its entrance mirrors a
system long-press context-menu preview: the backdrop eases in while the card and its
action hint fade, scale, and lift toward rest with a tightly damped spring directed away
from the held point.

The hold gesture is a single state machine (`LinkRSVPPreviewGesturePolicy`, unit-tested in
`LinkRSVPPreviewGesturePolicyTests`): horizontal movement beyond a 24pt dead zone scales
playback continuously from half to double the saved WPM without changing
`ReaderSettings.baseWPM`; dragging fully left pauses and reveals the preceding/following
word context. The card prefers an anchor 38pt above the held finger, falling below it only
when the top safe area leaves insufficient room. The initial hold uses the system-style
medium link haptic; both vertical directions produce three very-soft, increasing ticks near
their threshold and one medium confirmation tick on crossing it. 56pt down arms a low-alpha
lock and releasing keeps the preview open until an outside tap; the lock fades while the card
grows a glass chin containing play/pause, ±25 WPM, ±25-word skip, and read-aloud controls.
56pt up pauses playback and fades in the one canonical link menu
(Share Link / Copy Link / Open Link); Open Link uses the Safari compass icon and hands the
URL to the system browser outside Luna. The menu supports drag-to-highlight and
release-to-select; its ORIGIN is owned exclusively by `positionMenu` (anchored to the
press's start point, overlapping the card) — `viewDidLayoutSubviews` sets only its size,
because any layout-derived default origin visibly teleported the menu above the card
whenever a layout pass landed while it was up or still fading out. Moving
back below the upward threshold fades the menu out and resumes. Normal release saves the
current token index and dismisses. Saved links write their regular `lastWordIndex` and clear
the stale scroll offset; unsaved links use a bounded App-Group URL→word map in
`ReaderSettings`, so they also resume across preview sessions. The Scroll reader suppresses
its former duplicated UIKit link menu; its plain-text sentence-selection hold is unchanged.
- `Luna/Settings/ReaderSettings.swift` — base WPM in standard defaults (also adjustable in Settings screen slider).

### Highlight, copy, share (plain-text selection)

A hold on plain text in the scroll reader selects the whole enclosing SENTENCE, not the
word UIKit would give you, and the selection callout carries a **Share** action ahead of
the system's own items. Both COPY and SHARE emit the same payload —
`ScrollReaderViewController.makeHighlightShareText`: the trimmed quote in literal double
quotes, a blank line, then the item's URL (a save with no real web URL — an imported
document, a synthetic scheme — sends the bare quote, since there is nothing to cite).
Two mechanics are worth knowing before touching this:

- **Copy is intercepted at the text view, not in the menu.** `QuotingTextView` (LunaReaderUI)
  overrides `copy(_:)`, which is where the callout's Copy, ⌘C and the accessibility action
  all converge — so one override covers every route and `editMenuForTextIn` can keep
  handing back `suggestedActions` verbatim. An empty selection, or a range the reader
  declines, falls through to UIKit's plain-text copy.
- **The sentence snap must not depend on recognizer order.** The reader's own long-press
  never moves the selection; it either expands what is already selected or arms the next
  selection change to snap (`sentenceLongPressAction`, pure and unit-tested; the expansion
  itself is `enclosingSentenceRange`, scoped to the pressed paragraph). Arming alone used
  to be the whole rule, which assumed this recognizer fires BEFORE the text view's own
  word-select — true in a full-screen reader, unreliable inside a carousel card, where the
  deck's context-menu interaction competes for the same press and the flag could end up
  waiting on a change that had already happened. A selection elsewhere in the article is
  stale and is never the one expanded. Tests: `HighlightShareTextTests`.

On a card this rides on the deck declining the press: `CardCarouselViewController`'s
context-menu delegate returns nil when the content claims the point, and
`ArticleCardsViewController.longPressSelectsContent` claims every press over a glyph, a
link, or an inline image — bare whitespace is what keeps the card's own Archive/Delete
menu. Nothing about the selection behavior is per-app: the article card is the same
`ScrollReaderViewController` in the central Luna app and in Luna Reader.

## Header bar

The 3-mode switcher lives in an **inline header bar** at the top of the reader's
content (a `contentContainer` hosts the child reader below it), NOT in
`navigationItem.titleView` — so it doesn't slide right→left during push/pop. The
nav bar holds only the back button + audio/share. The share-extension reader has
no nav bar of its own beyond Done.

## Focus styling + end-of-article share

- **Accent is configurable**: `ReaderAccent` enum (blue default + red/green/
  purple/yellow/orange/teal/pink/indigo), stored in `ReaderSettings.accent`
  (App Group); `GlassStyle.readingAccent` returns it. Picked via Settings →
  Reader → Highlight Color.
- **RSVP focus = accented ORP letter inside a compact focus bridge**:
  `GlassStyle.rsvpFocusReticule()` draws two hairlines roughly three monospaced
  characters wide. Each is brightest in the configured reading accent on the
  focal column, then fades through neutral gray to transparent at both ends.
  Two 3pt vertical ticks point inward from the lines toward the ORP glyph; the
  middle remains completely clear, so nothing runs behind the highlighted
  letter. Words mode (`layoutFocusReticule`; Phrases has its own panel) still
  reserves no separate reticule band. Scroll/chunk highlight
  remains an inline text-background tint in the accent.
- **The speed reader's vertical layout is one band, and the word sits at its
  MIDPOINT.** The band is the live space between the host chrome standing over
  the reader (`readingBandTop` = safe area + `topContentInset` + 18) and the top
  of the playback controls (`readingBandBottom`), so a tall in-card title header
  can never crowd the controls. `focalCenterY` is that band's midpoint plus a
  16pt downward lean (`focalCenterBias`). It used to be the **view's** midpoint
  + 24, which coincides with the band's only when the chrome above and the
  controls below are equally tall — in the action extension the bottom ~200pt go
  to controls plus the home-indicator inset against 18pt at the top, so the word
  sat ~110pt low under a void, and the trailing-context lane was squeezed to a
  single truncated line. Three consequences:
  - **The prose sits a third as far from the word as it used to, and the gap is
    measured from the word's OWN edge.** `focalHalfHeight` is the greater of the
    word label's line box and the reticule's reach (both scale with `wordFont`,
    which is sized from the screen width — a fixed clearance crowds the glyph on
    a wide screen); Phrases measures from the glass panel instead. On top of that
    sit `focalProseGaps`: 20pt above / 31pt below in Words (a third of the ~60 /
    ~92 the old flat 84 / 116 offsets left around a 30pt word), and Phrases keeps
    its own tighter 14/14. **The pill row — link preview or completion badge — is
    reserved only while something occupies it** (`FocalLanes.trailingTop`):
    holding an empty 36pt row open under every word is most of what made the
    lower gap large, and the row is nearly always empty (a link pill needs a
    linkified word; the badge only appears at the end, where the trailing prose is
    empty anyway). When a pill does appear the prose steps down inside the pill's
    own fade, so it slides rather than jumps.
  - **Each context lane is sized to its prose, not to the lane it may grow
    into** (`textHeight(of:width:)`). The preceding lane keeps its bottom against
    the focal band and grows upward; the trailing lane keeps its top against the
    band and grows down. A label given the whole lane centres a short passage
    inside it, which read as a hole above the prose and a second hole below it.
    The sizing happens in `layoutContext`, which `updateContextText` CALLS —
    that method only refreshes the source text (`precedingContextText` /
    `followingContextText`). Without the call each lane kept the frame of the
    prose it held one word ago, and since word zero has no preceding prose at
    all, the opening words of an article arrived into a zero-height lane and
    never appeared.
  - **The preceding lane drops its OLDEST words word-wise**
    (`fittedPrecedingProse`, a binary search over the drop count) rather than
    asking UILabel for `.byTruncatingHead`, which ellipsises only the last
    visible LINE: an overlong window then read as the article's oldest words, a
    gap, and the words just before the focus — a hole cut out of the middle. It
    overflows wherever the lane is short, i.e. inside a card, where the title
    header stands over the reader. The trailing lane keeps `.byTruncatingTail`,
    which drops its furthest words, which is what it wants.
  - **Before there is any preceding prose the lane carries the article's
    masthead** — title over byline (`mastheadContextText`) — instead of standing
    empty through the opening words.
  - **The controls lift off the bottom safe area on a roomy container** — 24pt
    base gap plus up to 40pt more, granted only while the band still clears
    `comfortableReadingBandHeight` (340pt) without it, so a short container keeps
    every point for the reading group. Because the group is centred on the band,
    it rises with them (`updateControlsBottomInset`, called first in
    `viewDidLayoutSubviews` — the lift moves the band's floor).
  - **`ReaderViewController`'s floating share circle hangs off the controls, not
    the safe area** (`updateFloatingShareAnchor` → `controlsClearanceAnchor`, an
    anchor rather than a measurement because a host reading the lift during its
    own `viewDidLayoutSubviews` would read it a pass late). The old fixed `-168`
    RSVP inset is gone. The circle still lands inside the trailing lane's
    rectangle, so the host publishes its frame as `hostOverlayFrame` and the lane
    gives up exactly that width (never narrowing past 140pt) rather than running
    its prose underneath. Tests, all in `ReaderScreenTests`:
    `testRSVPFocalWordRestsAtTheMidpointOfItsReadingBand`,
    `…ContextLanesAreSizedToTheirProse…`,
    `…PrecedingProseAppearsAsSoonAsThereIsAnyOfIt`,
    `…PrecedingProseDropsItsOldestWordsWhenTheLaneOverflows`,
    `…PrecedingLaneShowsTheMastheadAtTheStartOfTheArticle`,
    `…ControlsLiftOffTheBottomOnlyWhenTheBandCanSpareIt`,
    `…TrailingProseYieldsTheRowOnlyWhileAPillOccupiesIt`,
    `…ShareButtonClearsRSVPControlsAndTrailingContext`.
- **Shared chrome carries a subtle per-app tint.** `LunaSurfacePalette` resolves
  Reader (173/181/246), Downloader (204/118/9), or Price Tracker (7/255/157)
  from the host bundle-id component, including that host's extensions. Liquid
  Glass bars/buttons use the base at 14% alpha; moon-horizon progress and custom
  scroll indicators use a gently contrast-tempered version of the same colour.
- **There is NO end-of-article share footer.** The old `ArticleShareView` ("Done reading? Share it." + a Share button, appended below the scroll reader's text and faded in above RSVP's controls on finish) is gone, along with the scroll reader's `onShareFooterVisibilityChanged` hook that faded `ReaderViewController`'s floating share button out while the footer was on screen. Sharing is reached from the reader chrome only (the floating/nav-bar Share button, below), which is now always visible. The scroll reader still appends a fixed completion lane after TextKit's measured text bottom (the Read pill sits inside it — `layoutCompletionArea`), and the reserved bottom inset clears that lane plus the read-aloud footer without feeding `contentSize` back into their position.

## Reader share sheet (the share button) — Feature C

The reader's nav-bar/footer Share button routes through `ReaderShareProviding.shareMenu` / `.presentShareSheet`. In the main app, `AppReaderShareProvider` builds one row list using `ReaderShareSheet` (`LunaSocialUI/ReaderShareSheet.swift`) and hangs it off the button as a native `UIMenu`, falling back to its own bottom sheet for entry points that aren't a button we own: **Copy link** (`SendToFriendSheet.copyLink`), **Share link** (`SendToFriendSheet.shareLink`), **Send as email** (`SendToFriendSheet.present` — recent-recipient bottom sheet, or the full picker when there are no past sends), and — for readable articles/documents only — **Export as…**, a submenu of EPUB / EPUB (Small, Black & White) / PDF / Word Document / Text (`ArticleExportService.presentShareSheet(_:for:…)`, see article-export.md). Ready imported emails/documents have no web link, so both the menu and fallback sheet offer those five export formats directly. Share link and Copy link both carry the plain source URL. Rows are a pure list (testable visibility/actions); tapping a sheet row dismisses first, then runs the action or presents the nested export sheet.

## Share-sheet reader experience

Fixed behavior: the **share extension** (`com.apple.share-services`) always saves + dismisses, for every URL. The **"Read in Luna" action extension** (`com.apple.ui-services`) routes via `ShareViewController.presentSavedOrReader`:
- **Article URLs** → `ShareKit/ShareReaderViewController` fetches + extracts (`ArticleFetcher` + `ArticleExtractor`) and presents the **real** `ReaderViewController` with a lightweight **`ExtensionReaderShareProvider`** (Feature D) — so the reader's own share button works: it offers a friend picker (friends read from the App Group via `ExtensionFriendsReader`; the send is QUEUED to `pendingFriendShares.json` via `PendingFriendShareWriter` for the main app to deliver — no CloudKit in the extension) plus a link share. No suggestion engine in the extension, so no one-tap suggested send. The action ext keeps its OWN last-used mode in `ShareKit/ActionReaderMode` (private `UserDefaults.standard`); `ReaderViewController(persistsModePreference:false, onModeChange:)` writes there, not the shared `ReaderSettings`. If fetch/extract fails, `presentFailure()` shows a red error state (warning glyph + message) with the exit available.

**Exits.** Every extension screen whose bottom-right corner is free carries the same
floating Liquid Glass exit (`ExtensionExitButton`, LunaDesignSystem) instead of a
navigation bar holding one "Done": the action extension's status/error screen and
`ShareReaderViewController`'s loading / saved / failure states — which hide the host's bar
for exactly that reason. A checkmark where something WAS saved,
an `xmark` where the screen is an error (never a checkmark over a failure). Three screens
deliberately keep their own: the **media save screen**, whose exits are a stack of
full-width pills on the bottom safe area (Done under Delete, with the floating share
circle above them — see `claudedocs/media-download.md`); the in-sheet **reader** (its bottom-right is the
floating share control, and two hovering circles in one corner is worse than one bar
button — `ShareReaderViewController.doneButton` documents this); and the extension **price
editor** (its bottom-right is the alert-threshold footer, and it is the same object in-app,
where the header control is the one the user already knows). The archive-CAPTCHA reader
keeps its own bar buttons, so `presentArchiveReader` restores the navigation bar before
handing the stack over.

**One hand-off, not three steps.** The extension surfaces show exactly ONE loading state — the
host's own (`ShareViewController`'s centred spinner + `ArticleLoadingStatusCycler` label) — and go
straight from it to the finished article. `ExtensionArticlePresenter.presentReader` no longer hands
the host a `ShareReaderViewController` to display *its* loading screen: it awaits
`ShareReaderViewController.preparedReader(url:mode:content:store:…)`, which persists the content,
settles the image layout, and returns the built `ReaderViewController` (Done already installed).
Only then does `presentModally` run, tearing the host's spinner down as the article appears. Before
this the surface visibly reset mid-load — the spinner restarted a couple of points higher in a
second screen, Done arrived a beat before the text, and only then did the reader swap in.

**Image layout is settled BEFORE the article is shown**, so nothing reflows under the reader's
feet. `preparedReader` → `settledImageLayout` resolves the images already on disk, then awaits
`ArticleImageDownloader.downloadUnknownSizeImages` for the images whose dimensions the page never
declared — precisely the ones `ArticleTextRenderer.attributedImagePlaceholder` cannot reserve space
for, and therefore the ones whose late arrival shoves the text down. Images WITH declared sizes are
not waited on: their placeholders already hold the right box, so `fetchMissingImagesIfNeeded` fills
them in behind the reader without moving a word. The wait is bounded by
`imagePreparationTimeout` (8s) and a timeout still keeps whatever landed (a second local resolve),
so an unreachable image CDN can't strand the sheet on a spinner. `settleImagesOverride` substitutes
the download in tests (`ExtensionReaderPreparationTests`, `SurfaceParityTests`) so a fixture's
`<img>` tags never pull the suite onto the network. The standalone and archive→reader paths run the
same settling behind `ShareReaderViewController`'s own spinner.

All three reader modes, audio (foreground only), and the inline split-web link viewer work; a Done button exits the extension. Resume starts from the first fully-visible word (`ScrollReaderViewController.firstFullyVisibleWordIndex`).

**The extension's header height is MEASURED, never assumed** (`ExtensionNavigationController`,
LunaShareSurface). The surface's one navigation container is a CHILD view controller living in the
host's window, and a modern navigation bar draws over the content it titles — between those two, the
screen underneath can be handed a safe area its own bar still covers. Everything measured from that
safe area then starts too high: the article opened with its title tucked up under the bar, and the
scroll indicator began its track behind it. So the container measures the bar after every layout and
adds whatever it still overlaps to the visible screen's `additionalSafeAreaInsets.top` — zero on a
runtime that already accounted for the bar, and zero while the bar is hidden (the loading / saved /
failure states hide it), so it can only push content out from under a bar that is really there.
Two matching rules in the scroll reader itself: a fresh open with no saved position rests at
`-adjustedContentInset.top` rather than UIKit's zero (which IS the visual top only when no chrome
insets the content), and the `HorizonScrollIndicator` track is given the extent the reader SHOWS —
just below the top chrome down to the top of the bottom safe area (plus the read-aloud footer while
it is up). The indicator's own default mirrors the scroll view's content insets, and this reader's
bottom inset reserves the completion lane, which ended its track well over a hundred points short of
the screen. Tests: `ExtensionScrollGeometryTests`.

**Deep links**: `lunareader://read?url=…` (`LunaDeepLink`) opens the app and loads that article in the reader (`SceneDelegate.openReader`). Schemes are per-app now — `lunareader://` (Reader), `lunadownloader://` (Downloader), `lunapricetracker://` (Price Tracker), via the per-target `LUNA_URL_SCHEME` build setting — and parsing accepts any of the three. Only `content.js` BUILDS one (Swift only parses it via `LunaDeepLink.articleURL(from:)`) — the in-app "Share Link…" shares the plain source URL instead (`SendToFriendSheet.shareLink`), not this deep link. (A custom scheme opens the app only when installed; App-Store fallback would need a Universal Link.)

## Inline images

Extractor emits `.image` blocks (`imageURLString`) for article `<img>`s — token-exact junk filter (ad/tracking/logo/etc; substring matching would reject WordPress `/uploads/` URLs) and skips declared-tiny (<140 px) raster art plus SVG, while retaining GIFs. Open Graph/Twitter/JSON-LD lead art is promoted to block zero — but ONLY when the body has no image of its own within roughly two screen heights of content (`leadImageProseBudget`, 1400 chars of block text; an image block short-circuits the count). A cover stacked directly above, or a few lines from, the article's own opening photo reads as a rendering glitch, whether it's the same picture or a different one, so in that case the body is left exactly as extracted. When the lead art only appears further down it is MOVED to block zero rather than shown twice, so an animated GIF can be the reader's lead/header image. `ArticleImageDownloader` downloads up to 30 images (≤12 MB raw each, ≤40 MB stored per article) into the Articles dir (`imageFileName`). Static images are downsampled and transcoded for fast decoding; animated GIF/APNG files retain every frame. `.gif` URLs use an animation-safe `Accept` header because WordPress image CDNs otherwise negotiate animated WebP, which the old static transcode flattened to frame zero; if a CDN still returns animated WebP, ImageIO converts the sequence to GIF. Reopening an older save automatically unlinks/refetches a legacy frame-zero JPEG for a `.gif` source. `ArticleTextRenderer` keeps a downsampled first-frame `NSTextAttachment` for stable TextKit layout and snapshots; `ScrollReaderViewController` overlays an `AnimatedArticleImageView` driven one frame at a time by ImageIO, enabling playback only near the visible viewport to bound memory/CPU. RSVP ignores image blocks (no tokens). Tests: `AnimatedArticleImageTests`, `ArticleExtractorTests.testRetainsGIFBodyImageAndCanPromoteGIFToLeadImage`.

Visible images are part of the initial reader frame. The local prefix grows to
cover the actual viewport before display, and cached mastheads decode immediately
through the shared thumbnail cache. Prefix and full renders use the same image
width cap and source/declared aspect ratio; downsampled bitmap point dimensions
never change attachment geometry. Missing dimensions reserve a session-only 3:2
box before the first render; incoming pixels fit inside it without stretching or
moving text. Local files supply their actual oriented dimensions when available.
The visible-frame regression compares screenshots as well as attachment and
paragraph geometry.
Portrait decoding preserves column resolution with a 4096-pixel longest-edge
cap, and the decoded cache is bounded to 48 MB. Ingest and extension preparation fetch
initial images even when their dimensions are known, while later known-size
images may remain deferred. Reader recovery starts that initial pass before full
article preparation, publishes each available image immediately (without waiting
for later requests in the batch), and cancels stale render results. Extension timeouts retain filenames from completed initial work.
Tests: `ReaderVisibleImagesTests`, `DownsampledImageLoaderTests`,
`ExtensionReaderPreparationTests`.

## Chapter marks (the page's own table of contents)

A long blog entry often opens with a table of contents: a list of `#fragment`
links into headings further down the SAME page. Luna preserves those and makes a
row scroll the reader; everything lives in
`LunaHTMLClassification/InPageAnchors.swift` plus a new block kind,
`ArticleContent.Block.Kind.tableOfContents`.

**Why it needs its own pass.** Nothing else would have kept it: both extraction
layers strip `<nav>` outright, and `cleanConditionally` deletes exactly a ToC's
shape (a `<ul>`/`<ol>` under 500 chars that's >80% link text). So
`InPageAnchors.prepare(document:baseURL:)` runs on the freshly parsed document
BEFORE any stripping: it collects the fragments the page references, normalizes
the `<a name="x"></a>`-before-the-heading idiom by hoisting the id onto the
element it labels, and marks every qualifying container with `data-luna-toc`.
That marker is what the strip loop and `cleanConditionally` skip. It is set on
EVERY qualifying element in a nesting chain (a `<nav class="toc">` AND the `<ul>`
inside it) because each must survive on its own account; rows are emitted from
the OUTERMOST one, so the list's label ("Contents", "In this article") comes
along as an unlinked row. A non-qualifying ancestor is deliberately still
strippable — a ToC parked in a sidebar `<aside>` is GIVEN UP rather than dragging
the newsletter box and popular-posts rail into the article.

**One page-wide link pass, never a `select` per container.** `markContainers`
gathers every `<a>` once and credits it to each `ul/ol/nav/div/section` above it;
the per-container verdict then reads those tallies. The obvious shape — call
`element.select("a")` on each candidate — is what it replaced, and it was a
memory bug, not a style choice: SwiftSoup 2.13 builds lazy query indexes and a
256-entry selector cache on EVERY element that answers a `select`, kept alive
until the document is released. On a reference-heavy paper (MDPI, ~970 KB, 2000
links, 600 `<div>`s) that pass alone held ~37 MB, and the same shape in
`anchorID(for:)` (a `select("[id], a[name]")` per emitted block) and in
`cleanConditionally` (`select("img")`/`select("p")` per `<div>`) added ~50 MB
more — enough, with the third parse `extract()` used to make, to put the share
extension at its jetsam limit while the main app sailed through. All three now
walk `children()` by hand. The rule for new extractor code: `select` from the
document (or the chosen container) once, then walk; never `select` inside a
loop over many elements. `ExtractedArticle.isReadable` remembers its verdict
for the same reason — each ask rescans and re-parses the whole source HTML, and
the runner, the resolver and the processor each asked.

**Detection errs toward omission** (a missed ToC reads as an ordinary article; a
false positive turns prose into furniture that RSVP and read-aloud skip): ≥3
distinct fragments that resolve to a real element, ≥80% of the container's links
in-page, >55% of its text inside those links, ≤3000 chars total. That rejects a
related-articles rail (outbound hrefs), a two-link "jump to recipe" bar (too
few), prose peppered with footnote markers and a footnote list with `↩` back-links
(link TEXT too small a share), and site navigation carrying one anchor.

**Rows are built from the anchors, not the `<li>` walk** — a nested `<li>` has a
block ancestor, so the generic walk would fold a two-level ToC's sub-entries into
their parent's bullet. Each row is one `.tableOfContents` block whose single
`ArticleContent.Link` carries `anchorID`; the destination block carries the same
string in `Block.anchorID`. Lookup is by id (`ArticleContent.blockIndex(forAnchorID:)`),
never by index, so moving the lead image to block zero can't misdirect a jump.
`InPageAnchors.resolvingAnchors` runs LAST in `extract()`, after every trimming
pass, on the blocks that actually survived: a row whose destination was trimmed
loses its link (plain text beats a tap that reopens the live page), and a ToC left
with fewer than 2 working rows is dropped whole. The junk heuristics are also
taught to leave an identified ToC alone — it can't be popped by `reverseTrim`,
can't be read as a mid-article recirc line, and a row reading "More on this" can't
fire the recirc terminator and truncate the article.

**In-page links in PROSE get the same treatment** (a footnote marker jumps to the
footnote), and `ArticleContent.outboundURLs` excludes them — crawling one would
refetch this very article. An unresolvable prose anchor just loses its `anchorID`
and behaves like any other link.

**The reader side.** `ArticleTextRenderer` styles a ToC as a compact indented
16pt list (its label semibold/secondary, unindented) and attaches
`.lunaInPageAnchor` — the destination's `anchorID` — alongside `.link`.
`ScrollReaderViewController.textView(_:primaryActionFor:defaultAction:)` checks
that attribute FIRST and calls `scrollToInPageAnchor` instead of opening
anything, at every reader depth (the check precedes `onLinkActivatedWithRange`,
so inline/RabbitHole hosts never see an in-page tap). The jump lands 8% from the
top via the shared `scrollRange(_:toFractionFromTop:animated:)` primitive
factored out of `scrollWord`, clamped so the last section can't overscroll.
**A tap during Phase 1 is the COMMON case** — a ToC sits at the very top and its
destinations are past the 700-char prefix — so the jump is parked in
`pendingAnchorBlockIndex`, `prepareFullContent()` is kicked, and the Phase-2 swap
honours it in place of the offset it just restored (cleared by
`resetTransientState` so it can't survive into a recycled reader). Link HOLDS
don't offer the mini RSVP preview for an in-page jump (`previewableLinkURL`),
which would load this same article; `link(at:)` itself still reports the hit so
the card keeps treating a row as interactive content.

**Never read aloud, never in the word stream.** `Block.isReadableProse`
(`kind != .tableOfContents`) is the single predicate four consumers share:
`RSVPEngine` and `WordMap` both skip those blocks — they must do it TOGETHER or
every index past the ToC would mean a different word in each reader (the ToC does
render, so it HAS a `blockTextRanges` entry; the skip is on kind, not on a
missing range) — `SpeechController.speakableBlocks` filters them, and
`AudioTrimHeuristics.signal` drops them at `.high` precision so the global
50%-cap degradation can't reinstate them. `RSVPEngine` also drops the URL of an
in-page link so no link pill offers to reopen the current article.
Note that image CAPTIONS are ordinary `.paragraph` blocks and ARE still in the
RSVP stream — only the audio script drops them (`captionCreditReason`).

Other renderers: the offline snapshot (`SavedArticleSnapshotRenderer`) and the
EPUB (`EpubBuilder`) are each ONE document, so both emit `id=` on anchored blocks
and rewrite a row's href to `#anchor` — chapter marks keep working offline and on
a Kindle. Mail keeps the absolute href, so a row opens the live article at that
section. Fixture: `UITestState.tableOfContents`. Tests:
`InPageAnchorTests` (18 — detection, the shapes that must NOT match, omission,
markup idioms, legacy decoding), `TableOfContentsWordStreamTests` (7 — the
four-consumer skip + index-space alignment + id lookup).

## Article extraction (`LunaHTMLClassification/ArticleExtraction.swift` + `ArticleExtractor.swift`)

**Stage-2 component (`ArticleExtraction`).** The ONE place HTML becomes content AND is judged readable. Wraps the pure `ArticleExtractor` parser and exposes: `extract(html:baseURL:)`, `extractFromJSONLD(html:baseURL:)`, the shared `fetchAndExtract(baseURL:fetch:) -> ExtractedArticle?` helper (one fetch-then-extract for the whole pipeline — the byte-identical `ArticleResolver.extractedContent` / `BypassRunner.extracted` duplicates were deleted), and the SINGLE predicate `static isReadableArticle(_:html:)`. That predicate (`bodyTextLength >= ArticleContent.readableBodyThreshold && !PaywallDetector.looksPaywalled(content:html:)`) consolidated the three former duplicate readable/locked checks — `ArticleResolver.isReadable`, `BypassGate` step 3, and the implicit `!looksPaywalled` inside `ArticleContent.hasReadableBody`. It is HTML-aware (folds in the schema.org lock), so the lock can't be skipped via a text-only path. `ExtractedArticle { content, sourceHTML }` replaces the old `(ArticleContent, String)` tuple. `ArticleContent.hasReadableBody` is now a thin text-only (`html: nil`) call into the predicate. Tests: `ArticleExtractionTests` (per-site readable + paywalled-stub table for nytimes/washingtonpost/wsj/smh.com.au; the HTML-lock false-negative guard; long-article-quoting-a-gate-phrase policy locked).

Layered readability: **refined** (aggressive junk-by-class stripping — footers, share/social bars, related rails, **comments**, **subscribe/paywall promos**, newsletter prompts) → **basic** (structural tags only) → JSON-LD `articleBody` → raw body text. `extract()` **trusts a substantial refined result** (≥1200 chars) even when `basic` is much larger; the `refined*3 ≥ basic` guard only arbitrates a *medium* refined (350–1199). This is the fix for archived WSJ/FT snapshots, where a long reader-comments thread + subscription gate hold more `<p>` text than the article — the old guard fell back to the unstripped `basic` pass and surfaced gate + comments instead of the body. `bestContainer` also **prefers an explicit article-body container** (`[itemprop=articleBody]`, `[class*=article-body|articleBody|article-content]`, …) with ≥400 chars before paragraph-scoring, so both layers target the prose.

Within each selector it chooses the richest container, skipping markers on individual `<p>` or paragraph-like `<div>`/`<section>` leaves. Publishers can annotate every paragraph as `articleBody`; those leaves must go through ancestor scoring so the whole story, intervening headings, and images survive. Taking the first marked paragraph previously produced a short stub and sent a fully available article through needless unlock attempts into archive.today. This shared extraction fix applies to normal saves, silent bypass responses, and browser unlock DOM extraction; readability thresholds and strategy ordering are unchanged. Regression coverage: `ArticleExtractorTests.testRepeatedBodyMarkersDoNotTruncateToOneParagraph` and `testBodyContainerAfterMarkedTeaserWinsWithoutRecirculation`.

When paragraph scoring wins, the nearest enclosing `<article>` defines the selection
boundary. A single long chapter can contain over 60% of a page's prose; treating that
coverage as completeness dropped the opening chapters and conclusion of the MIT AI
and Education report. Selecting the enclosing article preserves all its sections in
order, while the existing cleanup still removes comments and page furniture. Explicit
article-body markers retain priority, and the nearest article boundary excludes
adjacent stories and enclosing articles. Pages without an article boundary retain the
existing coverage fallback. `ArticleExtractorTests` covers uneven chapter lengths at
multiple wrapper depths, adjacent stories, nested articles, and explicit-body priority.

**A structural line break is worth a space.** `makeBlock`'s walk concatenates the text
nodes it finds, so any element that ends its line without carrying a whitespace
character used to be a zero-width join: `<br>` contributed nothing, and a `<p>` nested
in a `<blockquote>` is walked as part of that one quote (it's skipped as its own block by
`hasBlockAncestor`). The Paris Review separates the paragraphs of a quoted passage with
`…his feeling.<br><br>The discipline…`, which reached the reader as "feeling.The
discipline" — four such joins in one quote. `lineBreakingTags` (`br`, `hr`, `img`, and
the block-level containers) therefore synthesizes a space on entering and leaving the
element, collapsed against whatever whitespace is already there so real markup still
yields exactly one and it never leads a block. Inline tags are excluded — a boundary
inside `<em>un</em><strong>believable</strong>` would split the word. Appended between
text nodes, so link ranges recorded earlier don't move and later ones shift with the text
they name. Tests: `ArticleExtractorTests.testBRBetweenSentencesBecomesASpace`,
`testNestedParagraphsInAQuoteAreSpaceSeparated`,
`testLineBreakCollapsesAndKeepsLinkRangesAligned`, `testInlineMarkupDoesNotGainASpace`.

**Paragraph-like `<div>`/`<section>`**: scoring and block extraction treat a `<div>`/`<section>` with **no block-level child element** (pure inline/text) as a paragraph — `isParagraphLikeContainer` / `paragraphLikeElements`. archive.today rewrites the captured page so **every body paragraph is a styled `<div>` with no `<p>` at all**; without this the whole body is invisible (extraction collapsed to the title + a stray summary box, ~1k chars). Div/section paragraph blocks must clear the same **>20-char** bar scoring uses, so short UI chrome (timecodes, "Up Next", labels) isn't emitted; explicit `<p>`/heading/list/quote tags keep any-length behavior.

**Player + hidden chrome**: refined also strips `[class*=video|player]`, `[id*=video|player]`, `[aria-live]`, `[role=slider|menu|menubar]`, and **visually-hidden / sr-only** elements (`removeVisuallyHiddenElements` — `clip:rect(1px…)`, `clip-path:inset(50%)`, 1px boxes) so an embedded video player's chrome and screen-reader labels don't leak once div-text is captured.

**A wrapper that HOLDS the article is layout, not the rail its class names.** Junk
classes are matched by SUBSTRING, which also hits the layout wrapper that merely makes
room for the thing it names — and removing that removes the story, zeroing the refined
layer so the *untrimmed* `basic` layer wins arbitration and every ad label and recirc
rail it keeps reaches the reader. Two shapes of this: a class on the page root
(WordPress emits `sidebar-right has-sidebar` on `<body>`; New Statesman), handled by
`isPageRoot`; and a grid wrapper naming its own columns (NY Post lays an article out in
`<div class="layout layout--sidebar">`, whose two columns are the story and the sidebar
— refined returned **13 characters**), handled by `articleWrapperChain`: score the prose
container BEFORE stripping and spare its **strict** ancestors. Strictness is the safety
property — on a comment-heavy page where the thread outscores the story, the thread's own
container still matches `[class*=comment]` and is still removed; only the shared layout
wrappers above it survive, and each of THEIR junk children is still matched individually.
So the rule never keeps junk that used to go; it replaces "delete the wrapper" with
"delete the wrapper's junk". Tests:
`ArticleBodyFurnitureTests.testLayoutWrapperNamingASidebarDoesNotDeleteTheArticle`,
`ArticleExtractorTests.testLayoutClassOnBodyDoesNotDeleteTheDocument`.

**Ad labels and in-body recirc rails are shape rules, applied to WHICHEVER layer wins.**
`basic` runs no trailing-junk trimming at all, so the position-independent rules were
hoisted out of refined's `trimTrailingJunk` and now also run once on the chosen layer
(alongside the comment-tier terminator). Left in refined only: the recirc terminator tier
and the reverse trim, both of which lean on refined's class stripping to stay free of
false positives. The two rules:

- **Ad label** (`adLabelPhrases`, Readability's `adWords`): a block whose WHOLE text is a
  slot's own caption — "Advertisement", "Sponsored content", "Story continues below…".
  NY Post ships nine `<p class="ad__label">Advertisement</p>` inside `<div class="ad">`,
  which no `advert`/`sponsor` substring matches. Whole-text matching is what leaves prose
  that merely discusses advertising alone.
- **In-body recirc module** (`removeInlineRecircModules`): a publisher's ad for its own
  content — NY Post's "Explore More" card rail dropped between two body paragraphs —
  recognised by SHAPE rather than by the wrapper's class, and removed IN PLACE because the
  article continues underneath it. A run of adjacent blocks that are essentially nothing
  but hyperlink (`isFullyLinkedCard`: >0.9 link density, <200 chars, no in-page anchors),
  optionally under a short label. The false positive to avoid is a genuine link roundup
  ("five posts to read this week"), so two gates: a run of **≥2** all-link blocks is a
  rail on its own evidence, while a **lone** one goes only under a recirc label
  (`recircLabelPhrases`, matched exactly). In a roundup the linked headings are separated
  by the author's prose, so every run is length 1 and unlabelled. A dropped multi-block
  run also takes a preceding short bare heading with it, whatever the section is called
  ("More from Business") — that's what stops an orphan label being left behind.

**Captions: `.caption` blocks — rendered, never read.** `figcaption` was in no selector,
so the reader silently lost every caption on every page (twelve on the NY Post article).
Detection is structural: a `<figcaption>`, plus any text inside a `<figure>` (WordPress
emits `<figure><p class="wp-caption-text">`). `figcaption` joining `blockTags` also stops
a `<p>`/`<img>` nested in a caption being emitted twice, and `select`'s document order
puts the caption directly after its image. A caption is NOT prose: `isReadableProse`
excludes it, so RSVP, `WordMap`, `SpeechController` and the audio script all skip it and
stay in one word-index space — a photo credit is never flashed mid-sentence or spoken
aloud. Three trimming rules learned the kind or would misfire: a caption is not the strong
paragraph that shields a trailing image dump, it can neither arm nor trip the recirc
terminator (a credit reading "Trending Now / Reuters" is an agency, not a rail), and the
reverse trim must not pop a closing caption off the end and orphan its picture (photo
credits carry "©", one of that pass's junk phrases). Every renderer has a case: scroll
reader (smaller, dimmer, tucked under the image), saved snapshot, X-post HTML, EPUB, PDF,
Markdown, plain text, mail. Tests: `ArticleCaptionTests`.

Regression tests: `ArticleExtractorTests.testArchivedArticleBeatsSubscriptionGateAndComments`, `…testDivBasedArticleBodyExtractedWithoutPlayerChrome`, `ArticleBodyFurnitureTests`, `ArticleCaptionTests`.

## Hard-paywall resolution & archive reader

**Paywall detection** is one shared, content-based `PaywallDetector` (`LunaHTMLClassification`) — NOT a host allowlist (so a reader logged in via their browser gets the full article and isn't flagged): **gate markers** ("login or signup to continue", "subscribe to read", …) flag a wall at any body length; **weak markers** (subscribe now, support local journalism, …) flag only a short body; and `htmlDeclaresLocked` reads schema.org `isAccessibleForFree:false` / an `article:content_tier` meta. A long, clean body normally beats that generic metadata because some publishers ship complete subscriber prose with a stale lock declaration. `htmlDeclaresBodyWithheld` is the stronger exception: when the page's scoped Article component explicitly says `access: locked` AND `fullText: null` (The Information's signed-out contract), the page is locked at any extracted length. This prevents a multi-thousand-character navigation/subscription shell outside the publisher's empty `<article>` from winning the raw fallback and masquerading as the story; a complete/non-locked snapshot remains readable and wins normally. `ArticleContent.looksPaywalled` and `ArticleResolver` use the detector; a JS mirror lives in the Safari extension's `content.js` (keep the marker lists in sync). Tests: `PaywallDetectorTests`, `ArticleExtractionTests` (`theinformation-{paywalled,readable}.html`).

**Boston Globe's live Safari handoff.** Its initial HTML can contain the complete story in `article#article-body`, while client-side subscription UI may replace that container before Safari hands the DOM to Luna. A long offer can clear the generic text-length check. `ArticleResolver` rejects a Globe candidate without multiple substantial paragraphs inside the publisher's story container; when a supplied capture has lost that container, or a normal request gets a meter-cookie offer, it makes a fresh cookieless request for the original URL. The same body check applies to silent bypass candidates, so an upsell cannot win by length. `ArticleResolverTests` covers a longer subscription capture losing to a shorter real article, a cookie-dependent response, and an offer-only response being rejected.

Ready saves made before this check keep their already-extracted text. During the app's web-archive backfill, `ArticleIngestHandler` recognizes a Globe body whose opening is a subscription pitch, resolves the URL again, and replaces the content on the same save row only when the new result is a readable story. It tries each suspect row once per app session and leaves it untouched if recovery fails. `BostonGlobeSavedArticleRepairTests` covers the ready-row replacement and the ordinary-story exclusion.

**The generous preview: a gate that TRUNCATES (`TruncationGateDetector`).** Every signal above keys off a THIN body or publisher metadata, so a publisher who serves a long readable preview and then cuts the prose off server-side reads as a complete article. `theparisreview.org` ships ~12k characters of a ~50k-character interview with no `isAccessibleForFree`, no `article:content_tier` and no JSON-LD `articleBody`; the extractor also strips `[class*=paywall]` nodes, so the gate's own "Already a subscriber? Sign in" wording is gone before the text-marker scan runs. So this detector reads STRUCTURE from the source HTML: a wall container (`paywall`/`regwall`/`article-gate`/… in class or id) that carries a high-precision gate marker, holds under 800 characters of prose itself (the WSJ `.paywall … PaywalledContent` wrapper exemption, mirroring `ArticleExtractor.isArticleHeavyPaywallWrapper`), follows >= 1200 characters of prose, and ENDS the container it sits in (<= 20% as much prose after it as before). The before/after comparison is SCOPED to the smallest ancestor holding the preview — measured document-wide, a publisher's "read next" rail swamps it (the Wayback capture of that page carries 11k characters of a DIFFERENT interview below the wall). It folds into `PaywallDetector.looksPaywalled(content:html:)` at ANY body length (unlike `htmlDeclaresLocked`, which only counts under `shortBodyThreshold`), which is the whole point. Deliberately narrow — a false positive spends a pointless bypass and can downgrade a readable save to `.needsArchive`; the negative cases it must keep clear are sign-in chrome on a free article, an unlocked body inside a node that merely NAMES the paywall, and a wall left mid-body on a capture the Safari extension already unlocked. Prose is counted over `<p>` only, so a div-paragraph publisher simply isn't detected here. No `content.js` mirror is needed: the extension scans `document.body.innerText`, which still contains the gate CTA. Tests: `LunaHTMLClassificationTests/TruncationGateTests`.


**Shared pipeline (`LunaIngest/IngestPipeline.swift`).** The SINGLE dep-free entry `IngestPipeline.process(_ input: IngestInput, timeout:…, …) async -> Outcome` runs the WHOLE pipeline ONCE — (1) `URLUnwrapper.unwrap` once; (2) `Classifier.classify` (deterministic table FIRST — platform/video/document decided before any fetch, so a video can never reach extraction); (3) per-kind processing: product detection (→ `Outcome.product`, never paywall-bypassed; `IngestInput.forceArticle` forces the article path for "Read instead") → gated article resolution via `ArticleResolver.resolve` → `.article` / `.needsArchive` / `.failed`. The whole call is wrapped in ONE overall timeout (`processTimeout = 28s`) so it can never hang. **All six surfaces call this exact entry** and differ ONLY in their `OutcomePresenter` (the protocol's exhaustive `Outcome` switch, no `default`): `SavesIngestor.ingest` → `IngestorOutcomePresenter` (main app — list state + images/cover), `ShareViewController` (both extensions) → `ShareOutcomePresenter` (inline reader / saved-non-textual / archive reader / saved checkmark / error), `ShareReaderViewController.ingestAndPresent` (action-ext reader, takes the pre-computed `Outcome`), plus app intents + incoming friend share via the ingestor. `render` defaults nil in the extensions (no WebView — the "spins forever" fix); the main app injects `WebViewPriceRenderer`. Replaces the deleted `ArticleIngestDecider`. Tests: `IngestPipelineTests` (parity: same `IngestInput` across all `CaptureSource`s → same `Outcome`; platform/video recognized before extraction; overall-timeout never hangs) + `OutcomePresenterTests` (outcome→UI mapping; `.failed` never "Saved").

**Deterministic direct fetch (Stage 2).** `ArticleFetcher.fetchHTML(from:)` now uses ONE UA (Safari) with no fallback chain — the bytes a normal reader sees, so the paywall judgment is reproducible run-to-run. The Googlebot crawler trick is NOT the default read; it is the explicit `.userAgent(.googlebotDesktop)` bypass strategy (`CrawlerAgent.googlebotDesktop`, the de-duplicated Googlebot UA). Tests: `ArticleFetcherTests`.

**One spoof is not a strategy (`CrawlerIdentityLadder`).** A crawler-UA bypass used to
mean Googlebot, and that token is the one every publisher blocklist knows. Measured
2026-08-22 over 28 paywalled hosts from one residential IP (a homepage GET per host per
identity, plus article-level probes): **no identity reached more than 18 of the 28, and
the reachable sets do not nest.** haaretz.com answers 403 to Googlebot, Bingbot,
Google-InspectionTool and Google-Read-Aloud while serving Claude-User, OpenAI File
Downloader and XaiImageApiFetch; nbcnews.com refuses the same four search-crawler tokens
and serves the assistant fetchers; telegraph.co.uk RESETS the connection for those
tokens rather than answering; leparisien.fr 403s everything except Claude-User (whose
rule in the bundled table says `googlebot`); law.com is the mirror image, serving the
crawler tokens and dead-ending the assistant ones; Gannett's edge (azcentral, freep,
jsonline) answers 402 to the assistant fetchers and 403 to Google-Read-Aloud while
serving Googlebot and Google-InspectionTool, and refuses plain Safari with a 406. So the
selector now schedules a LADDER of identities that fail differently rather than one
identity with the best average: `CrawlerAgent` gained `.googleInspectionTool`,
`.googleReadAloud`, `.claudeUser`, `.openAIFileDownloader` and `.xaiImageFetch`, and
`CrawlerIdentityLadder.identities(for:alreadyTried:)` emits up to
`maximumAttempts = 4` of them (the cap is about how many simultaneous requests one save
should cost one publisher — the attempts fan out, so it is not a latency budget). Two
things trim the ladder, and both only ever REPLACE an attempt with a better one, never
shorten it: a per-host table of identities measured being refused outright, and the
identity a site unlock rule's own request leg is already spending
(`UserAgentSpoof.identity`, which matches the table's longhand
`useragentCustom` strings back to a named identity — NYT's rule IS
Google-InspectionTool). The Google identities send the Googlebot
`X-Forwarded-For`; the assistant fetchers send none, because the header's only use is a
reverse-proxy allowlist keyed to Google's ranges and a forged Google IP under a non-Google
token is a contradiction an edge can match on. Legality/ToS unchanged: these are the same
public GETs from the reader's own device, one page at a time. Tests:
`BypassTests` (the `CrawlerIdentityLadder` section — refusal replacement, single-identity
hosts, the rule dedupe, the cap, subdomain coverage), `ArticleResolverTests`.

**Data-driven bypass pipeline.** `ArticleResolver.resolve` is now: direct fetch (reusing `prefetchedHTML` when supplied) via the shared `ArticleExtraction.fetchAndExtract` → if `isReadableArticle` return → else build ONE `BypassPlan.make(for:directHTML:)` and run its `silent` leg (bounded by `BypassPlan.silentChainDeadlineSeconds = 20`) until one yields a readable, non-locked `ExtractedArticle` → else `resolution(...)`. A nil OR non-readable/locked result is skipped and the first readable one WINS (tested in `ArticleResolverTests`: advance-past-failing, reject-unreadable-and-advance, fall-all-the-way-to-paywalled). Every plan's silent leg CLOSES with the two Wayback strategies (`.waybackRaw` then `.waybackPrePaywall`, behind the identity ladder above) — they are silent and CAPTCHA-free, so they belong ahead of any user-visible WKWebView flow, and until this landed the selector emitted NONE of the silent archive strategies (`.waybackRaw`/`.jinaReader`/`.ladderProxy` were runner-only code exercised solely by unit tests, and every plan went from the site rule straight to the browser tier). The legacy trailing `fetchArchivedHTML` last-silent attempt was DELETED (`.waybackRaw` covers Wayback in every plan; `archive.ph/newest` belongs to the WKWebView terminal flow) — removing the duplicate Wayback hit + near-always-failing archive.ph GET is the NYT/WSJ "no silent strategy worked" speed fix; `fetchArchivedHTML`/`fetchArchiveTodayHTML` were removed from `HTMLFetching` and all conformers. The `.readable/.paywalled/.unreadable` → `Outcome` mapping (in `IngestPipeline`) is unchanged.

**The silent tier FANS OUT, and resolves by plan order (`ArticleResolver.firstQualifying`).** The strategies are independent GETs against different servers (the publisher, the Wayback index, an archive replay), so running them one after another made the wall clock their SUM. Measured on the reported WSJ save: the publisher was never the problem — the direct read and the site rule's Drudge-referer read both 401'd in under 0.2s — but the two Wayback legs cost ~30s between them against a 20s chain budget and `IngestPipeline.processTimeout = 28`, and the action extension sat on a spinner that looked hung. All silent attempts now start together (the site rule's own request leg and its forced JSON-LD reconstruction included — same tier, so same fan-out) and the tier resolves by **list order, not completion order**: a cheap-but-weaker strategy that answers first still cannot outrank a better one ranked above it, so the OUTCOME is identical to the old serial walk while the wall clock is the max instead of the sum. Losers are cancelled once a winner settles. End to end, WSJ went from a 20.3s worst case (clipped by the chain deadline) to ~3–10s. Tests: `ArticleResolverTests.testSlowerHigherRankedStrategyStillWins`, `.testSilentStrategiesRunConcurrently`; and because the tier is concurrent, `MockArticleFetcher.calls` is lock-guarded and assertions on it compare SETS, never positional sequences.

**The Wayback INDEX, not the archive, was the slow part.** CDX either answers in about a second or effectively stops answering: three consecutive `.newest` lookups of one WSJ article measured 16s (timed out), 1.7s and 14s, while the Availability API answered the same question in ≤0.6s every time and the replay download took ~1s. So `fetchWaybackRawHTML` **races** them (`resolveNewestSnapshot`) instead of reaching for the fallback only after CDX has spent its whole timeout: CDX stays preferred — it filters out tiny stub captures and addresses the raw `id_` replay — but once a usable Availability snapshot exists it gets `waybackIndexGrace = 1.5s` more and then loses (falling back to IA's rewritten replay, which for JS-heavy sites is the better capture anyway). With no Availability answer there is nothing cheaper to fall back to, so the grace timer never starts and CDX is waited out. Index timeouts are now sized like index lookups — `waybackIndexTimeout = 8s`, and `waybackSpeculativeIndexTimeout = 4s` for the pre-paywall long shot — rather than like content downloads (they were 15s). **Both race legs must be STRUCTURED group children**: `withTaskGroup` implicitly awaits every child before returning, so the first cut — which wrapped each leg in an unstructured `Task` and awaited its `.value` — hid the requests from `cancelAll` and went on blocking the full 8s on the stalled CDX request it had just decided to abandon (grace expired at 1.5s, returned at 8.0s). Don't reintroduce a `Task { }` there.

**A trusted Safari capture is a FLOOR, not a winner.** `trustsPrefetchedHTML` (the "Read in Luna" hand-off) accepts the capture on body length alone, because the already-unlocked page the user is looking at usually still carries a stale `isAccessibleForFree:false`. The one hard exception is `htmlDeclaresBodyWithheld`: an Article component that explicitly reports `fullText: null` proves the publisher did not send the body, so surrounding page-furniture length cannot make that capture a fallback. When any other capture ALSO still reads as locked, the resolver keeps it as a FALLBACK and first spends the silent tier — a rule host's ONE rule request fetch, then the plan's silent leg: Safari can apply a rule's script-blocking half but cannot spoof the request User-Agent, so a partially-unlocked capture may be the publisher's TRUNCATED render (NYT sends a ~4.6k-char body and truncates the DOM to ~2.2k client-side — under `PaywallDetector.shortBodyThreshold`, so the lock still counts). Rules: a candidate must be readable AND no shorter than the capture (never trade down to a shorter "readable" crawler page); the silent chain gets the shorter `BypassPlan.trustedCaptureSilentDeadlineSeconds = 8` budget, since the user is already reading something; whatever happens, the capture comes back rather than parking the item. A rule-free host is NO LONGER short-circuited to the capture — the old "nothing the app can do that the browser couldn't" assumption is false for a body the SERVER truncated, which no on-page unlocking can restore but a pre-paywall archive capture can. This is what makes a Safari-side unlock failure self-healing instead of silently truncating the in-app article. Tests: `ArticleResolverTests.testTrustedCapture*`.

**A paywall is a property of the site at a MOMENT, not of the article (`.waybackPrePaywall`).** Newest-first is the wrong end of the capture history for an article the publisher metered years after publishing it. The Paris Review put its interview archive online free and walled it later, so every recent Wayback capture of a 1969 interview carries the same truncated preview the live page serves, while the 2010–2016 captures hold the whole ~50k-character piece. `.waybackPrePaywall` takes the OLDEST non-trivial 200 capture and is ranked AFTER `.waybackRaw` — newest is right for an article walled from publication, where the oldest capture is just an older wall, and the ranking costs nothing because the readability gate (now including `TruncationGateDetector`) discards whichever capture still carries the wall. **It is only SCHEDULED when that era could exist.** A story published this week was walled the day it went out, so its oldest capture is the identical wall and the lookup provably cannot help: `BypassStrategySelector` reads the page's own `article:published_time` / schema.org `datePublished` / `<time datetime>` (`PublicationDate`, zero network, no per-host knowledge) and omits the strategy when the page dates itself inside `ArticleFetcher.prePaywallCaptureMinimumAge` (180 days). An UNDATED page keeps it — absence of a date is not evidence of youth — and so does a page that never arrived at all (WSJ's 401 leaves no markup to date), where `ArticleFetcher.captureCouldPredateAWall` applies the same age test to the resolved capture timestamp as a backstop. That is what stops a save of today's paywalled news from paying for yesterday's long shot. This is the ONLY technique that can beat a server-side truncation: the rest of the body was never sent, so nothing done to the live page — crawler UA, referer, trailing dot, script blocking, `.directUnlock` — can recover it (verified against this page: a Googlebot UA gets a Cloudflare block, a Google referer gets the identical truncation). Tests: `WaybackCDXTests`, `PublicationDateTests`, `ArticleResolverTests.testPrePaywallCaptureBeatsATruncatedPreview`.

**A refused CLIENT is not a verdict on the PAGE (`directFailure` / `silentTierExhausted`).** A free
piratewires.com article was unsaveable, and nothing about it was paywalled: the host sits behind
Vercel bot mitigation, which answers `x-vercel-mitigated: challenge` + **HTTP 429** and a "Vercel
Security Checkpoint" body to every silent strategy — plain Safari UA, Googlebot, cookieless, and the
jina reader, which faithfully relays the 429. A WKWebView loading the identical URL gets **200 and
all 57 paragraphs on the first try**, because the mitigation keys on the CLIENT (TLS fingerprint,
challenge JS actually executed) and not on volume or on the page. `ArticleIngestProcessor` already
had the instinct — its comment names anti-bot front doors that reject URLSession while the browser
leg still renders — but `.directUnlock` was reachable ONLY through a per-host unlock rule, and the
hosts that need it most are exactly the ones the upstream table gives up on (piratewires.com is on
its `noFix` list, which is why `SiteUnlockRules.isNoFix` is defined and deliberately never
consulted). So `webPreStages` was empty and the page died as a terminal `.failed` before any browser
was asked. Two SEPARATE flags now, because they answer different questions: **`directFailure`**
decides whether a page has earned browser recovery at all, and is narrow on purpose —
`SaveFailureReason.browserMayRecover` is true only for the client-refusal codes 401/403/429 (the
same set whose failed-card copy already said "opening it in the browser often works"), so a 404
still fails honestly instead of parking and a 5xx, Cloudflare's 503 interstitial included, stays a
server fault rather than a recoverable one. **`silentTierExhausted`** is what the archive reader IS:
it only ever opens for a page nothing silent could read, so the live page is the last untried
authority and earns one browser load ahead of the archive CAPTCHA — skipped for a hard-paywall host
(the wall is certain, so it would only delay the archive) and for a URL that is already a snapshot.
Tests: `BypassTests.testClientRefusedRulelessHostEarnsTheBrowserLeg`,
`.testNonRefusalFailuresDoNotEarnTheBrowserLeg`, `.testBrowserTier*`,
`IngestPipelineBrowserFallbackTests.testBotMitigatedRulelessHostParksForBrowserRecovery`.

Measured end to end against the live page with the shipped code, because every link in that chain
was worth proving rather than assuming: the WKWebView load answers **200** (the `?comment=` intact),
`directBypassStageProbeJavaScript` returns **`content-root` on the FIRST 0.35s tick** — via its
`<h1>` + paragraph-prose fallback, since the page exposes no recognized article container — the
whole-document extraction yields **9002 body chars** under the title "Inside the Coke-Fueled Rise and
Fall of VICE", and `extractAndSave`'s gate passes, so the overlay is never revealed and the CAPTCHA
flow is never reached. In an extension this needs no user action at all: `.needsArchive` →
`ShareSurfaceDriver` → `ExtensionArticlePresenter.presentArchive` presents the reader immediately, so
the recovery happens behind the 0.99 cover inside the share/action sheet and finishes on
`onExtracted`. In the APP the item still parks as `.needsCaptcha` and the recovery runs when the card
is opened (`ArchiveUnlockFlow`) — the pre-existing parked-card pattern, not something this changed.

**The gate `extractAndSave` uses is `hasReadableBody`, and on this page that is load-bearing.**
`ArticleExtraction.isReadableArticle(content, html:)` is **false** for the successfully-loaded Pirate
Wires article: body 9002 (over the 1200 threshold) and the text alone doesn't read as walled, but
`TruncationGateDetector` **false-positives** on the Substack subscribe furniture around the finished
article, so the HTML-aware verdict says "truncated preview behind a gate". The reader survives that
only because `extractAndSave` checks `content.hasReadableBody` — the text-only reading, which applies
neither the truncation gate nor the declared-lock signal. So do NOT "strengthen" that call site to
the HTML-aware predicate without first fixing the detector: it would reject a page whose entire
article is in hand. (It also means the silent tier would have rejected this page had the fetch ever
succeeded — which is a second, independent reason the browser leg is what saves this host.)

**One wait must LOOK like one wait (`LoadingStatusLayout`).** Saving through the action extension
runs two loading surfaces back to back in the same sheet — the extension's own wait, then the archive
reader's cover — and every difference between them read as the UI glitching rather than as one wait
continuing. Three of them, each with its own cause, all fixed together: **(1)** the header used to
appear PARTWAY THROUGH, because the wait was views dropped onto `ShareViewController` and the reader
became the first navigation root the sheet ever had; the wait is now a real root
(`ExtensionLoadingViewController`) hosted through the same `hostInNavigation` path as every later
screen, so one bar stands from the first frame, its button an `xmark` while the outcome is unknown and
a `checkmark` once the article is actually saved (the reader's leading item was a permanent "Done",
promising an outcome it did not have). **(2)** The spinner used to HOP UPWARDS: the reader centred a
STACK of [spinner, label, button] while the extension centred the SPINNER, putting the reader's ~28pt
higher. Both now call `LoadingStatusLayout` — spinner centred, copy beneath — so text can come and go
without moving it. **(3)** The spinner used to CHANGE COLOUR, because the reader forced
`GlassStyle.readingAccent` (the user's reader highlight, usually a bright blue) over
`HorizonSpinnerView`'s horizon default. Don't reintroduce a per-surface tint or a per-surface layout
here; the whole point is that neither surface owns the answer. Tests:
`ExtensionLoadingContinuityTests`.

**The cover covers: there is no translucent state and no setting for one.** The cover is
`LunaColors.background` at 0.99 — a hair off opaque only so the loading controls composite crisply —
and the page beneath is otherwise either hidden or, when a CAPTCHA needs solving, revealed outright
via `isHidden`. It used to have one more state: a five-tap gesture dropped it to 0.1, which is
trivially triggered by tapping at something that looks stuck, and produced exactly the report of "the
overlay went transparent, spinner still on it, page showing through, no CAPTCHA". That gesture is
gone. Worth knowing for the next such report: `LunaArchiveReader` reads **no** `UserDefaults` at all,
and no alpha/opacity setting exists anywhere in the codebase, so a translucent cover is never a
stale preference — it can only be code.

**A comment deep link is not a different article.** The same save carried
`?comment=308157614`, and `comment`/`commentId` were not in
`URLClassification.trackingParameterNames` — so the archive tier, which is keyed on the exact URL,
asked for a URL nobody has ever captured: archive.today's TimeMap holds two snapshots of the bare
article and 404s ("no Mementos") for the comment-suffixed form, and Wayback's CDX returns `[]`. A
link copied out of a comment thread could therefore never reach a snapshot sitting right there.
They are in the noise list now — the same class of thing as the fragment `canonicalURL` already
drops — which also dedupes two saves of one article differing only by comment id, and because
`URLUnwrapper` strips on ingest it fixes every archive lookup at once rather than the archive path
alone.

**A wall that REDIRECTS instead of gating: the `?amp` unlock (`AMPQueryBypass`).** News
Corp Australia (`theaustralian.com.au` + 13 sibling mastheads) doesn't serve a teaser
at the article URL — it 302s the request onto `…/subscribe/news/1/?dest=<article>`
(see `claudedocs/url-pipeline.md`, incl. the `FetchError.subscribeRedirect` guard that
stops the subscription pitch from being saved as the body). That leaves **every other
strategy with nothing to work on**: no body to un-clamp, no `rel=amphtml` to discover
(`.amp` reads that off the article page), no JSON-LD `articleBody`. But the same URL
with a bare **`?amp`** flag is NOT redirected, and the AMP document carries the whole
story server-rendered in `<section subscriptions-section="content">` blocks that only
`amp-subscriptions-*.js` hides — client-side, after load — so a URLSession fetch gets
the complete article. `.ampQuery` (silent) therefore LEADS the plan on those hosts:
one request, no browser, no CAPTCHA. Verified live on the reported article (direct read
= the pitch; `?amp` = ~4.4k characters of body).

`AMPQueryBypass.extractableHTML` is **load-bearing, not cosmetic**: AMP ships the pitch
in the same document as the story, and its "Already a subscriber? Log in" copy is a
`PaywallDetector.gateMarkers` phrase — which fires at ANY body length — so without
stripping the machine-labeled gate (`[subscriptions-section]` ≠ `content` removed, the
attribute dropped from the content blocks) the extractor would reject a document that
holds the complete article. The browser tier already did the same thing in JS for this
family (`site_cleanup_scripts.json`: the `/subscribe/` hop + the AMP unhide), and the
Safari extension now does too (`claudedocs/safari-extension.md`). Tests:
`AMPQueryBypassTests`, `ArticleResolverTests.testSubscribeRedirect*`.

Pieces (all in `LunaPaywallBypass`):
- `BypassPlan` (`BypassPlan.swift`) — ONE typed `{ silent: [SilentStrategy], webPreStages: [WebStrategy], allowsArchiveToday: Bool }` built by a single factory `make(for:directHTML:)` that splits `BypassStrategySelector`'s ordered list into the typed legs. Both the resolver (silent) and the archive reader (web) consume it, so they can no longer derive divergent orderings (the former double-compute). `SilentStrategy`/`WebStrategy` make the silent/web split unrepresentable (no more "skip the non-silent cases" filter). Trailing-dot is the first silent strategy and `benefitsFromJSRetry == false`, so the factory NEVER repeats it as a ~9s WKWebView pre-stage (the NYT slowness). Tests: `BypassPlanTests`.
- `BypassURLs` (`BypassPlan.swift`) — the ONE strategy→URL mapper (`requestURL(for:article:)` silent, `loadURL(for:article:)` web), replacing the duplicated `switch strategy → URL` in `BypassRunner.run` + `webPreStageURLs`.
- `BypassStrategy` (`BypassStrategy.swift`) — the technique enum. Cases: `.jsonLDBody`, `.userAgent(CrawlerAgent)`, `.referer(RefererOrigin)`, `.trailingDotHost`, `.freshSession`, `.amp`, `.ampQuery` (the `?amp` variant, derived from the article URL alone — see the News Corp AU section above), `.waybackRaw`, `.waybackPrePaywall`, `.jinaReader`, `.ladderProxy(LadderProxy)`, `.directUnlock`, `.archiveToday`. `.directUnlock` + `.archiveToday` are the two WKWebView-only cases; every other case runs silently over URLSession — `BypassPlan`/`BypassRunner` switch on those two cases directly rather than through a shared predicate. `CrawlerAgent` — the nine fetcher identities (search crawlers googlebotDesktop/Mobile, bingbot, facebookbot; Google's own fetchers googleInspectionTool, googleReadAloud; the assistant fetchers claudeUser, openAIFileDownloader, xaiImageFetch), with the Googlebot XFF `66.249.66.1` on the four Google ones and none on the rest — plus `RefererOrigin` (google/facebook/twitter) and `LadderProxy.oneFt` (silent server-render proxy) carry the verified service URL builders. Which identities a given page is re-fetched as is `CrawlerIdentityLadder`'s decision, not a fixed list — see "One spoof is not a strategy" above.
- `BypassStrategySelector.strategies(for:directHTML:)` (`BypassStrategySelector.swift`) — PURE. `[]` when `BypassGate.decision(for:html:extracted:nil)` blocks a bypass (product/platform/readable/not-paywalled). A supported site rule always uses its direct-unlock pre-stage before archive.today; other eligible pages use archive.today (NYT retains its trailing-dot pre-stage). There is no user gate for on-device paywall unlocking.
  - The emitted order for an eligible page: `?amp` where the host renders by query, the fetcher-identity ladder (up to 4 `.userAgent` attempts — `CrawlerIdentityLadder`), `.waybackRaw`, `.waybackPrePaywall` (unless the page dates itself too recent to have a pre-wall era), then the browser tier — `.directUnlock` for a rule host, a client-refused host, or any ruleless host the archive reader has already opened, `.trailingDotHost` for the NYT family, and `.archiveToday` last. A rule's own request leg (its UA or referer) plus a forced JSON-LD reconstruction are added by `ArticleResolver`, not the selector, and fan out in the same tier.
  - The silent reads run over URLSession **from the user's own device IP**, which is the point for hard paywalls (esp. **WSJ**): WSJ/Reuters/etc. block the datacenter IPs archive.today and Wayback crawl from (verified: WSJ + Reuters 401 a datacenter IP regardless of UA; and archive.is returns `-32602 cannot archive` on new WSJ articles), so the archiver only gets a teaser/CAPTCHA loop, whereas an identity-spoofed cookieless read from the reader's residential/cellular IP *may* get the full article. Measured 2026-08-22 from one residential IP, WSJ answers 401 to all nine identities and Bloomberg 403 to all nine, so neither host is in the ladder's refusal table only because a 401 arrives in under 0.2s and one cheap probe is worth keeping. Every identity read is cookieless (`ArticleFetcher.fetchHTML(from:userAgent:xForwardedFor:)` uses an ephemeral session). Third-party reader/proxy services (`.jinaReader`/`.ladderProxy`/third-party pages) exist in the runner but the selector does not schedule them — only first-party reads + the public archives.
- `BypassRunner` (`BypassRunner.swift`, protocol `BypassRunning` + mock) — maps each SILENT strategy to a `HTMLFetching` call (URLs via `BypassURLs`) + the shared `ArticleExtraction.fetchAndExtract`, returning `ExtractedArticle?`; WKWebView-only strategies return nil. `.jsonLDBody` is zero-network (`extractFromJSONLD` forces the JSON-LD `articleBody` layer even on a paywalled-looking DOM).
- `HTMLFetching` protocol on `ArticleFetcher` (+ `MockArticleFetcher` in tests) so the resolver/runner are network-free in unit tests. Silent fetches: crawler UA/XFF, spoofed referer, ephemeral no-cookie session, `fetchWaybackRawHTML` (CDX newest-200 **raced against the Availability API** → raw `…/web/<ts>id_/<url>` replay, or IA's rewritten replay when Availability wins; pure parser `newestSnapshotTimestamp(fromCDXJSON:)`), `fetchWaybackPrePaywallHTML` (the OTHER end of the same history — CDX `limit=5` oldest-200 → the same raw replay, on the shorter speculative index budget and skipped outright when the capture is too recent to predate a wall; pure parsers `oldestSnapshotTimestamp(fromCDXJSON:)` + `captureCouldPredateAWall`; throws rather than falling back to the Availability API, which only answers "closest to now" and is what the newest attempt already tried), `fetchJinaReader`. (`fetchArchivedHTML` was removed — see above.)

Third-party service request formats (owner-required fallbacks): `1ft.io/<raw url>` (silent), `smry.ai/<raw url>` + `removepaywalls.com/<raw url>` (WKWebView, path prefix) + `www.removepaywall.com/search?url=<encoded>` (WKWebView, query param), Wayback raw (silent), archive.today (WKWebView terminal). All fail gracefully — a dead one falls through via the readability gate. Tests: `BypassStrategySelectorTests`, `BypassRuleTableTests`, `BypassRunnerTests`, `BypassServiceURLTests`, `WaybackCDXTests`, `JSONLDExtractorTests`, `TrailingDotBypassTests`, `ArchiveWebPreStageTests` (fixtures under `LunaTests/Fixtures/`).

`resolution(...)` counts an `ExtractedArticle` readable via the shared `ArticleExtraction.isReadableArticle` predicate (the only place that decision lives). Outcome → ingestor state:
- `.readable` → `.ready`.
- `.paywalled(title)` → `.needsCaptcha`.
- `.unreadable` → `.failed` **only for ordinary sites**. For a **hard-paywall host** (`ArticleFetcher.isHardPaywallHost` — WSJ/FT/NYT/Economist/Bloomberg/…) **or an archive.today URL** (`isArchiveTodayURL`), it parks as `.needsCaptcha` with a humanized placeholder title (`articleTitleGuess`, slug-derived, archive URLs unwrapped to the original via `originalURL(fromArchiveURL:)`). So a blocked WSJ/FT save offers the archive path instead of dropping into failed imports.

**The card wears a lock while it waits.** A `.needsCaptcha` article has no body, so its
card used to be a bare centred "Locked — tap to unlock", which read as a card that had
FAILED rather than one waiting on a tap. It now carries
`LockedCardOverlayView` (LunaDesignSystem): a large `lock.fill` in
`GlassStyle.lunaBrandAccent` over a wash of the same colour, both under 1.0 alpha — the
card is dimmed and watermarked, not replaced — with the caption beneath and the title
header still crowning it. The overlay sets `isUserInteractionEnabled = false`, which is
the load-bearing part: it covers the whole card, and the card's own **tap** (→
`unlockCurrentCardIfNeeded` → the archive reader) and **long-press** (→ Archive /
Delete, `cardContextMenu` — a locked save is not a failed save, so it keeps both verbs)
must pass straight through. An overlay that swallowed them would look perfectly right
and break both gestures; `LockedCardOverlayViewTests` hit-tests for exactly that.
The deck's **Share pill stays visible** too — `updateReaderChrome` normally hides it
along with the rest of the chrome when there's no reader, but a locked card still has a
URL and sharing it is the one thing that works before the unlock. It goes straight to
the SYSTEM sheet (`SendToFriendSheet.shareLink`), not `AppReaderShareProvider`'s ladder,
because a locked save has no extracted text, so no format can be exported — the same reasoning as the
failed card's share (`claudedocs/failed-saves.md`).

Opening a `.needsCaptcha` item (`ArticleCardsViewController.presentArchiveReader`) presents the WKWebView **`ArchiveWebReaderViewController`** (NOT SFSafariViewController — the host app can't read SFSafari's DOM, so it could never extract). It loads the exact snapshot when the saved URL is already archive.today, else `archive.is/newest/<canonical>`; persistent cookie store + device-matched Safari UA so a solved Cloudflare `cf_clearance` sticks. On `didFinish` with innerText > 1500 (and not the challenge page) it reads its own `outerHTML`, extracts, `saveContent`, and fires `onExtracted` → the host dismisses and reopens the now-`.ready` item in the native reader. An **"Open in Safari"** button (`onOpenInBrowser` → `SFSafariViewController`) is the escape hatch when the embedded view can't clear the gate. Tests: `ArticleFetcherTests` (host detection, archive-URL unwrap, title guess).

**Ordered WKWebView pre-stage list.** Before any archive.today navigation, the reader walks an ordered list of WKWebView pre-stage URLs — `ArchiveWebReaderViewController.webPreStageURLs(for:)` (pure, static, tested by `ArchiveWebPreStageTests`): the `BypassPlan.make(for:directHTML:nil).webPreStages` leg mapped to loadable URLs via `BypassURLs.loadURL`. The plan only includes a `.trailingDotHost` pre-stage when it did NOT run silently (it doesn't `benefitsFromJSRetry` — a pure origin trick returns the same wall in a browser), so a host like NYT whose rule leads with a silent trailing-dot goes silent-trailing-dot → (fail) → third-party pages → archive.today, skipping the ~9s redundant trailing-dot pre-stage (the speed fix). `.thirdPartyWeb` → smry.ai/removepaywall(s).com page URLs. archive.today (the terminal flow) is excluded; an archive.today URL yields no pre-stages. `checkStage` routes to `checkDirectBypassStage` while `isAttemptingDirectBypass`: poll the page's text length and `extractAndSave` (baseURL stays the canonical article URL); a readable extraction from ANY pre-stage finishes via the normal `onExtracted` path (no archive.today at all). If the current pre-stage doesn't yield a readable article within `bypassPollLimit` (≈9s), `advanceToNextPreStage` loads the next one; when the list is exhausted, `fallBackToArchiveFromBypass` switches to the standard archive.today flow (`loadArchive` + `resolveSnapshotInParallel`). The trailing-dot transform is the former NYT pre-stage, now emitted by the selector for any host with a `.trailingDotHost` strategy (NYT/WaPo/LAT/… per the rule table + the generic metered branch). Unit-tested (`TrailingDotBypassTests`, `ArchiveWebPreStageTests`).

**Pre-stage readiness needs PROSE, not a container.** `checkDirectBypassStage`'s probe
(`ArchiveWebReaderViewController.directBypassStageProbeJavaScript`, public so
`ArchiveDirectBypassReadinessTests` can evaluate it against fixture pages) used to
call the page ready as soon as `querySelector('article, …')` matched anything. WSJ
wraps TEASER CARDS in their own `<article>`, so on a page whose real body hadn't
hydrated the first match was a headline and a line of standfirst — the flow declared
success and the whole-document extraction saved teaser prose plus page furniture as
the article, clearing the readable gate on furniture alone. There was no retry and no
archive fallback, because nothing had failed. The probe now scans EVERY match and
requires one holding at least `ArticleContent.readableBodyThreshold` characters, so it
can never call a page ready that extraction would then reject; a thin teaser keeps
polling and falls through to the next pre-stage / archive.today. The archive.today
branch of `extractAndSave` picks the RICHEST matching container for the same reason
(it still isolates a node, so archive.today's own chrome stays walled off).

**Snapshot resolution (avoid the `/newest/` loop).** Hitting `archive.is/newest/<url>` cold triggers archive.today's self-reloading CAPTCHA loop. So the reader loads the **`archive.is/` homepage** and reaches the snapshot the way the site itself does: a **`pollTimer`** (1.3s; a timer, not `didFinish`, because clearing the CAPTCHA is often an in-page transition that fires no navigation callback) runs `checkStage()` → a JS probe returning `challenge` / `homepage:<len>` / `page:<len>`, mapped to an action by the pure, unit-tested **`decideStage(...)`** (see `ArchiveStageDecisionTests`). **Before** submitting (`!didLeaveHomepage`), a `homepage` stage (the `input[name=url]` search box is present = gate cleared) means **types the article URL into `input[name=url]` and submits the form** (`submitURLOnHomepage` — POSTs to `/submit/`, which 302-redirects to the existing snapshot for an already-archived page; this is exactly the working manual flow), or loads the TimeMap-resolved snapshot if one resolved first. **After** submitting, a lingering `homepage:<len>` is NOT re-treated as the homepage: archive.today's chrome carries that `input[name=url]` box on **every** page (homepage, the `/wip/` progress shell, AND the rendered snapshot), so it falls through to the same length gate as `page` — on `len>1500` it calls `extractAndSave`, whose `hasReadableBody` (≥600 block chars, not paywalled) is the final arbiter. This is what catches the **`/wip/` → article transition** (archive.today renders the saved article in place at the `/wip/<id>` URL, firing no navigation callback): the progress shell's request-log has no article blocks and fails the readability gate (keep polling), the rendered article passes and extracts → `onExtracted` closes the web view into the native reader. (Without this, the ever-present url-box pinned the spinner forever once `/wip/` rendered the article.) In parallel, `ArticleFetcher.resolveNewestArchiveSnapshot` (Memento TimeMap `/timemap/<url>` → `newestMemento(fromTimeMap:)`, a clean read endpoint off the CAPTCHA'd write path) is a best-effort fast path. See `archive-today-research.md` (DNS/EDNS + IP reputation are the real loop drivers; archive.today uses reCAPTCHA, which WKWebView *can* solve, not Turnstile).

**Hidden flow + escape hatches.** The raw archive.today navigation is covered by an opaque themed overlay (spinner, "Unlocking article…"); `checkStage` reveals the web view ONLY when `stage == challenge` (the user solves the CAPTCHA), re-covering for every automated step, then dismisses into the native reader. **The cover leaves WITH the controller, never before it** (`uncoversPageAfterExtraction`): a successful extraction used to un-hide the web view and then fire `onExtracted`, but that handler is precisely the thing that takes the controller away — the app dismisses the modal and opens the item's reader, the extensions swap it out of their nav stack — so the raw archive/publisher page played under the whole dismissal animation. Setting `onExtracted` now means the cover stays up through it (and the status cycler stops, so the wording can't change halfway down), showing whatever it was already showing. It comes off only where `onExtracted` is nil, i.e. the DEBUG roots, where the unlocked page is what the user reads. **Terminal failures display IN the overlay, not a popup** (`showTerminalMessage`): the spinner stops, the cover goes fully opaque, and it shows a message plus an **"Open in Safari"** button (hidden in extensions). Cases: (1) **rate-limit** — a 429 loop (≥3) or the **stall guard** (overlay covering the page ~30s without progress) shows the rate-limit guidance; (2) **un-archivable** — archive.today's capture-session error **"Error -32602: Invalid InterceptionId"** (probe stage `error`, matched on the code or the phrase) is terminal — no retry/solve helps — and shows "This site can't be archived right now."; (3) **JS/ad-blocker gate** — archive.today's "Please enable JS and disable any ad blocker" interstitial (probe stage `blocked`, matched on a SHORT body so real articles can't trip it) doesn't clear in a WKWebView (JS is on; we install no content blocker), so after `blockedPollLimit` (3 ticks ≈ 4s, tolerating a transient flash) it shows the same un-archivable message + Safari escape. `showTerminalMessage` invalidates the `pollTimer` and latches `didShowTerminalMessage` so no in-flight probe re-covers/re-drives the page; the timer is also invalidated in `viewDidDisappear`. The submit fills `input[name=url]` and submits immediately (no `submitid` wait — that was the build-79 "spinner forever" regression).

The archive cover starts with a 99% opaque background. Tapping it five times lowers
that background to 10% for the current session and disables its touch handling, so
scroll gestures pass through to the archive web view.

**Safari imitation (best-effort).** A WKWebView can't BE the Safari process like SFSafariViewController, but `ArchiveWebReaderViewController` injects an `atDocumentStart` user script (all frames) defining `navigator.standalone = false` — present in real Safari, `undefined` in a bare WKWebView, and the single most reliable webview tell Cloudflare cross-references against our Safari UA. No `WKScriptMessageHandler` is registered, so `window.webkit.messageHandlers` stays absent too. (Background: SFSafari/Safari TLS+HTTP2 fingerprints match a WKWebView's on iOS — same OS stack — so the difference is the JS/runtime layer, which we can only partly mask.)

**Every paywalled save routes here.** Because all six surfaces share `IngestPipeline`, a genuine paywall classifies as `Outcome.needsArchive(title)` identically everywhere: the main app marks `.needsCaptcha`; the share extension (`ShareOutcomePresenter`) marks `.needsCaptcha` + presents the archive reader inline (`presentArchiveReaderForCaptcha`); the action-extension reader (`ShareReaderViewController`) presents the archive reader and sets `onExtracted` to swap the web view for the native reader once the CAPTCHA is solved. So a WSJ/FT page saved by any method (action ext, share ext, URL paste, friend share) opens the archive CAPTCHA reader on first open and lands in the native reader after solving — and a product page shared via ANY method is saved as a price tracker, never paywall-treated.

A **second, real-Safari path** for paywalled articles (the LunaSafari "Read in Luna" button) is documented in `safari-extension.md`.

## Tests

`LunaTests/RSVPEngineTests.swift` (ORP, Words timing, flags, skip math). `LunaTests/ChunkPlannerTests.swift` (phrase tiling/budget, sentence/phrase-starter breaks, never-ends-on-a-binder, difficulty-weighted timing + floor). `LunaTests/ReadingHeuristicsTests.swift` (function-word classification, syllables, difficulty ordering). `LunaTests/ReaderScreenTests.swift` (scroll / RSVP-words / RSVP-phrases snapshots, 2-segment mode switcher). `LunaTests/ArticleExtractorTests.swift` (layering, junk stripping, archived-page gate/comment rejection).

## Reader appearance (Settings)

`ReaderSettings`: fontScale (S/M/L/XL segmented) and font (`ReaderFont` — bundled Lexend, Literata, and Noto Sans, plus the iOS System/New York faces; Lexend is the default). Bundled font files and their SIL Open Font License text live in `Luna/Resources/Fonts` (shared by the four content apps) and `LunaWriter/Fonts` (Writer's own copy); they land at the app bundle root, and `ReaderFont` registers them from the CONTAINING app's bundle, so each extension reads its host app's copy instead of carrying one. Each bundled font is subset to Latin, Greek, and Cyrillic script coverage (`scripts/subset_fonts.sh`, source fonts in `Design/Fonts/Full`); a character outside those scripts falls back to the system font. The legacy `useSerifFont` value is retained for compatibility but no longer controls the default. The renderer reads font settings at render time and multiplies fontScale by the CLAMPED system Dynamic Type scale (`ReaderSettings.systemTypeScale`, 0.85…1.6, so accessibility sizes are honored without breaking the card column). Reading time and progress remain visible in article rows but are no longer user settings. The Reader settings page also owns link preload depth and Wi-Fi-only controls.

## Read-aloud (LunaReaderUI/SpeechController.swift)

AVSpeechSynthesizer, block-per-utterance. Scroll reader: floating glass speaker button → footer controls (paragraph skip ±, play/pause, rate cycle 0.8/1/1.2/1.5×); current word highlighted and auto-centered (follow disabled when the user drags, re-enabled on control taps); resume position (`lastSpokenWordIndex`) persisted and highlighted on open until first user scroll. Background playback: `UIBackgroundModes audio`, AVAudioSession `.playback/.spokenAudio`, MPRemoteCommandCenter + NowPlaying. RSVP: speaker toggle speaks whole SENTENCES (natural prosody, normal pace) and flashes each word via `willSpeakRangeOfSpeechString` offsets; WPM ignored. No newer synthesis API exists in the iOS 26/27 SDKs (AVSpeechSynthesizer remains the system API). Word indices shared via `LunaReaderUI/WordMap.swift` (built from `RenderedArticle.blockTextRanges`; same tokenization as RSVPEngine).

### TTS engines (`LunaReaderUI/SpeechEngine.swift` + Settings → Audio)

Voice is abstracted behind `SpeechEngine` (protocol) with `VoiceEngineKind { basic, appleEnhanced }`. There are NO downloadable/neural voices — Luna only uses OS-resident Apple voices (the former Piper/Kokoro Hugging-Face download stack and `VoiceModelRegistry`/`VoiceModelDownloadManager`/`NeuralSpeechEngines` were removed). Both engines drive the SAME `AVSpeechSynthesizer` by CONFIGURING the utterance (voice + rate) via `configure(_:rate:)`, so `willSpeakRangeOfSpeechString` keeps firing and word highlighting works identically. `SpeechController` and RSVP resolve the engine per play session via `SpeechEngineFactory.resolveSelected()`, which is simply "the enhanced Apple voice if one is installed, otherwise basic" — identical in the app and its extensions. Engines:
- **basic** (`BasicSpeechEngine`): system default voice. Always available. The fallback when no enhanced voice is installed.
- **appleEnhanced** (`AppleEnhancedEngine`): best installed enhanced/premium voice for the locale (premium > enhanced). "Availability" = such a voice is installed; apps CANNOT download Apple voices — the user installs them in iOS Settings → Accessibility → Spoken Content → Voices.

`VoiceModelStore` (App Group `group.com.hsanabria.luna`) holds only `hasSeenVoicePrompt` and the convenience `isAppleEnhancedInstalled` check (no engine selection, no on-disk models). The Voice section is inline on `AudioSettingsScreen`: it shows whether an enhanced voice is installed and an "Install Enhanced Voices" row that deep-links to iOS Settings via `VoiceInstallLink.open()` (tries `App-Prefs:root=ACCESSIBILITY` → `App-Prefs:` → `openSettingsURLString`). **First-run prompt**: the first time read-aloud starts in the app, `VoiceFirstRunPrompt.showIfNeeded` shows a one-time non-blocking "Better Voices Available" alert (playback proceeds with the standard voice) gated by `hasSeenVoicePrompt`; "Open Settings" now opens the Audio page.

## Inline reader content

The card is a single scrollable+navigable `WKWebView` (WebJunkBlocker strips junk/overlays); links inside it navigate the web view in place rather than recursing into more overlays. (Earlier builds extracted an article-like page into a nested viewport-floating text view; the current split model uses the web view directly so it can scroll and navigate independently — far simpler than the old single-outer-scroll viewport hack.) `LunaDesignSystem/ReaderDepth.swift` still tints the card background to the reader's depth-0 color (dark-mode aware).

## Position memory

The scroll reader restores `lastScrollOffset` when the saved word is still visible
there in the current layout. If rewrapping moved the passage offscreen, it uses
`lastWordIndex` to bring the passage back into view. The centered card checkpoints
its position before an incoming save rebuilds the deck and when the app backgrounds.
Read-aloud persists `lastSpokenWordIndex` on close; first-ever audio playback and first-ever RSVP entry start from the first fully-visible word when there's no saved position.

## TextKit note

Reader AND all overlay slices force TextKit 1 at creation (`_ = textView.layoutManager` before text is set): a mid-session TK2→TK1 flip re-breaks lines and visibly shifts text. Slices re-assert driven offsets post-install and on scroll (UITextView clamps programmatic offsets against a stale contentSize on its first layout pass).

## Progressive (two-phase) scroll-reader load

The scroll reader's first-open cost was laying out an ENORMOUS attributed string in the `UITextView` (TextKit glyph generation is O(text length)) — a long article stalled behind the entry animation. `ScrollReaderViewController` now loads in two phases:

- **Phase 1 (instant)**: `init` renders only a leading PREFIX via `ArticleTextRenderer.render(_:characterBudget:)` (budget `ScrollReaderViewController.prefixCharacterBudget` = 700 chars — one+ screen of serif body text; the budget-crossing block is included whole, and `isComplete` reports whether truncation happened). Laying out a few hundred characters is near-instant, so the reader paints immediately.
- **Phase 2 (after entry animation)**: `prepareFullContent()` builds the FULL attributed string off the main actor, then on main swaps it in inside `UIView.performWithoutAnimation`, restoring the captured `contentOffset`. Because the prefix is a STRICT prefix, the leading layout is identical, so the swap is seamless (a `WordMap`-anchored fallback re-positions in the rare case the user was at the bottom of the short prefix). Attribute construction, image decoding and `WordMap` construction run on the
worker using a captured trait collection and image-width budget. Reuse cancels
the pending request, and a canceled worker result cannot overwrite the next
article. Only the final live TextKit update runs on main. The share footer and resume highlight wait for the full word map; inline-image recovery starts immediately, independently of Phase 2. `updateReadPullPrompt` is gated on full-content load so a short prefix isn't mistaken for the whole article.

**Entry-animation hooks** (each calls `prepareFullContent()`, which is idempotent): the standard `ReaderViewController` push (via `ScrollReaderViewController.viewDidAppear`'s transition coordinator — the reader self-triggers regardless of host as a backstop); the split inline reader (`SplitWebOverlayViewController.animateOpen` completion → `InlineReaderPageViewController.entryAnimationDidFinish()`); and the RabbitHole stacked reader (`RabbitHoleReaderViewController` root via `viewDidAppear`, dives via the `runTransition` completion → `RabbitHoleLayerViewController.entryAnimationDidFinish()`). **Phase 2 is SKIPPED** when the prefix already covers a short article, and the FULL render is done up front (no prefix) for read-aloud (audio reads the whole article from the top) and for opens that restore a saved/carried position beyond the prefix (`openPositionLikelyBeyondPrefix`). Tests: `ArticleTextRendererProgressiveTests`.

The Reader carousel adds a stricter host gate around the same mechanism. Side cards and mini-carousel previews mount the real `RabbitHoleReaderViewController`, but `defersFullContentUntilPrimary` keeps ordinary appearance callbacks at Phase 1. When the exact preview controller is promoted into the centered slot, `activatePrimaryContent()` permanently opens the gate for its current and future inline layers and starts Phase 2. Thus the visible preview window is identical to the selected card without paying whole-document text-layout and image-loading costs while scrubbing. Deep saved-position restores remain the exception because Phase 1 must contain the requested viewport.

**That gate is opened by ONE appearance callback, so a reparented deck must be
given it back.** `CardCarouselViewController` promotes its centered slot from
`viewDidAppear` (and from `reloadData` when already visible) — nothing retries, by
design: re-running `cardDidBecomeCentered()` would restart a media card's
playback. Onboarding, though, mounts the production root as a HIDDEN CHILD long
before the handoff (`mountCompletedRootIfNeeded`, so the deck can be laid out and
snapshotted for the app-switcher hop), which leaves UIKit with an appearance
transition in flight — `viewWillAppear` delivered, `viewDidAppear` not. Reparenting
mid-transition unbalances that bookkeeping and the tree settles in the
**disappeared** state while its views are on screen: `viewDidAppear` never arrives
at all, `isViewVisible` stays false, the centered card is never promoted, and EVERY
card sits on its 700-character Phase-1 prefix until the app is force-quit (which is
exactly how the bug read from the outside — "saves are dropping most of their
content"). `AppOnboardingCompletionTransition.install` therefore drives the
transition itself (`beginAppearanceTransition(true)` / `endAppearanceTransition()`)
after installing the root, but only when the root actually WAS reparented — the
freshly-built root of the external-save path gets its appearance from UIKit
normally. Tests: `OnboardingHandoffFullContentTests` (cold-launch baseline, the
fresh-root handoff, and the preloaded-root handoff that regressed).

Validation (23 October 2026): 109 focused simulator tests pass, including
animated retained-line screen positions, gradual incoming widths, fixed fragment
geometry during scrolling, title visibility after chrome restoration, real window
resize anchoring, and cancellation when a reader is reused during full rendering.

iPad window cleanup (2026-10-24): RSVP word and phrase fonts follow the reader column after layout and window resizing. Deferred full-content images use the reader width when available; persistent chrome hit testing uses the current window. An empty library keeps its utility/welcome card centered at full card size, then restores adaptive previews when saves arrive. Twelve focused iPad layout/geometry regressions passed on iPadOS 27 Simulator.
