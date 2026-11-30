//
//  ScrollDirectionImmersionTrackerTests.swift
//  LunaTests
//
import LunaDesignSystem
import UIKit
import XCTest
@testable import Luna

final class ScrollDirectionImmersionTrackerTests: XCTestCase {

    /// `isDragging`/`isDecelerating` are read-only, gesture-driven state on a
    /// real `UIScrollView` — this subclass makes them test-settable so
    /// `contentOffset` writes can simulate a user drag deterministically.
    private final class FakeScrollView: UIScrollView {
        var fakeIsDragging = false
        var fakeIsDecelerating = false
        override var isDragging: Bool { fakeIsDragging }
        override var isDecelerating: Bool { fakeIsDecelerating }
    }

    private final class ImmersionHost: ReaderImmersionTrackerDelegate {
        var progress: CGFloat = 0
        var updates: [CGFloat] = []
        var snaps: [Bool] = []
        var canReverse = false
        var onUpdate: (() -> Void)?

        func immersionTracker(
            _ tracker: ScrollDirectionImmersionTracker, didChangeImmersion immersed: Bool, extendsCard: Bool
        ) { settleImmersion(immersed: immersed) }

        func canReverseScrollDismissal(
            _ tracker: ScrollDirectionImmersionTracker, in scrollView: UIScrollView
        ) -> Bool { canReverse }

        func immersionProgress(in scrollView: UIScrollView) -> CGFloat? { progress }

        func trackImmersion(progress: CGFloat) {
            self.progress = progress
            updates.append(progress)
            onUpdate?()
        }

        func settleImmersion(immersed: Bool) {
            snaps.append(immersed)
            progress = immersed ? 1 : 0
        }
    }

    private var container: UIViewController!
    private var scrollView: FakeScrollView!
    private var tracker: ScrollDirectionImmersionTracker!
    private var host: ImmersionHost!

    override func setUp() {
        super.setUp()
        container = UIViewController()
        container.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        scrollView = FakeScrollView(frame: container.view.bounds)
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentSize = CGSize(width: 400, height: 4000)
        container.view.addSubview(scrollView)

        tracker = ScrollDirectionImmersionTracker()
        host = ImmersionHost()
        tracker.delegate = host
        tracker.observeScroll(in: scrollView)
        tracker.isActive = true
    }

    private var fingerY: CGFloat = 0

    private func drag(to y: CGFloat) {
        fingerY -= y - scrollView.contentOffset.y
        scrollView.fakeIsDragging = true
        scrollView.contentOffset.y = y
        tracker.trackDrag(in: scrollView, translation: CGPoint(x: 0, y: fingerY))
    }

    func testDragTracksDistanceAndReversesBeforeRelease() {
        drag(to: 15)
        drag(to: 65)
        drag(to: 35)
        XCTAssertEqual(host.updates.count, 3)
        for (actual, expected) in zip(host.updates, [0.15, 0.65, 0.35]) {
            XCTAssertEqual(actual, expected, accuracy: 0.001)
        }
        XCTAssertTrue(host.snaps.isEmpty)
        tracker.endDrag(cancelled: false)
        XCTAssertEqual(host.snaps, [false])
    }

    func testReleasingBeyondHalfSettlesIntoReading() {
        drag(to: 60)
        XCTAssertTrue(host.snaps.isEmpty)
        tracker.endDrag(cancelled: false)
        XCTAssertEqual(host.snaps, [true])
    }

    func testOffsetCompensationDoesNotCountAsDrag() {
        drag(to: 30)
        ScrollPresentationState.setSuppressed(true, for: scrollView)
        scrollView.contentOffset.y = 430
        ScrollPresentationState.recordOffsetAdjustment(400, for: scrollView)
        ScrollPresentationState.setSuppressed(false, for: scrollView)
        drag(to: 445)
        XCTAssertEqual(host.progress, 0.45, accuracy: 0.001)
    }

    func testSynchronousViewportResizeDoesNotReenterOrPolluteNextDelta() {
        host.onUpdate = { self.scrollView.contentOffset.y = 210 }
        drag(to: 20)
        host.onUpdate = nil
        drag(to: 220)
        XCTAssertEqual(host.updates.count, 2)
        XCTAssertEqual(host.progress, 0.3, accuracy: 0.001)
    }

    func testFullscreenRestoresOverFinalTravelIncludingAdjustedInset() {
        host.progress = 1
        scrollView.contentInset.top = 40
        scrollView.contentOffset.y = 500
        drag(to: 200)
        XCTAssertTrue(host.updates.isEmpty)
        drag(to: 25)
        XCTAssertEqual(host.progress, 0.65, accuracy: 0.001)
        drag(to: 0)
        XCTAssertEqual(host.progress, 0.4, accuracy: 0.001)
        drag(to: -40)
        XCTAssertEqual(host.progress, 0)
    }

    func testUpwardDragCanStillReverseWhileRetainedLinesAreVisible() {
        host.progress = 1
        host.canReverse = true
        scrollView.contentOffset.y = 600
        drag(to: 590)
        XCTAssertEqual(host.progress, 0.9, accuracy: 0.001)
    }

    func testMomentumOnlyRestoresAtArticleBoundaries() {
        scrollView.fakeIsDecelerating = true
        scrollView.contentOffset.y = 320
        XCTAssertTrue(host.snaps.isEmpty)
        host.progress = 1
        scrollView.contentOffset.y = 65
        XCTAssertEqual(host.progress, 0.65)
        XCTAssertTrue(host.snaps.isEmpty)
        scrollView.contentOffset.y = 0
        XCTAssertEqual(host.snaps, [false])
        host.progress = 1
        scrollView.contentOffset.y = 3199
        XCTAssertEqual(host.snaps, [false, false])
    }

    func testAtBottomRestoreWaitsUntilFingerLifts() {
        host.progress = 1
        scrollView.contentOffset.y = 3050
        drag(to: 3195)
        XCTAssertTrue(host.snaps.isEmpty)
        tracker.endDrag(cancelled: false)
        XCTAssertEqual(host.snaps, [false])
    }

    func testShortArticleStillDismissesAndHasProtectedTail() {
        scrollView.contentSize.height = 1200
        drag(to: 60)
        XCTAssertEqual(host.progress, 0.6)
        tracker.endDrag(cancelled: true)
        XCTAssertEqual(host.snaps, [false])
        scrollView.fakeIsDragging = false
        scrollView.contentOffset.y = 310
        drag(to: 370)
        XCTAssertEqual(host.progress, 0)
    }

    func testInactiveAndTapOnlyCardsIgnoreScrollAndCancelPartialDrag() {
        drag(to: 35)
        tracker.isActive = false
        XCTAssertEqual(host.snaps, [false])
        drag(to: 75)
        tracker.allowsScrollDrivenImmersion = false
        tracker.isActive = true
        drag(to: 95)
        XCTAssertEqual(host.updates, [0.35])
    }

    func testProgrammaticOffsetsDoNotDriveChrome() {
        scrollView.contentOffset.y = 250
        scrollView.contentOffset.y = 0
        XCTAssertTrue(host.updates.isEmpty)
        XCTAssertTrue(host.snaps.isEmpty)
    }

    func testFingerKeepsRestoringAfterViewportClampsItsOffset() {
        host.progress = 1
        host.canReverse = true
        scrollView.contentOffset.y = 90
        host.onUpdate = { self.scrollView.contentOffset.y = 0 }
        tracker.trackDrag(in: scrollView, translation: CGPoint(x: 0, y: 10))
        tracker.trackDrag(in: scrollView, translation: CGPoint(x: 0, y: 65))
        XCTAssertEqual(host.progress, 0.35, accuracy: 0.001)
        XCTAssertTrue(host.snaps.isEmpty)
        tracker.endDrag(cancelled: false)
        XCTAssertEqual(host.snaps, [false])
    }

    func testReleasingTopRubberBandDoesNotDismissChrome() {
        scrollView.contentInset.top = 40
        scrollView.contentOffset.y = -40
        drag(to: -110)
        drag(to: -65)
        XCTAssertTrue(host.updates.isEmpty)
        drag(to: -34)
        XCTAssertEqual(host.progress, 0.06, accuracy: 0.001)
    }

    func testChangingFocusedSurfaceCancelsPartialDragAndDetachesMomentum() {
        drag(to: 30)
        tracker.observeScroll(in: nil)
        XCTAssertEqual(host.snaps, [false])
        host.progress = 1
        scrollView.fakeIsDragging = false
        scrollView.fakeIsDecelerating = true
        scrollView.contentOffset.y = 0
        XCTAssertEqual(host.progress, 1)
    }

    func testHorizontalPanDoesNotPrepareReaderLayout() {
        tracker.trackDrag(in: scrollView, translation: CGPoint(x: 40, y: -3))
        XCTAssertTrue(host.updates.isEmpty)
    }

}

final class ReaderCardViewportPolicyTests: XCTestCase {

    func testEveryIPadUsesTapOnlyScrollChromeIncludingNarrowWindows() {
        XCTAssertTrue(ReaderCardViewportPolicy.usesTapOnlyScrollChrome(
            userInterfaceIdiom: .pad,
            viewportSize: CGSize(width: 500, height: 900)))
    }

    func testWiderThanTallPhoneUsesTapOnlyScrollChrome() {
        XCTAssertTrue(ReaderCardViewportPolicy.usesTapOnlyScrollChrome(
            userInterfaceIdiom: .phone,
            viewportSize: CGSize(width: 900, height: 500)))
    }

    func testPortraitPhoneKeepsDirectionalScrollChrome() {
        XCTAssertFalse(ReaderCardViewportPolicy.usesTapOnlyScrollChrome(
            userInterfaceIdiom: .phone,
            viewportSize: CGSize(width: 430, height: 932)))
    }
}
