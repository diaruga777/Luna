//
//  ArticleCardsChromeTests.swift
//  LunaTests
//


import LunaArchiveReader
import LunaModels
import LunaStorage
import UIKit
import XCTest
@testable import Luna
@testable import LunaDesignSystem
@testable import LunaGaze
@testable import LunaReaderUI

final class ArticleCardsChromeTests: XCTestCase {

    override func tearDown() {
        SavesStore.shared.seedForTesting(items: [], contents: [:])
        super.tearDown()
    }

    @MainActor
    func testScrubRendersArticleViewportAndDefersFullContentUntilCommit() throws {
        let installed = CardKindPresenters.article
        defer { CardKindPresenters.article = installed }
        CardKindPresenters.article = ArticleCardPresenter()
        let items = (0..<8).map { index in
            SavedItem(seed: "scrub-article-\(index)",
                      urlString: "https://example.com/scrub-\(index)",
                      title: "Rendered article \(index)", dateAdded: Date(), state: .ready,
                      wordCount: 480)
        }
        SavesStore.shared.seedForTesting(items: items, contents: Dictionary(
            uniqueKeysWithValues: items.map { ($0.id, UITestFixtures.sampleArticleContent(title: $0.title!)) }))
        let deck = ArticleCardsViewController()
        let window = UITestSupport.host(deck)
        defer { window.isHidden = true }
        deck.carousel.reloadData(centeringAt: 0)
        deck.carousel.beginAppearanceTransition(true, animated: false)
        deck.carousel.endAppearanceTransition()
        let mounted = Set(deck.carousel.children.map(ObjectIdentifier.init))
        let scrubber = try XCTUnwrap(firstSubview(of: CarouselScrubberView.self, in: deck.carousel.view))
        scrubber.delegate?.scrubber(scrubber, didPreview: 6)
        window.layoutIfNeeded()
        let previews = deck.carousel.children.compactMap { $0 as? ReaderCardContentViewController }
            .filter { !mounted.contains(ObjectIdentifier($0)) }
        XCTAssertEqual(previews.count, 3)
        for card in previews {
            let reader = try XCTUnwrap(card.rabbitHoleReader?.focusedScrollReader)
            XCTAssertFalse(card.isCentered)
            XCTAssertTrue(reader.defersAutomaticFullContentLoad)
            XCTAssertFalse(reader.didLoadFullContentForTesting)
            XCTAssertGreaterThan(reader.renderedTextLengthForTesting, 100,
                                 "The preview must contain rendered body text, not just a title")
        }
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: deck.carousel.view.bounds).image { context in
            deck.carousel.view.layer.render(in: context.cgContext)
        })
        attachment.name = "Article scrub viewport"
        attachment.lifetime = .keepAlways
        add(attachment)
        scrubber.delegate?.scrubber(scrubber, didCommit: 6)
        let committed = try XCTUnwrap(deck.carousel.contentController(at: 6) as? ReaderCardContentViewController)
        XCTAssertTrue(previews.contains { $0 === committed })
        XCTAssertFalse(try XCTUnwrap(committed.rabbitHoleReader?.focusedScrollReader).defersAutomaticFullContentLoad)
    }

    @MainActor
    func testIncomingEmailCheckpointsTheOutgoingArticlesReadingPosition() throws {
        let item = SavedItem(seed: "reading-before-email",
                             urlString: "https://example.com/reading-before-email",
                             title: "Reading before email", dateAdded: Date(), state: .ready,
                             wordCount: 6_000)
        let content = ArticleContent(title: item.title!, blocks: [.init(
            kind: .paragraph, text: String(repeating: "An article with a place worth keeping. ", count: 1_000),
            links: [])])
        SavesStore.shared.seedForTesting(items: [item], contents: [item.id: content])
        let deck = ArticleCardsViewController()
        deck.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        deck.beginAppearanceTransition(true, animated: false)
        deck.endAppearanceTransition()
        deck.view.layoutIfNeeded()
        let card = try XCTUnwrap(deck.carousel.contentController(at: deck.carousel.currentIndex)
            as? ReaderCardContentViewController)
        XCTAssertTrue(card.isCentered)
        let reader = try XCTUnwrap(card.rabbitHoleReader?.focusedScrollReader)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: reader.view))
        text.contentOffset.y = 2_000
        let word = try XCTUnwrap(reader.currentReadingWordIndex)
        XCTAssertGreaterThan(word, 100)

        var email = SavedItem(urlString: "https://example.com/new-email")
        email.captureSource = .email
        SavesStore.shared.upsertForTesting([email])
        _ = SavesStore.shared.saveContent(UITestFixtures.sampleArticleContent(title: "New mail"), for: email)
        deck.reload()
        XCTAssertEqual(deck.slots[deck.carousel.currentIndex - deck.cardOffset].id, email.id)

        let persisted = try XCTUnwrap(SavesStore.shared.item(withID: item.id))
        XCTAssertEqual(persisted.lastWordIndex, word)
        XCTAssertEqual(persisted.lastScrollOffset ?? 0, 2_000, accuracy: 1)

        XCTAssertTrue(deck.centerCard(onItemID: item.id))
        deck.view.layoutIfNeeded()
        let reopenedCard = try XCTUnwrap(deck.carousel.contentController(
            at: deck.carousel.currentIndex) as? ReaderCardContentViewController)
        let reopened = try XCTUnwrap(reopenedCard.rabbitHoleReader?.focusedScrollReader)
        reopenedCard.view.layoutIfNeeded()
        reopened.view.layoutIfNeeded()
        let reopenedText = try XCTUnwrap(firstSubview(of: UITextView.self, in: reopened.view))
        XCTAssertGreaterThan(reopenedText.bounds.height, 100)
        XCTAssertEqual(reopenedText.contentOffset.y, 2_000, accuracy: 1)
        XCTAssertEqual(reopened.currentReadingWordIndex, word)
    }

    func testModeSwitcherReplacesMiniCarouselOnlyDuringImmersion() throws {
        let item = SavedItem(
            seed: "bottom-mode-switcher",
            urlString: "https://example.com/bottom-mode-switcher",
            title: "Bottom Mode Switcher",
            dateAdded: Date(),
            state: .ready,
            wordCount: 480)
        let content = UITestFixtures.sampleArticleContent(title: "Bottom Mode Switcher")
        SavesStore.shared.seedForTesting(
            items: [item], contents: [item.id: content])

        let controller = ArticleCardsViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()

        let modeSwitcher = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? LunaSegmentedControl }.first)
        let miniCarousel = try XCTUnwrap(
            firstSubview(of: CarouselScrubberView.self, in: controller.carousel.view))
        let settings = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Settings" })
        let share = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Share" })

        XCTAssertEqual(modeSwitcher.center.y, settings.center.y, accuracy: 0.5)
        XCTAssertEqual(miniCarousel.frame.minX, settings.frame.maxX, accuracy: 0.5)
        XCTAssertEqual(miniCarousel.frame.maxX, share.frame.minX, accuracy: 0.5)
        XCTAssertTrue(allSubviews(in: miniCarousel).allSatisfy { !($0 is UIVisualEffectView) })
        XCTAssertGreaterThan(modeSwitcher.frame.minY, controller.view.bounds.midY)
        XCTAssertEqual(modeSwitcher.alpha, 0, accuracy: 0.001)
        XCTAssertFalse(modeSwitcher.isUserInteractionEnabled)
        let searchHint = try XCTUnwrap(allSubviews(in: miniCarousel).first {
            $0.accessibilityIdentifier == "carousel.librarySearchHint"
        })
        XCTAssertFalse(searchHint.isHidden)
        XCTAssertTrue(searchHint.isDescendant(of: miniCarousel),
                      "search hint must inherit the strip's immersion fade and drift")
        XCTAssertEqual(miniCarousel.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(miniCarousel.transform, .identity)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(modeSwitcher.alpha, 1, accuracy: 0.001)
        XCTAssertTrue(modeSwitcher.isUserInteractionEnabled)
        XCTAssertEqual(modeSwitcher.transform, .identity)
        XCTAssertEqual(miniCarousel.alpha, 0, accuracy: 0.001)
        XCTAssertEqual(miniCarousel.transform.ty, 8, accuracy: 0.001)

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(modeSwitcher.alpha, 0, accuracy: 0.001)
        XCTAssertFalse(modeSwitcher.isUserInteractionEnabled)
        XCTAssertEqual(modeSwitcher.transform.ty, 8, accuracy: 0.001)
        XCTAssertEqual(miniCarousel.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(miniCarousel.transform, .identity)
    }

    func testWideScrollCardTapExpandsToSmallScreenInsetsAndSecondTapRestores() throws {
        let controller = makeArticleController(
            seed: "wide-tap-immersion",
            title: "Wide Tap Immersion",
            size: CGSize(width: 1_024, height: 768))
        let resting = try XCTUnwrap(
            controller.carousel.restingCenteredCardFrame(in: controller.view))
        let liveCard = try XCTUnwrap(
            controller.carousel.cardView(at: controller.carousel.currentIndex))
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        let expanded = liveCard.convert(liveCard.bounds, to: controller.view)
        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(expanded.minX, 16, accuracy: 0.5)
        XCTAssertEqual(expanded.maxX, controller.view.bounds.maxX - 16, accuracy: 0.5)
        XCTAssertGreaterThan(expanded.width, resting.width)

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        let restored = liveCard.convert(liveCard.bounds, to: controller.view)
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(restored.minX, resting.minX, accuracy: 0.5)
        XCTAssertEqual(restored.width, resting.width, accuracy: 0.5)
    }

    /// The read-aloud and back circles belong to the CARD's top corners, not the
    /// screen's: the card sits `peek + edgeGap` inside the screen edges, so
    /// screen-relative insets left them straddling its rim (half the circle
    /// outside the card on both axes).
    func testTopChromeCirclesSitInsideTheCenteredCardsTopCorners() throws {
        let controller = makeArticleController(seed: "top-chrome", title: "Top Chrome")
        let card = try XCTUnwrap(
            controller.carousel.restingCenteredCardFrame(in: controller.view))
        let audio = try chromeButton(labelled: "Read Aloud", in: controller)
        let back = try chromeButton(labelled: "Back", in: controller)
        let audioFrame = audio.convert(audio.bounds, to: controller.view)
        let backFrame = back.convert(back.bounds, to: controller.view)

        XCTAssertEqual(audioFrame.maxX, card.maxX - 12, accuracy: 0.5)
        XCTAssertEqual(audioFrame.minY, card.minY + 12, accuracy: 0.5)
        XCTAssertEqual(backFrame.minX, card.minX + 12, accuracy: 0.5)
        XCTAssertEqual(backFrame.minY, card.minY + 12, accuracy: 0.5)
        XCTAssertTrue(
            card.insetBy(dx: -0.5, dy: -0.5).contains(audioFrame),
            "the circle must be wholly inside the card, not over its edge")
        XCTAssertTrue(card.insetBy(dx: -0.5, dy: -0.5).contains(backFrame))
    }

    /// The glass configuration is a capsule, so the circles are only round while
    /// they stay square — a width free to follow the glyph turned read-aloud
    /// into an oval the moment the wider `speaker.wave.2` was swapped in.
    func testTopChromeCirclesStaySquareThroughTheWidestGlyph() throws {
        let controller = makeArticleController(seed: "chrome-circle", title: "Chrome Circle")
        let audio = try chromeButton(labelled: "Read Aloud", in: controller)

        XCTAssertEqual(audio.frame.width, audio.frame.height, accuracy: 0.5)
        XCTAssertEqual(audio.frame.width, 38, accuracy: 0.5)

        audio.setImage(UIImage(systemName: "speaker.wave.2"), for: .normal)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        XCTAssertEqual(audio.frame.width, audio.frame.height, accuracy: 0.5)
        XCTAssertEqual(audio.frame.width, 38, accuracy: 0.5)
    }

    /// Dismissing the card chrome widens the card, which would run its text
    /// under the read-aloud circle's card-corner seat. Immersion parks the
    /// circle at the safe screen top-right with its usual 12pt corner inset,
    /// keeps it tappable beyond the chrome row's bounds, and returns it to the
    /// card corner with the chrome.
    func testImmersionParksReadAloudCircleAtSafeScreenCornerAndRestoresIt() throws {
        let controller = makeArticleController(seed: "audio-corner", title: "Audio Corner")
        let card = try XCTUnwrap(
            controller.carousel.restingCenteredCardFrame(in: controller.view))
        let audio = try chromeButton(labelled: "Read Aloud", in: controller)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertTrue(controller.carousel.isImmersed)
        let parked = audio.convert(audio.bounds, to: controller.view)
        XCTAssertEqual(parked.maxX, controller.view.bounds.maxX - 12, accuracy: 0.5)
        XCTAssertEqual(
            parked.minY, controller.view.safeAreaInsets.top + 12, accuracy: 0.5)
        let hit = controller.view.hitTest(
            CGPoint(x: parked.midX, y: parked.midY), with: nil)
        XCTAssertTrue(
            hit === audio || hit?.isDescendant(of: audio) == true,
            "the parked circle must stay tappable beyond the chrome row's bounds")

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertFalse(controller.carousel.isImmersed)
        let restored = audio.convert(audio.bounds, to: controller.view)
        XCTAssertEqual(restored.maxX, card.maxX - 12, accuracy: 0.5)
        XCTAssertEqual(restored.minY, card.minY + 12, accuracy: 0.5)
    }

    /// The footer veil is the one screen-level view that covers the scrub strip
    /// and nothing above it, and it is raised only from the immersion callbacks
    /// — so a card torn down while immersed strands it opaque and the strip
    /// reads as blacked out. An un-immersed deck must never carry it.
    func testFooterVeilCannotOutliveImmersionOverTheScrubStrip() throws {
        let controller = makeArticleController(seed: "footer-veil", title: "Footer Veil")
        let strip = try XCTUnwrap(
            firstSubview(of: CarouselScrubberView.self, in: controller.carousel.view))
        let veil = try XCTUnwrap(
            controller.view.subviews.first {
                type(of: $0).description().contains("ReaderFooterContentFade")
            },
            "the footer veil should be mounted above the carousel")
        let stripFrame = strip.convert(strip.bounds, to: controller.view)
        let veilFrame = veil.convert(veil.bounds, to: controller.view)

        XCTAssertTrue(
            veilFrame.intersects(stripFrame),
            "this test is only meaningful while the veil spans the strip's band")
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)

        // Strand it the way a teardown mid-immersion does, then hand the deck
        // either of the two beats that cannot coincide with an immersion
        // animation.
        veil.alpha = 1
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)

        veil.alpha = 1
        NotificationCenter.default.post(name: .savesChanged, object: nil)
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)
    }

    /// A card paged away keeps reading activity for the whole turn: the pan
    /// deliberately leaves an earlier flick's momentum alone, and the card only
    /// stops reporting when the transition settles. The deck refuses immersion
    /// for as long as the turn owns it, and this screen's own chrome — above
    /// all the footer veil, which is opaque — must refuse with it. Applied to
    /// half the state, the swipe ended on a black band over the scrub strip of
    /// a deck that was never immersed.
    @MainActor
    func testDeckPagingIgnoresImmersionReportedByTheCardItIsPagingAway() throws {
        let controller = try makePagedArticleController(seed: "page-decel")
        let carousel = controller.carousel
        let outgoing = try XCTUnwrap(
            carousel.contentController(at: carousel.currentIndex)
                as? ReaderCardContentViewController)
        let veil = try footerVeil(in: controller)
        let strip = try XCTUnwrap(
            firstSubview(of: CarouselScrubberView.self, in: carousel.view))
        let start = carousel.currentIndex

        carousel.page(by: 1)
        XCTAssertEqual(
            carousel.currentIndex, start,
            "the eclipse must be in flight — it swaps cards at its zenith, so an "
                + "index that already moved means this ran the plain jump instead")

        controller.readerCard(outgoing, didChangeImmersion: true, extendsCard: true)

        XCTAssertFalse(carousel.isImmersed)
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)

        RunLoop.current.run(until: Date().addingTimeInterval(CardEclipseTransition.duration + 0.4))

        XCTAssertEqual(carousel.currentIndex, start + 1)
        XCTAssertFalse(carousel.isImmersed)
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)
        XCTAssertEqual(strip.alpha, 1, accuracy: 0.001)
    }

    /// The transition exists only from the pan's first touch-move; the deck is
    /// already committed to paging one frame earlier. A reader decelerating hard
    /// reports every ~100pt of travel, so it lands in that frame often enough to
    /// be the reproduction: it faded the INCOMING card as a peek, and the card
    /// then arrived at centre invisible.
    @MainActor
    func testAcceptedPageSwipeRefusesImmersionBeforeItsTransitionExists() throws {
        let controller = try makePagedArticleController(seed: "page-gesture")
        let carousel = controller.carousel
        let card = try XCTUnwrap(
            carousel.contentController(at: carousel.currentIndex)
                as? ReaderCardContentViewController)
        let veil = try footerVeil(in: controller)
        let peek = try XCTUnwrap(carousel.cardView(at: carousel.currentIndex + 1))

        carousel.setPagingGestureForTesting(true)
        defer { carousel.setPagingGestureForTesting(false) }
        controller.readerCard(card, didChangeImmersion: true, extendsCard: true)

        XCTAssertFalse(carousel.isImmersed)
        XCTAssertEqual(veil.alpha, 0, accuracy: 0.001)
        XCTAssertEqual(peek.alpha, 1, accuracy: 0.001)
    }

    /// Immersion retires the deck's PEEKS. The card at centre is not one of
    /// them, whatever it was a moment ago — a card that faded as a peek and then
    /// became the centered card under an immersed deck used to keep its alpha of
    /// zero, leaving a black hole where the card should be.
    @MainActor
    func testCenteredCardIsVisibleUnderAnImmersedDeck() throws {
        let controller = try makePagedArticleController(seed: "immersed-centre")
        let carousel = controller.carousel
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        // Exercise deck visibility directly: the initial slot can be the utility
        // card, whose tap opens its own flow instead of immersing the reader.
        XCTAssertTrue(carousel.setImmersed(true, extendsCard: true, animated: false))
        XCTAssertTrue(carousel.isImmersed)

        let centered = try XCTUnwrap(carousel.cardView(at: carousel.currentIndex))
        // Stand in for the card's own history as a faded peek.
        centered.alpha = 0
        carousel.view.setNeedsLayout()
        carousel.view.layoutIfNeeded()

        XCTAssertEqual(centered.alpha, 1, accuracy: 0.001)
    }

    private func footerVeil(in controller: ArticleCardsViewController) throws -> UIView {
        try XCTUnwrap(
            controller.view.subviews.first {
                type(of: $0).description().contains("ReaderFooterContentFade")
            },
            "the footer veil should be mounted above the carousel")
    }

    @MainActor
    func testSaveChangeDuringPageRefreshesTheCardThatActuallySettles() throws {
        let controller = try makePagedArticleController(seed: "swipe-refresh")
        let carousel = controller.carousel
        let target = carousel.currentIndex + 1
        var updated = try XCTUnwrap(SavesStore.shared.items().first)
        updated.title = "Updated while paging"
        let settled = expectation(description: "page and pending refresh settled")

        carousel.page(by: 1) { settled.fulfill() }
        XCTAssertNotEqual(carousel.currentIndex, target)
        SavesStore.shared.upsertForTesting([updated])
        NotificationCenter.default.post(name: .savesChanged, object: nil)

        wait(for: [settled], timeout: 4)
        XCTAssertEqual(carousel.currentIndex, target)
        XCTAssertTrue(controller.slots.contains { $0.fingerprint.contains("Updated while paging") })
    }

    /// A deck with room to page, in a window — the eclipse runs only on screen.
    @MainActor
    private func makePagedArticleController(
        seed: String, size: CGSize = CGSize(width: 402, height: 874)
    ) throws -> ArticleCardsViewController {
        let items = (0..<3).map { index in
            SavedItem(
                seed: "\(seed)-\(index)",
                urlString: "https://example.com/\(seed)-\(index)",
                title: "Paged Article \(index)",
                dateAdded: Date().addingTimeInterval(TimeInterval(index)),
                state: .ready,
                wordCount: 480)
        }
        var contents: [UUID: ArticleContent] = [:]
        for item in items {
            contents[item.id] = UITestFixtures.sampleArticleContent(title: item.title ?? "")
        }
        SavesStore.shared.seedForTesting(items: items, contents: contents)

        let controller = ArticleCardsViewController()
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = controller
        window.isHidden = false
        addTeardownBlock { window.isHidden = true }
        controller.view.layoutIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        XCTAssertNotNil(
            controller.carousel.cardView(at: controller.carousel.currentIndex + 1),
            "these tests need a card to page to")
        return controller
    }

    /// Scoped to the deck's own chrome row: the card's nested reader carries
    /// buttons with the same labels (hidden while the row drives them).
    private func chromeButton(
        labelled label: String, in controller: ArticleCardsViewController
    ) throws -> UIButton {
        let row = try XCTUnwrap(
            allSubviews(in: controller.view)
                .first { $0.accessibilityIdentifier == "cards.readerChromeRow" },
            "the deck's screen-level chrome row should be mounted")
        return try XCTUnwrap(
            row.subviews.compactMap { $0 as? UIButton }
                .first { $0.accessibilityLabel == label },
            "the \(label) chrome circle should be mounted")
    }

    func testWidePreviewShowsItsTitleAndExpandsFromSecondRow() throws {
        let title = "A title visible in the library"
        let controller = makeArticleController(seed: "wide-preview-title", title: title,
                                               size: CGSize(width: 1024, height: 1200))
        controller.view.layoutIfNeeded()
        let carousel = controller.carousel
        // Slot zero is the utility tile; the first saved article is in row two.
        let card = try XCTUnwrap(carousel.cardView(at: 1))
        let content = try XCTUnwrap(carousel.contentController(at: 1) as? ReaderCardContentViewController)
        let headers = headerViews(labelled: title, in: content.view)
        XCTAssertTrue(headers.contains {
            $0.alpha > 0.01 && $0.convert($0.bounds, to: content.view).intersects(content.view.bounds)
        }, "each unselected preview must show its title")
        let grid = try XCTUnwrap(card.superview as? UIScrollView)
        let frame = card.frame
        carousel.page(by: 1)
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animations) }
        controller.carousel(carousel, didTapCenteredCardAt: 1)
        XCTAssertTrue(carousel.isImmersed)
        XCTAssertGreaterThan(card.bounds.height, frame.height)
        XCTAssertGreaterThan(card.bounds.width, frame.width)
        controller.carousel(carousel, didTapCenteredCardAt: 1)
        XCTAssertFalse(carousel.isImmersed)
        XCTAssertTrue(card.superview === grid)
        XCTAssertEqual(card.frame, frame)
    }

    @MainActor
    func testScrollDrivenCardExpansionPreservesBodyLinesAndVisibleTitle() throws {
        let title = "A deliberately long article title whose existing lines stay fixed during scrolling"
        let controller = makeArticleController(seed: "scroll-stable-card", title: title)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let reader = try XCTUnwrap(card.rabbitHoleReader?.focusedScrollReader)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        let scrollingTitle = try XCTUnwrap(headerViews(labelled: title, in: card.view)
            .first { hasScrollViewAncestor($0) })
        text.contentOffset.y = -text.adjustedContentInset.top + 60
        let oldTitleWidth = scrollingTitle.bounds.width
        let manager = text.layoutManager
        manager.ensureLayout(for: text.textContainer)
        let glyph = manager.glyphIndex(for: CGPoint(x: 10, y: 80), in: text.textContainer)
        var before = NSRange()
        let oldLine = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &before)
        let characters = manager.characterRange(forGlyphRange: before, actualGlyphRange: nil)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        card.immersionTracker(ScrollDirectionImmersionTracker(), didChangeImmersion: true, extendsCard: true)
        controller.view.layoutIfNeeded()
        card.view.layoutIfNeeded()
        reader.view.layoutIfNeeded()
        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertGreaterThan(card.view.bounds.width, oldTitleWidth)
        XCTAssertEqual(text.bounds.width, card.view.bounds.width, accuracy: 0.5)
        XCTAssertEqual(scrollingTitle.bounds.width, oldTitleWidth, accuracy: 0.5)
        XCTAssertEqual(reader.viewportReflowGlyphCountForTesting, 0)
        XCTAssertEqual(text.alpha, 1)
        let currentGlyphs = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var after = NSRange()
        let newLine = manager.lineFragmentRect(forGlyphAt: currentGlyphs.location, effectiveRange: &after)
        XCTAssertEqual(manager.characterRange(forGlyphRange: after, actualGlyphRange: nil), characters)
        XCTAssertEqual(newLine.width, oldLine.width, accuracy: 0.5)

        controller.toggleImmersion(for: card)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(scrollingTitle.bounds.width, card.view.bounds.width, accuracy: 0.5)
    }

    @MainActor
    func testInteractiveChromeHoldsPartialCardAndBackdropUntilRelease() async throws {
        let deck = makeArticleController(seed: "chrome-drag", title: "Interactive chrome",
                                         content: UITestState.tableOfContents.fixture.contents.values.first)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = deck
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let index = deck.carousel.currentIndex
        let card = try XCTUnwrap(deck.carousel.contentController(at: index) as? ReaderCardContentViewController)
        let surface = try XCTUnwrap(deck.carousel.cardView(at: index))
        let backdrop = try XCTUnwrap(deck.carousel.chromeBackdrop)
        let restingWidth = surface.bounds.width
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animations) }

        card.trackImmersion(progress: 0.3)
        try await Task.sleep(for: .milliseconds(400))
        let masthead = try XCTUnwrap(allSubviews(in: card.view).first { $0.accessibilityIdentifier == "reader.header.reflow" })
        XCTAssertEqual(masthead.alpha, 1)
        let partialWidth = try XCTUnwrap(surface.layer.presentation()).bounds.width
        XCTAssertGreaterThan(partialWidth, restingWidth + 1)
        XCTAssertLessThan(partialWidth, surface.bounds.width - 1)
        XCTAssertEqual(try XCTUnwrap(backdrop.layer.presentation()).opacity, 0.7, accuracy: 0.03)
        card.trackImmersion(progress: 0.7)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertGreaterThan(try XCTUnwrap(surface.layer.presentation()).bounds.width, partialWidth)
        card.trackImmersion(progress: 0.25)
        card.settleImmersion(immersed: false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(deck.carousel.isImmersed)
        XCTAssertEqual(surface.bounds.width, restingWidth, accuracy: 0.5)
        XCTAssertEqual(backdrop.alpha, 1)
        XCTAssertFalse(allSubviews(in: card.view).contains { $0.accessibilityIdentifier == "reader.header.reflow" })

        card.trackImmersion(progress: 0.75)
        card.settleImmersion(immersed: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(deck.carousel.isImmersed)
        card.trackImmersion(progress: 0.4)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(try XCTUnwrap(backdrop.layer.presentation()).opacity, 0.6, accuracy: 0.03)
        card.settleImmersion(immersed: false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(deck.carousel.isImmersed)
        XCTAssertEqual(surface.bounds.width, restingWidth, accuracy: 0.5)
    }

    @MainActor
    func testTapDuringReleaseReversesTheExistingChromeAnimation() async throws {
        let deck = makeArticleController(seed: "release-retap", title: "Changing direction")
        let window = UITestSupport.host(deck)
        defer { window.isHidden = true }
        let card = try XCTUnwrap(deck.carousel.contentController(at: deck.carousel.currentIndex)
            as? ReaderCardContentViewController)
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animations) }
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        card.trackImmersion(progress: 0.6)
        let transition = try XCTUnwrap(allSubviews(in: card.view).first {
            $0.accessibilityIdentifier == "reader.header.reflow"
        })
        card.settleImmersion(immersed: true)
        deck.toggleImmersion(for: card)
        XCTAssertNotNil(transition.superview)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertFalse(deck.carousel.isImmersed)
        XCTAssertNil(transition.superview)
    }

    @MainActor
    func testScrollDismissalCommitsOnceTransitionalLinesLeaveTheViewport() async throws {
        let content = UITestState.tableOfContents.fixture.contents.values.first
        let controller = makeArticleController(
            seed: "commit-scroll-dismissal", title: "Scroll dismissal", content: content)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let reader = try XCTUnwrap(card.rabbitHoleReader?.focusedScrollReader)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))

        reader.prepareFullContent()
        await reader.fullContentTaskForTesting?.value
        controller.view.layoutIfNeeded()

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        let tracker = ScrollDirectionImmersionTracker()

        controller.toggleImmersion(for: card)
        XCTAssertFalse(card.canReverseScrollDismissal(tracker, in: text),
                       "A tap starts in fullscreen without arming scroll reversal")
        controller.toggleImmersion(for: card)

        text.contentOffset.y = 0
        let initial = text.contentOffset.y
        card.immersionTracker(tracker, didChangeImmersion: true, extendsCard: true)
        XCTAssertTrue(card.canReverseScrollDismissal(tracker, in: text))
        XCTAssertTrue(reader.hasVisibleLinesOutsideDestinationColumn)
        XCTAssertGreaterThan(text.contentSize.height - text.bounds.height - text.contentOffset.y, 800)
        card.immersionTracker(tracker, didChangeImmersion: false, extendsCard: true)
        XCTAssertFalse(controller.carousel.isImmersed)
        controller.view.layoutIfNeeded()
        card.view.layoutIfNeeded()
        reader.view.layoutIfNeeded()
        XCTAssertEqual(text.bounds.width, card.view.bounds.width, accuracy: 0.5)
        XCTAssertFalse(reader.hasVisibleLinesOutsideDestinationColumn)

        card.immersionTracker(tracker, didChangeImmersion: true, extendsCard: true)
        text.contentOffset.y += text.bounds.height + 200
        XCTAssertFalse(reader.hasVisibleLinesOutsideDestinationColumn)
        XCTAssertFalse(card.canReverseScrollDismissal(tracker, in: text))
        text.contentOffset.y = initial
        XCTAssertTrue(reader.hasVisibleLinesOutsideDestinationColumn)
        XCTAssertFalse(card.canReverseScrollDismissal(tracker, in: text),
                       "Revisiting the retained lines must not reopen a completed transition")
        XCTAssertTrue(controller.carousel.isImmersed)
    }

    @MainActor
    func testScrollDismissalCanReverseWhileChromeIsStillAnimating() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let content = UITestState.tableOfContents.fixture.contents.values.first
        let controller = makeArticleController(
            seed: "reverse-animating-dismissal", title: "Scroll dismissal", content: content)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let reader = try XCTUnwrap(card.rabbitHoleReader?.focusedScrollReader)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        reader.prepareFullContent()
        await reader.fullContentTaskForTesting?.value
        controller.view.layoutIfNeeded()

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        let tracker = ScrollDirectionImmersionTracker()
        text.contentOffset.y = 0
        card.immersionTracker(tracker, didChangeImmersion: true, extendsCard: true)
        let titlePresentation = try XCTUnwrap(allSubviews(in: card.view).first {
            $0.accessibilityIdentifier == "reader.header.reflow"
        })
        text.contentOffset.y += text.bounds.height + 200
        XCTAssertFalse(reader.hasVisibleLinesOutsideDestinationColumn)
        XCTAssertTrue(card.canReverseScrollDismissal(tracker, in: text))

        let oldCanvasWidth = text.bounds.width
        card.immersionTracker(tracker, didChangeImmersion: false, extendsCard: true)
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(text.bounds.width, oldCanvasWidth, accuracy: 0.5)
        XCTAssertTrue(titlePresentation.isDescendant(of: card.view),
                      "Reverse the same title presentation from its current frame")

        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(text.bounds.width, card.view.bounds.width, accuracy: 0.5)
        XCTAssertFalse(titlePresentation.isDescendant(of: card.view))
    }

    @MainActor
    func testExpandedScrollHeadlineAlignsWithTextAndRestoresCardHeader() throws {
        let title = "The Quiet Architecture of Everyday Things"
        let controller = makeArticleController(seed: "wide-title-alignment", title: title,
                                              size: CGSize(width: 1024, height: 1366))
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(card.rabbitHoleReader?.focusedContentScrollView as? UITextView)
        let headers = headerViews(labelled: title, in: card.view)
        let pinned = try XCTUnwrap(headers.first { !$0.isDescendant(of: text) })
        let scrolling = try XCTUnwrap(headers.first { $0.isDescendant(of: text) })
        let pinnedTitle = try XCTUnwrap(pinned.subviews.compactMap { $0 as? UILabel }.first { $0.text == title })
        let scrollingTitle = try XCTUnwrap(scrolling.subviews.compactMap { $0 as? UILabel }.first { $0.text == title })
        let initialFrame = pinnedTitle.frame
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.toggleImmersion(for: card)
        controller.view.layoutIfNeeded()
        card.view.layoutIfNeeded()
        scrolling.layoutIfNeeded()
        let headline = scrollingTitle.convert(scrollingTitle.bounds, to: text)
        let bodyMargin = text.textContainerInset.left + text.textContainer.lineFragmentPadding
        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertGreaterThan(bodyMargin, initialFrame.minX)
        XCTAssertEqual(headline.minX, bodyMargin, accuracy: 0.5)
        XCTAssertEqual(headline.maxX, text.bounds.width - bodyMargin, accuracy: 0.5)

        controller.toggleImmersion(for: card)
        controller.view.layoutIfNeeded()
        card.view.layoutIfNeeded()
        pinned.layoutIfNeeded()
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(pinnedTitle.frame, initialFrame)
    }

    @MainActor
    func testScrollExpansionWidensSeveralIncomingLinesWithoutMovingThemOnScroll() throws {
        let container = ScrollStableTextContainer(size: .zero)
        let manager = ScrollStableLayoutManager()
        manager.addTextContainer(container)
        let storage = NSTextStorage(attributedString: NSAttributedString(
            string: String(repeating: "The basic deal is that if you found a company, you will probably give up some ownership. ", count: 100),
            attributes: [.font: UIFont.systemFont(ofSize: 24)]))
        storage.addLayoutManager(manager)
        container.widthTracksTextView = true
        let text = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), textContainer: container)
        text.textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        let host = UIView(frame: text.frame)
        host.addSubview(text)
        text.layoutIfNeeded()
        manager.ensureLayout(for: container)
        let oldFirst = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let oldX = text.frame.minX + text.textContainerInset.left + oldFirst.minX
        container.preserveVisibleLines(in: text)
        // Establish the final canvas while the enclosing card is still narrow.
        text.frame = CGRect(x: -30, y: 0, width: 360, height: 300)
        container.columnWidth = 320
        container.invalidatePreservedLayout(in: text)
        text.layoutIfNeeded()
        manager.ensureLayout(for: container)
        let first = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        XCTAssertEqual(text.frame.minX + text.textContainerInset.left + first.minX, oldX, accuracy: 0.5)
        var fragments: [(NSRange, CGRect)] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
            rect, _, _, range, _ in fragments.append((range, rect))
        }
        let ramp = fragments.filter { $0.1.width > oldFirst.width + 0.5 && $0.1.width < 319.5 }
        XCTAssertEqual(ramp.count, 3, "The fourth incoming line should reach full width")
        XCTAssertEqual(fragments.last?.1.width ?? 0, 320, accuracy: 0.5)
        for pair in zip(ramp, ramp.dropFirst()) {
            XCTAssertGreaterThan(pair.1.1.width, pair.0.1.width)
            XCTAssertLessThan(pair.1.1.minX, pair.0.1.minX)
        }
        container.finishLinePresentation(in: text)
        let lastRampLine = try XCTUnwrap(ramp.last?.1)
        text.contentOffset.y = lastRampLine.maxY + text.textContainerInset.top - 1
        XCTAssertTrue(container.hasVisibleLinesOutsideDestinationColumn(in: text))
        text.contentOffset.y += 1
        XCTAssertFalse(container.hasVisibleLinesOutsideDestinationColumn(in: text),
                       "The transition ends when the final partial-width line clears the edge")
        text.contentOffset.y = 800
        manager.ensureLayout(for: container)
        for (range, rect) in fragments {
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: range.location, effectiveRange: nil), rect,
                           "Scrolling must not recenter or rewrap newly revealed lines")
        }
    }

    func testBannerKeepsFullCanvasWhileBothHeaderCopiesAreCropped() throws {
        let title = "A long headline that makes the resting header taller than the expanded header"
        let controller = makeArticleController(seed: "stable-banner-crop", title: title)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let headers = headerViews(labelled: title, in: card.view)
        XCTAssertEqual(headers.count, 2)
        let expandedWidth = controller.readerCardExpandedWidth(card)
        func banners() throws -> [UIImageView] {
            try headers.map { header in
                try XCTUnwrap(allSubviews(in: header).compactMap { $0 as? UIImageView }
                    .first { $0.contentMode == .scaleAspectFill })
            }
        }
        card.view.layoutIfNeeded()
        for header in headers { header.layoutIfNeeded() }
        let images = try banners()
        let sizes = images.map { $0.bounds.size }
        let origins = images.map { $0.convert(.zero, to: controller.view).x }
        for image in images {
            XCTAssertEqual(image.bounds.width, expandedWidth, accuracy: 0.5)
            XCTAssertTrue(try XCTUnwrap(image.superview).clipsToBounds)
            XCTAssertLessThan(try XCTUnwrap(image.superview).bounds.width, image.bounds.width)
        }
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        for immersed in [true, false, true, false] {
            card.immersionTracker(ScrollDirectionImmersionTracker(),
                                  didChangeImmersion: immersed, extendsCard: true)
            controller.view.layoutIfNeeded()
            card.view.layoutIfNeeded()
            for header in headers { header.layoutIfNeeded() }
            for (index, image) in images.enumerated() {
                XCTAssertEqual(image.bounds.size, sizes[index], "Only the crop may change")
                XCTAssertEqual(image.convert(.zero, to: controller.view).x, origins[index], accuracy: 0.5)
                XCTAssertEqual(image.superview?.bounds.width ?? 0, card.view.bounds.width, accuracy: 0.5)
            }
        }
    }

    func testTapReflowUsesSeparateTitleGlyphsAndAFixedBannerCanvas() throws {
        let title = "A long headline whose individual characters should find their new lines smoothly"
        let controller = makeArticleController(seed: "title-glyph-reflow", title: title)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        text.contentOffset.y = -text.adjustedContentInset.top
        card.view.layoutIfNeeded()
        let size = CGSize(width: controller.readerCardExpandedWidth(card), height: card.view.bounds.height)
        card.prepareForCardViewportTransition(to: size)
        defer { card.finishCardViewportTransition(completed: true) }
        if UIAccessibility.isReduceMotionEnabled { return }
        let surfaces = allSubviews(in: card.view).filter { $0.accessibilityIdentifier == "reader.header.reflow" }
        XCTAssertFalse(surfaces.isEmpty)
        let glyphs = surfaces.flatMap { allSubviews(in: $0) }.compactMap { $0 as? UIImageView }
            .filter { $0.contentMode == .scaleAspectFit }
        XCTAssertGreaterThan(glyphs.count, 20, "The title must not be a flattened, stretched screenshot")
        let canvases = surfaces.flatMap { allSubviews(in: $0) }.compactMap { $0 as? UIImageView }
            .filter { $0.contentMode == .scaleAspectFill }
        let canvasSizes = canvases.map { $0.bounds.size }
        let sourceFrames = glyphs.map(\.frame)
        card.animatePreparedCardViewportTransition()
        for (canvas, sourceSize) in zip(canvases, canvasSizes) {
            XCTAssertEqual(canvas.bounds.size, sourceSize, "The image canvas must never resize")
        }
        XCTAssertTrue(zip(glyphs, sourceFrames).contains { $0.0.frame.origin != $0.1.origin })
        XCTAssertTrue(glyphs.allSatisfy { $0.frame.width.isFinite && $0.frame.height.isFinite })
    }

    func testTapAfterScrollExpansionKeepsBannerCropAtTheFullCardWidth() throws {
        let controller = makeArticleController(seed: "scroll-then-tap-banner", title: "A full width banner")
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let restingSize = card.view.bounds.size
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        card.immersionTracker(ScrollDirectionImmersionTracker(), didChangeImmersion: true, extendsCard: true)
        controller.view.layoutIfNeeded()
        card.view.layoutIfNeeded()
        card.rabbitHoleReader?.focusedScrollReader?.view.layoutIfNeeded()
        card.prepareForCardViewportTransition(to: restingSize)
        defer { card.finishCardViewportTransition(completed: true) }
        if UIAccessibility.isReduceMotionEnabled { return }
        let surfaces = allSubviews(in: card.view).filter { $0.accessibilityIdentifier == "reader.header.reflow" }
        XCTAssertFalse(surfaces.isEmpty)
        for surface in surfaces {
            let crop = try XCTUnwrap(surface.subviews.first)
            XCTAssertEqual(crop.bounds.width, card.view.bounds.width, accuracy: 0.5,
                           "The banner crop follows the card, even when title text retains a narrower width")
        }
    }

    func testPinnedTitleFollowsChromeAndKeepsScrollableInsetStable() throws {
        let title = "A deliberately long article title that wraps across multiple header lines"
        let controller = makeArticleController(seed: "stable-title", title: title)
        let textView = try XCTUnwrap(firstSubview(of: UITextView.self, in: controller.view))
        let headers = headerViews(labelled: title, in: controller.view)
        let pinned = try XCTUnwrap(headers.first { !hasScrollViewAncestor($0) })
        let scrolling = try XCTUnwrap(headers.first { hasScrollViewAncestor($0) })
        let icon = try XCTUnwrap(pinned.subviews.compactMap { $0 as? UIImageView }.first {
            $0.accessibilityIdentifier == UtilCardSaveTransitionAnchor.thumbnail
        })
        let label = try XCTUnwrap(firstSubview(of: UILabel.self, in: pinned))

        XCTAssertGreaterThan(label.frame.height, label.font.lineHeight)
        XCTAssertEqual(icon.frame.midY, label.frame.midY, accuracy: 0.5)
        XCTAssertEqual(pinned.frame.minY, 0, accuracy: 0.5)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(scrolling.alpha, 0, accuracy: 0.001)
        let pinnedFrame = pinned.convert(pinned.bounds, to: controller.view)
        let scrollingFrame = scrolling.convert(scrolling.bounds, to: controller.view)
        XCTAssertEqual(pinnedFrame.minX, scrollingFrame.minX, accuracy: 0.5)
        XCTAssertEqual(pinnedFrame.minY, scrollingFrame.minY, accuracy: 0.5)
        XCTAssertEqual(pinnedFrame.width, scrollingFrame.width, accuracy: 0.5)
        XCTAssertEqual(pinnedFrame.height, scrollingFrame.height, accuracy: 0.5)

        let stableInset = textView.contentInset.top
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        textView.setContentOffset(
            CGPoint(x: 0, y: -textView.adjustedContentInset.top + 40), animated: false)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001)
        textView.setContentOffset(
            CGPoint(
                x: 0,
                y: -textView.adjustedContentInset.top + scrolling.bounds.height + 2),
            animated: false)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001,
                       "Chrome always keeps the title visible, even far down the article")
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        card.immersionTracker(ScrollDirectionImmersionTracker(), didChangeImmersion: true, extendsCard: true)

        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(pinned.alpha, 0, accuracy: 0.001)
        XCTAssertEqual(textView.contentInset.top, stableInset, accuracy: 0.5)
        card.immersionTracker(ScrollDirectionImmersionTracker(), didChangeImmersion: false, extendsCard: true)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001,
                       "Restoring chrome must bring the pinned title back")
    }

    @MainActor
    func testHeaderTravelsBetweenPinnedAndScrollPositionsAtEveryOffset() throws {
        let title = "A header that joins the top of the article"
        let controller = makeArticleController(seed: "header-handoff-offsets", title: title)
        let window = UITestSupport.host(controller)
        defer { window.isHidden = true }
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        let headers = headerViews(labelled: title, in: card.view)
        let pinned = try XCTUnwrap(headers.first { !hasScrollViewAncestor($0) })
        let scrolling = try XCTUnwrap(headers.first { hasScrollViewAncestor($0) })
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        for distance in [CGFloat(0), 0.5, 2, 12, 40, scrolling.bounds.height + 100] {
            text.contentOffset.y = -text.adjustedContentInset.top + distance
            for visible in [false, true] {
                card.setCardChromeVisible(!visible, animated: false)
                controller.carousel.setImmersed(!visible, extendsToTop: true, horizontalInset: 0)
                card.view.layoutIfNeeded()
                let expandedFrame = card.view.convert(card.view.bounds, to: controller.view)
                if !visible {
                    XCTAssertEqual(expandedFrame.minY, 0, accuracy: 0.5,
                                   "No header-sized band may clip the immersed reader")
                    XCTAssertEqual(text.convert(text.bounds, to: card.view).minY, 0, accuracy: 0.5)
                }
                XCTAssertEqual(pinned.alpha, visible ? 1 : 0, accuracy: 0.001)
                XCTAssertEqual(scrolling.alpha, visible ? 0 : 1, accuracy: 0.001)
                XCTAssertFalse(pinned.isHidden)
                XCTAssertFalse(scrolling.isHidden)
                if distance >= 40 {
                    let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: controller.view.bounds)
                        .image { controller.view.layer.render(in: $0.cgContext) })
                    attachment.name = "Reader header offset \(distance) chrome \(visible)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                XCTAssertEqual(scrolling.convert(scrolling.bounds, to: text).minY,
                               -scrolling.bounds.height, accuracy: 0.5)
            }
        }
    }

    @MainActor
    func testAnimatedHeaderHandoffUsesOneMovingCopyNearTopAndDeepInArticle() throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let title = "A title just below its resting scroll position"
        let controller = makeArticleController(seed: "animated-title-handoff", title: title)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        text.contentOffset.y = -text.adjustedContentInset.top + 12
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        for distance in [CGFloat(12), 400] {
            text.contentOffset.y = -text.adjustedContentInset.top + distance
            for visible in [false, true] {
                controller.carousel.setImmersed(!visible, extendsToTop: true,
                                               horizontalInset: 0, animated: true)
                let surfaces = allSubviews(in: card.view).filter {
                    $0.accessibilityIdentifier == "reader.header.reflow"
                }
                XCTAssertEqual(surfaces.count, 1, "The title must move, without crossfading duplicates")
                XCTAssertEqual(surfaces.first?.alpha ?? 0, 1, accuracy: 0.001)
                let crop = try XCTUnwrap(surfaces.first?.subviews.first)
                let headers = headerViews(labelled: title, in: card.view)
                XCTAssertTrue(headers.allSatisfy(\.isHidden))
                if visible {
                    XCTAssertEqual(crop.frame.minY, 0, accuracy: 0.5)
                } else {
                    let destinationOffset = card.rabbitHoleReader?.focusedScrollReader?
                        .preparedCardViewportDestinationOffsetY ?? text.contentOffset.y
                    XCTAssertEqual(crop.frame.minY,
                        max(-crop.bounds.height, -crop.bounds.height - destinationOffset), accuracy: 0.5)
                }
                let done = expectation(description: "header handoff")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done.fulfill() }
                wait(for: [done], timeout: 1)
                XCTAssertTrue(allSubviews(in: card.view).allSatisfy {
                    $0.accessibilityIdentifier != "reader.header.reflow"
                })
                XCTAssertTrue(headers.allSatisfy { !$0.isHidden })
            }
        }
    }

    @MainActor
    func testScrollDrivenHeaderHandoffFollowsContinuedScroll() throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let title = "A title still moving with the reader's gesture"
        let controller = makeArticleController(seed: "scrolling-title-handoff", title: title)
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        text.contentOffset.y = -text.adjustedContentInset.top + 12
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        card.immersionTracker(ScrollDirectionImmersionTracker(),
                              didChangeImmersion: true, extendsCard: true)
        let surface = try XCTUnwrap(allSubviews(in: card.view).first {
            $0.accessibilityIdentifier == "reader.header.reflow"
        })
        text.contentOffset.y += 9
        XCTAssertEqual(surface.transform.ty, -9, accuracy: 0.5)
        let done = expectation(description: "scrolling title handoff")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done.fulfill() }
        wait(for: [done], timeout: 1)
        let scrolling = try XCTUnwrap(headerViews(labelled: title, in: card.view)
            .first { hasScrollViewAncestor($0) })
        XCTAssertFalse(scrolling.isHidden)
        XCTAssertEqual(scrolling.alpha, 1)
        XCTAssertEqual(scrolling.convert(scrolling.bounds, to: card.view).minY,
                       -scrolling.bounds.height - text.contentOffset.y, accuracy: 0.5)
    }

    @MainActor
    func testReturningChromeKeepsArticleEndAtTheRestoredBottomEdge() throws {
        let controller = makeArticleController(seed: "header-end-restore", title: "Article end")
        let card = try XCTUnwrap(controller.carousel.contentController(
            at: controller.carousel.currentIndex) as? ReaderCardContentViewController)
        let text = try XCTUnwrap(firstSubview(of: UITextView.self, in: card.view))
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        controller.toggleImmersion(for: card)
        controller.view.layoutIfNeeded()
        text.contentOffset.y = text.contentSize.height + text.adjustedContentInset.bottom - text.bounds.height
        card.immersionTracker(ScrollDirectionImmersionTracker(),
                              didChangeImmersion: false, extendsCard: true)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(text.contentOffset.y,
            text.contentSize.height + text.adjustedContentInset.bottom - text.bounds.height, accuracy: 1)
    }

    func testScrollableTitleUsesCardWidthWhileReaderBoundsAreStillProvisional() throws {
        let title = "A deliberately long title whose line breaks expose provisional reader width"
        let controller = makeArticleController(seed: "provisional-title-width", title: title)
        let content = try XCTUnwrap(
            controller.carousel.contentController(at: controller.carousel.currentIndex))
        let textView = try XCTUnwrap(firstSubview(of: UITextView.self, in: content.view))
        let headers = headerViews(labelled: title, in: content.view)
        let pinned = try XCTUnwrap(headers.first { !hasScrollViewAncestor($0) })
        let scrolling = try XCTUnwrap(headers.first { hasScrollViewAncestor($0) })

        // The nested reader can still report its old, screen-wide bounds during
        // the card's parent layout pass. The title must already use the card's
        // final width rather than visibly re-wrap on the following pass.
        textView.bounds.size.width = content.view.bounds.width + 80
        content.view.setNeedsLayout()
        content.view.layoutIfNeeded()

        XCTAssertEqual(scrolling.bounds.width, pinned.bounds.width, accuracy: 0.5)
        let pinnedLabel = try XCTUnwrap(firstSubview(of: UILabel.self, in: pinned))
        let scrollingLabel = try XCTUnwrap(firstSubview(of: UILabel.self, in: scrolling))
        XCTAssertEqual(scrollingLabel.bounds.width, pinnedLabel.bounds.width, accuracy: 0.5)
        XCTAssertEqual(scrollingLabel.bounds.height, pinnedLabel.bounds.height, accuracy: 0.5)
    }

    func testIncomingSenderAppearsBelowTitleWithoutOverlappingIt() throws {
        let title = "An emailed article"
        let controller = makeArticleController(
            seed: "sender-title", title: title, senderName: "Ada Lovelace")
        let pinned = try XCTUnwrap(
            headerViews(labelled: title, in: controller.view).first { !hasScrollViewAncestor($0) })
        let labels = allSubviews(in: pinned).compactMap { $0 as? UILabel }
        let titleLabel = try XCTUnwrap(labels.first { $0.text == title })
        let senderLabel = try XCTUnwrap(labels.first { $0.text == "From Ada Lovelace" })

        XCTAssertGreaterThanOrEqual(senderLabel.frame.minY, titleLabel.frame.maxY)
        XCTAssertLessThanOrEqual(senderLabel.frame.maxY, pinned.bounds.maxY)
    }

    func testRSVPTitleRemainsFixedWhenCardChromeIsDismissed() throws {
        let title = "RSVP Stable Title"
        let controller = makeArticleController(seed: "rsvp-title", title: title)
        let modeSwitcher = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? LunaSegmentedControl }.first)
        modeSwitcher.selectedSegmentIndex = 1
        modeSwitcher.sendActions(for: .valueChanged)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()

        let rsvp = try XCTUnwrap(firstController(of: RSVPViewController.self, under: controller))
        let pinned = try XCTUnwrap(
            headerViews(labelled: title, in: controller.view).first { !hasScrollViewAncestor($0) })
        let headerFrame = pinned.frame
        let readerFrame = rsvp.view.frame
        let topInset = rsvp.topContentInset
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(pinned.frame, headerFrame)
        XCTAssertEqual(rsvp.view.frame, readerFrame)
        XCTAssertEqual(rsvp.topContentInset, topInset, accuracy: 0.5)
    }

    /// The bottom mode switcher exists only while the card chrome is dismissed,
    /// so a switch INTO RSVP always starts from an immersed deck — and RSVP's
    /// chrome state is its playback state, which on arrival is paused. Landing
    /// in a card still stretched over the footer lane, with its chrome faded
    /// out, laid the fixed speed-reader column out against a frame it does not
    /// keep. Arriving surfaces the whole deck again.
    func testSwitchingToRSVPSurfacesTheWholeCardChrome() throws {
        let controller = makeArticleController(seed: "rsvp-surfaces", title: "RSVP Surfaces")
        let modeSwitcher = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? LunaSegmentedControl }.first)
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)
        XCTAssertTrue(controller.carousel.isImmersed)

        modeSwitcher.selectedSegmentIndex = 1
        modeSwitcher.sendActions(for: .valueChanged)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()

        let rsvp = try XCTUnwrap(firstController(of: RSVPViewController.self, under: controller))
        XCTAssertFalse(
            controller.carousel.isImmersed,
            "a paused speed reader is a surfaced card")
        XCTAssertEqual(
            modeSwitcher.alpha, 0, accuracy: 0.001,
            "the bottom lane goes back to the mini carousel with the rest of the chrome")
        let resting = try XCTUnwrap(
            controller.carousel.restingCenteredCardFrame(in: controller.view))
        let readerFrame = rsvp.view.convert(rsvp.view.bounds, to: controller.view)
        XCTAssertEqual(
            readerFrame.maxY, resting.maxY, accuracy: 0.5,
            "the speed reader lays out against the card's resting footprint")
    }

    /// The RSVP eye-tracking toggle's seat is the deck's chrome row — the
    /// card's top-left, level with the read-aloud circle on the right — and it
    /// is there exactly while the focused card renders the speed reader.
    func testEyeTrackingToggleJoinsTheChromeRowOnlyInRSVP() throws {
        GazeTrackingAvailability.supportOverride = true
        defer { GazeTrackingAvailability.supportOverride = nil }
        let controller = makeArticleController(seed: "rsvp-eye-chrome", title: "RSVP Eye Chrome")
        let modeSwitcher = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? LunaSegmentedControl }.first)
        let row = try XCTUnwrap(
            allSubviews(in: controller.view)
                .first { $0.accessibilityIdentifier == "cards.readerChromeRow" })
        func eyeToggle() -> EyeTrackingToggleButton? {
            row.subviews.compactMap { $0 as? EyeTrackingToggleButton }.first
        }
        XCTAssertNil(eyeToggle(), "the scroll reader has no gaze to watch")

        modeSwitcher.selectedSegmentIndex = 1
        modeSwitcher.sendActions(for: .valueChanged)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()

        let toggle = try XCTUnwrap(eyeToggle(), "RSVP seats its toggle in the deck's row")
        let audio = try XCTUnwrap(
            row.subviews.compactMap { $0 as? UIButton }
                .first { $0.accessibilityLabel == L10n.string("Reader_readAloudChromeAccessibilityLabel") })
        XCTAssertEqual(toggle.frame.minX, 0, accuracy: 0.5,
                       "top-left of the card: the row's leading edge (back is hidden at the root)")
        XCTAssertEqual(toggle.center.y, audio.center.y, accuracy: 0.5,
                       "level with the read-aloud circle — one row across the card's top")
        XCTAssertEqual(toggle.frame.width, audio.frame.width, accuracy: 0.5)

        modeSwitcher.selectedSegmentIndex = 0
        modeSwitcher.sendActions(for: .valueChanged)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()
        XCTAssertNil(eyeToggle(), "leaving RSVP releases the toggle from the row")
    }

    func testWebArchiveTitleLivesInItsScrollContentAndUsesStableInset() throws {
        let title = "Archived Page Title"
        let controller = makeArticleController(seed: "archive-title", title: title)
        let modeSwitcher = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? LunaSegmentedControl }.first)
        modeSwitcher.selectedSegmentIndex = 2
        modeSwitcher.sendActions(for: .valueChanged)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        controller.view.layoutIfNeeded()

        let original = try XCTUnwrap(
            firstController(of: OriginalPageViewController.self, under: controller))
        let scroll = original.contentScrollView
        let headers = headerViews(labelled: title, in: controller.view)
        let pinned = try XCTUnwrap(headers.first { !hasScrollViewAncestor($0) })
        let scrolling = try XCTUnwrap(headers.first { hasScrollViewAncestor($0) })
        XCTAssertTrue(scrolling.superview === scroll)
        let stableInset = scroll.contentInset.top
        XCTAssertGreaterThan(stableInset, 0)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        scroll.setContentOffset(
            CGPoint(x: 0, y: -scroll.adjustedContentInset.top + 40), animated: false)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001)
        scroll.setContentOffset(
            CGPoint(
                x: 0,
                y: -scroll.adjustedContentInset.top + scrolling.bounds.height + 2),
            animated: false)
        XCTAssertEqual(pinned.alpha, 1, accuracy: 0.001)

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(pinned.alpha, 0, accuracy: 0.001)
        XCTAssertEqual(scroll.contentInset.top, stableInset, accuracy: 0.5)
    }

    @MainActor
    func testCrossKindEclipseIntoReaderRevealsATitleCopy() throws {
        let installed = (
            CardKindPresenters.article,
            CardKindPresenters.product)
        defer {
            (CardKindPresenters.article, CardKindPresenters.product) = installed
        }
        CardKindPresenters.article = ArticleCardPresenter()
        CardKindPresenters.product = ProductCardPresenter()

        let fixture = UITestState.mixed.fixture
        SavesStore.shared.seedForTesting(items: fixture.items, contents: fixture.contents)
        let items = fixture.items
        let ordered = KindDeckProvider.ordered(items)
        let readerItem = try XCTUnwrap(ordered.first {
            $0.title == "A Ready Article To Read"
        })
        let productItem = try XCTUnwrap(ordered.first { $0.priceTracker != nil })
        let readerIndex = try XCTUnwrap(ordered.firstIndex { $0.id == readerItem.id }) + 1
        let productIndex = try XCTUnwrap(ordered.firstIndex { $0.id == productItem.id }) + 1

        let controller = ArticleCardsViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        controller.carousel.reloadData(centeringAt: productIndex)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(
            controller.carousel.contentController(at: productIndex)
                is ProductCardContentViewController)

        let scrubber = try XCTUnwrap(
            firstSubview(of: CarouselScrubberView.self, in: controller.carousel.view))
        scrubber.delegate?.scrubber(scrubber, didTap: readerIndex)
        XCTAssertEqual(controller.carousel.currentIndex, productIndex)
        RunLoop.current.run(
            until: Date().addingTimeInterval(
                CardEclipseTransition.scrubberTapDuration + 0.2))

        let reader = try XCTUnwrap(
            controller.carousel.contentController(at: readerIndex)
                as? ReaderCardContentViewController)
        let title = try XCTUnwrap(readerItem.title)
        let headers = headerViews(labelled: title, in: reader.view)
        XCTAssertTrue(headers.contains { header in
            !header.isHidden && header.alpha > 0.01
                && header.convert(header.bounds, to: reader.view).intersects(reader.view.bounds)
        }, "cross-kind reveal must show one laid-out Reader title copy")
    }

    func testNonAdjacentScrubberTapStagesTitleWithItsFinalInset() throws {
        let items = (0..<4).map { index in
            SavedItem(
                seed: "staged-title-\(index)",
                urlString: "https://example.com/staged-title-\(index)",
                title: "Staged Article \(index)",
                dateAdded: Date().addingTimeInterval(TimeInterval(index)),
                state: .ready,
                wordCount: 480)
        }
        let contents = Dictionary(uniqueKeysWithValues: items.map { item in
            (item.id, UITestFixtures.sampleArticleContent(title: item.title ?? "Staged Article"))
        })
        SavesStore.shared.seedForTesting(items: items, contents: contents)

        let controller = ArticleCardsViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()

        let currentContent = try XCTUnwrap(controller.carousel.contentController(at: 1))
        let currentScroll = try XCTUnwrap(firstSubview(of: UITextView.self, in: currentContent.view))
        let stableInset = currentScroll.contentInset.top
        XCTAssertGreaterThan(stableInset, 0)

        let scrubber = try XCTUnwrap(
            firstSubview(of: CarouselScrubberView.self, in: controller.carousel.view))
        scrubber.delegate?.scrubber(scrubber, didTap: 3)

        XCTAssertEqual(controller.carousel.currentIndex, 1)
        let stagedContent = try XCTUnwrap(controller.carousel.contentController(at: 3))
        stagedContent.view.layoutIfNeeded()
        let stagedScroll = try XCTUnwrap(firstSubview(of: UITextView.self, in: stagedContent.view))
        XCTAssertEqual(stagedScroll.contentInset.top, stableInset, accuracy: 0.5)
        let stagedHeader = try XCTUnwrap(
            ([stagedContent.view] + allSubviews(in: stagedContent.view)).first {
                $0.accessibilityTraits.contains(.header)
            })
        XCTAssertGreaterThan(stagedHeader.bounds.height, 0)

        RunLoop.current.run(
            until: Date().addingTimeInterval(
                CardEclipseTransition.scrubberTapDuration + 0.2))

        XCTAssertEqual(controller.carousel.currentIndex, 3)
        let revealedHeaders = headerViews(labelled: "Staged Article 1", in: stagedContent.view)
        XCTAssertTrue(revealedHeaders.contains { header in
            !header.isHidden && header.alpha > 0.01
                && header.convert(header.bounds, to: stagedContent.view)
                    .intersects(stagedContent.view.bounds)
        }, "the revealed Reader must have one visible, fully laid-out title copy")

        let hostedIndicator = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? HorizonScrollIndicator }.first)
        XCTAssertEqual(hostedIndicator.alpha, 0, accuracy: 0.001)
    }

    func testProgrammaticScrollDoesNotFlashHorizonIndicator() {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        scrollView.contentSize = CGSize(width: 320, height: 1_200)
        let indicator = HorizonScrollIndicator.makeHosted()
        indicator.frame = scrollView.bounds
        indicator.track(scrollView)
        indicator.layoutIfNeeded()

        scrollView.setContentOffset(CGPoint(x: 0, y: 240), animated: false)
        indicator.layoutIfNeeded()

        XCTAssertEqual(indicator.alpha, 0, accuracy: 0.001)
    }

    func testImmersedArticleKeepsItsScrollIndicatorAtTheSafeTrailingEdge() throws {
        let controller = makeArticleController(
            seed: "immersed-scroll-indicator", title: "Immersed Scroll Indicator")
        let indicator = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? HorizonScrollIndicator }.first)
        let restingFrame = indicator.frame
        XCTAssertEqual(indicator.alpha, 0, accuracy: 0.001)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertFalse(indicator.isHidden)
        XCTAssertEqual(indicator.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(indicator.frame.maxX,
                       controller.view.safeAreaLayoutGuide.layoutFrame.maxX, accuracy: 0.5)
        XCTAssertGreaterThan(indicator.frame.maxX, restingFrame.maxX)

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)

        XCTAssertEqual(indicator.frame.maxX, restingFrame.maxX, accuracy: 0.5)
        XCTAssertEqual(indicator.alpha, 0, accuracy: 0.001)
    }

    func testHorizonIndicatorFillsTheTrackAboveTheCurrentPosition() throws {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        scrollView.contentSize = CGSize(width: 320, height: 1_200)
        scrollView.contentInset = UIEdgeInsets(top: 20, left: 0, bottom: 20, right: 0)
        let indicator = HorizonScrollIndicator.makeHosted()
        indicator.frame = scrollView.bounds
        indicator.trackInsets = .zero
        indicator.keepsVisible = true
        indicator.track(scrollView)
        let strokes = try XCTUnwrap(indicator.layer.sublayers).compactMap { $0 as? CAShapeLayer }
        let track = try XCTUnwrap(strokes.first)
        let progress = try XCTUnwrap(strokes.last)
        XCTAssertGreaterThan(progress.lineWidth, track.lineWidth)
        XCTAssertGreaterThan(try XCTUnwrap(progress.strokeColor).alpha,
                             try XCTUnwrap(track.strokeColor).alpha)

        scrollView.contentOffset.y = -40
        indicator.layoutIfNeeded()
        XCTAssertNil(progress.path)

        scrollView.contentOffset.y = 360
        indicator.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(progress.path).boundingBox.height, 240, accuracy: 0.5)
        XCTAssertEqual(indicator.alpha, 1, accuracy: 0.001)

        scrollView.contentOffset.y = 800
        indicator.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(progress.path).boundingBox.height, 480, accuracy: 0.5)
    }

    func testArchiveArcFadesWithCardChromeDuringImmersion() throws {
        let controller = makeArticleController(seed: "archive-arc-chrome", title: "Arc Chrome")
        let tray = try XCTUnwrap(controller.archiveTray)
        XCTAssertEqual(tray.trayAlphaForTesting, 1, accuracy: 0.001)

        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)
        XCTAssertTrue(controller.carousel.isImmersed)
        XCTAssertEqual(tray.trayAlphaForTesting, 0, accuracy: 0.001)

        controller.carousel(
            controller.carousel, didTapCenteredCardAt: controller.carousel.currentIndex)
        XCTAssertFalse(controller.carousel.isImmersed)
        XCTAssertEqual(tray.trayAlphaForTesting, 1, accuracy: 0.001)
    }

    @MainActor
    func testReaderCardContextMenuOffersArchiveAndDestructiveDelete() throws {
        let controller = makeArticleController(seed: "reader-card-menu", title: "Reader menu")
        let item = try XCTUnwrap(SavesStore.shared.items().first)
        // The menu comes from the one shared provider — the same code path
        // the Downloader and Price Tracker roots use for their own cards.
        let slot = try XCTUnwrap(
            controller.slotIndex(forCarouselIndex: controller.carousel.currentIndex))
        let menu = try XCTUnwrap(controller.deckProvider?.deckMenu(forSlot: slot))
        let actions = menu.children.compactMap { $0 as? UIAction }

        // A device without the curator's key gets the propose verb, above the
        // deck's own tail.
        let music = UIApplication.shared.canOpenURL(URL(string: "lunamusic://reader")!) ? ["Add to Luna Music"] : []
        XCTAssertEqual(actions.map(\.title), music + ["Suggest for Luna’s pick", "Archive", "Delete"])
        let delete = try XCTUnwrap(actions.last)
        XCTAssertTrue(delete.attributes.contains(.destructive))

        delete.performWithSender(nil, target: nil)

        XCTAssertNil(SavesStore.shared.item(withID: item.id))
        XCTAssertNil(SavesStore.shared.content(for: item))
    }

    @MainActor
    func testLinkAndLockedCardMenusKeepCopyAndShareAvailable() throws {
        for state in [SavedItem.State.link, .needsCaptcha] {
            let item = SavedItem(seed: "url-menu-\(state)", urlString: "https://example.com/locked",
                                 title: "Locked article", dateAdded: Date(), state: state)
            SavesStore.shared.seedForTesting(items: [item], contents: [:])
            let deck = ArticleCardsViewController()
            let window = UITestSupport.host(deck)
            defer { window.isHidden = true }
            deck.reload()
            let menu = try XCTUnwrap(deck.deckProvider?.deckMenu(forSlot: 0))
            let titles = menu.children.compactMap { ($0 as? UIAction)?.title }
            XCTAssertTrue(titles.contains(L10n.string("Common_copyLink")), "\(state)")
            XCTAssertTrue(titles.contains(L10n.string("Common_shareLinkEllipsis")), "\(state)")
        }
    }

    /// A save can land ready with the wrong content, so every ready card's menu
    /// carries the same chat hand-off the failed card offers
    /// (`claudedocs/llm-handoff.md`) — above Archive, because it is about the
    /// save rather than about filing it away.
    @MainActor
    func testReadyCardMenuOffersRecoverWithAIAboveArchive() throws {
        let controller = makeArticleController(seed: "reader-recover-menu", title: "Recover menu")
        let slot = try XCTUnwrap(
            controller.slotIndex(forCarouselIndex: controller.carousel.currentIndex))
        let menu = try XCTUnwrap(controller.deckProvider?.deckMenu(forSlot: slot))

        let titles = menu.children.map(\.title)
        let recoverIndex = try XCTUnwrap(titles.firstIndex(of: "Recover with AI"))
        let archiveIndex = try XCTUnwrap(titles.firstIndex(of: "Archive"))
        XCTAssertLessThan(recoverIndex, archiveIndex)

        let recover = try XCTUnwrap(menu.children[recoverIndex] as? UIMenu)
        XCTAssertEqual(
            recover.children.map(\.title), ["ChatGPT", "Claude", "Copy prompt"])

        let item = try XCTUnwrap(controller.deckProvider?.deckItem(forSlot: slot))
        let copy = try XCTUnwrap(recover.children.last as? UIAction)
        let button = UIButton(type: .system)
        button.addAction(copy, for: .touchUpInside)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string, SaveRecoveryHandoff.prompt(
            for: item, failure: SaveFailureReason.wrongContentSentence(
                SaveFailureReason.attemptKind(for: item, reason: nil))))
        XCTAssertNil(LLMHandoffStore.shared.record(forItemID: item.id))
    }

    /// An imported document has no page for a model to read again, so it is not
    /// offered the hand-off at all.
    @MainActor
    func testAnImportedDocumentCardIsNotOfferedTheHandoff() throws {
        let item = SavedItem(
            seed: "reader-recover-doc", urlString: "lunadoc://imported/notes.pdf",
            title: "Notes", dateAdded: Date(), state: .ready, wordCount: 200,
            documentType: "pdf")
        SavesStore.shared.seedForTesting(
            items: [item],
            contents: [item.id: UITestFixtures.sampleArticleContent(title: "Notes")])
        let controller = ArticleCardsViewController()
        controller.loadViewIfNeeded()

        let slot = try XCTUnwrap(
            controller.slotIndex(forCarouselIndex: controller.carousel.currentIndex))
        let menu = try XCTUnwrap(controller.deckProvider?.deckMenu(forSlot: slot))
        XCTAssertFalse(menu.children.map(\.title).contains("Recover with AI"))
    }

    @MainActor
    func testLeadThumbnailBackfillKeepsLiveReadersAndAdoptsRowArtwork() throws {
        let deck = try makePagedArticleController(seed: "lead-backfill")
        let center = deck.carousel.currentIndex
        let reader = try XCTUnwrap(deck.carousel.contentController(at: center))
        let neighbor = try XCTUnwrap(deck.carousel.contentController(at: center + 1))
        let store = SavesStore.shared
        let artwork = Data(repeating: 0x55, count: 1024)
        for slot in deck.slots.indices {
            let id = deck.slots[slot].id
            store.backfillLeadThumbnail(artwork, for: id)
            deck.reload()
            XCTAssertIdentical(deck.carousel.contentController(at: center), reader)
            XCTAssertIdentical(deck.carousel.contentController(at: center + 1), neighbor)
            XCTAssertEqual(deck.deckProvider?.deckItem(forSlot: slot)?.thumbnailFileName,
                           SavesStore.leadThumbnailFileName(for: id))
        }

        // A different, explicit cover changes which image is inline.
        let slot = try XCTUnwrap(deck.slotIndex(forCarouselIndex: center))
        store.setThumbnail(artwork, for: deck.slots[slot].id)
        deck.reload()
        XCTAssertFalse(deck.carousel.contentController(at: center) === reader)
    }

    @MainActor
    func testArchiveOnlyChangeKeepsCenteredReaderMounted() throws {
        let controller = makeArticleController(seed: "archive-only", title: "Keep reading")
        let index = controller.carousel.currentIndex
        let reader = try XCTUnwrap(controller.carousel.contentController(at: index))

        let item = SavesStore.shared.add(urlString: "https://example.com/archived-change")
        _ = SavesStore.shared.saveContent(UITestFixtures.sampleArticleContent(title: "Archived"), for: item)
        SavesStore.shared.setArchived(true, for: item.id)
        controller.reload()

        XCTAssertIdentical(controller.carousel.contentController(at: index), reader)
        XCTAssertEqual(controller.deckProvider?.deckArchiveTrayItems().map(\.id), [item.id])
    }

    func testReaderArchiveTrayOffersDeleteAndDeletesCompleteSave() throws {
        var item = SavedItem(
            seed: "reader-archive-delete",
            urlString: "https://example.com/reader-archive-delete",
            title: "Archived Reader Save", dateAdded: Date(), state: .ready,
            wordCount: 480)
        item.archivedAt = Date()
        let content = UITestFixtures.sampleArticleContent(title: "Archived Reader Save")
        SavesStore.shared.seedForTesting(
            items: [item], contents: [item.id: content])
        let controller = ArticleCardsViewController()
        controller.loadViewIfNeeded()

        let menu = try XCTUnwrap(controller.archiveTray?.contextMenuForTesting(itemAt: 0))
        let actions = menu.children.compactMap { $0 as? UIAction }
        let music = UIApplication.shared.canOpenURL(URL(string: "lunamusic://reader")!) ? ["Add to Luna Music"] : []
        XCTAssertEqual(actions.map(\.title), ["Unarchive", "Share"] + music + ["Delete"])
        let delete = try XCTUnwrap(actions.last)
        XCTAssertTrue(delete.attributes.contains(.destructive))

        delete.performWithSender(nil, target: nil)

        XCTAssertNil(SavesStore.shared.item(withID: item.id))
        XCTAssertNil(SavesStore.shared.content(for: item))
    }

    private func makeArticleController(
        seed: String,
        title: String,
        senderName: String? = nil,
        size: CGSize = CGSize(width: 402, height: 874),
        content: ArticleContent? = nil
    ) -> ArticleCardsViewController {
        var item = SavedItem(
            seed: seed, urlString: "https://example.com/\(seed)", title: title,
            dateAdded: Date(), state: .ready, wordCount: 480)
        if let senderName {
            item.captureSource = .email
            item.senderName = senderName
            item.incomingSenderEmail = "sender@example.com"
        }
        let article = content ?? UITestFixtures.sampleArticleContent(title: title)
        SavesStore.shared.seedForTesting(items: [item], contents: [item.id: article])
        let controller = ArticleCardsViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        return controller
    }

    private func headerViews(labelled title: String, in root: UIView) -> [UIView] {
        ([root] + allSubviews(in: root)).filter {
            $0.accessibilityLabel == title && $0.accessibilityTraits.contains(.header)
        }
    }

    private func hasScrollViewAncestor(_ view: UIView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor {
            if current is UIScrollView { return true }
            ancestor = current.superview
        }
        return false
    }

    private func firstController<T: UIViewController>(
        of type: T.Type, under root: UIViewController
    ) -> T? {
        if let match = root as? T { return match }
        return root.children.lazy.compactMap { self.firstController(of: type, under: $0) }.first
    }

    private func firstSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let match = firstSubview(of: type, in: subview) { return match }
        }
        return nil
    }

    private func allSubviews(in root: UIView) -> [UIView] {
        root.subviews + root.subviews.flatMap { allSubviews(in: $0) }
    }
}
