//
//  ScrollDirectionImmersionTracker.swift
//  Luna
//

import LunaDesignSystem
import LunaReaderUI
import UIKit

/// The scroll-reader chrome policy is intentionally about the host viewport,
/// not the portrait card nested inside it. Every iPad gets tap-only chrome even
/// in a narrow multitasking window; a future foldable/landscape phone gets it
/// when its available screen is wider than tall.
enum ReaderCardViewportPolicy {
    static func usesTapOnlyScrollChrome(
        userInterfaceIdiom: UIUserInterfaceIdiom,
        viewportSize: CGSize
    ) -> Bool {
        userInterfaceIdiom == .pad || viewportSize.width > viewportSize.height
    }
}

/// The centered reader supplies the current presentation and applies drag and release updates.
protocol ReaderImmersionTrackerDelegate: AnyObject {
    /// The reader wants the host chrome faded away (`immersed` true — reading is
    /// under way) or back in. `extendsCard` mirrors the host's own choice of
    /// whether an immersed layout should extend into the freed room: true for the
    /// scroll reader (more content shows), false for RSVP, whose fixed layout
    /// must not move when playback starts — only the chrome fades.
    func immersionTracker(
        _ tracker: ScrollDirectionImmersionTracker,
        didChangeImmersion immersed: Bool, extendsCard: Bool)

    /// Whether this scroll view's dismissal can still run in reverse.
    func canReverseScrollDismissal(
        _ tracker: ScrollDirectionImmersionTracker, in scrollView: UIScrollView
    ) -> Bool

    /// Nil for scroll views other than the centered card's focused reading surface.
    func immersionProgress(in scrollView: UIScrollView) -> CGFloat?
    func trackImmersion(progress: CGFloat)
    func settleImmersion(immersed: Bool)
}

/// Drives chrome from the focused reader’s pan and momentum, or from RSVP playback.
final class ScrollDirectionImmersionTracker: RSVPPlaybackObserving {

    /// False on large/wide hosts, where scrolling must never change card chrome.
    /// RSVP callbacks remain active because its play/pause state is independent
    /// of this scroll-only gate.
    var allowsScrollDrivenImmersion = true {
        didSet {
            guard !allowsScrollDrivenImmersion else { return }
            cancelDrag()
        }
    }

    weak var delegate: ReaderImmersionTrackerDelegate?

    /// Whether the tracker currently reports. Side cards' readers are live but
    /// inert, so the host sets this only while its card is centered; going
    /// inactive drops any in-progress directional run.
    var isActive = false {
        didSet {
            guard !isActive else { return }
            cancelDrag()
        }
    }

    private var scrollObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// Ignore synchronous TextKit and UIKit offset writes during a card resize.
    private var applyingScrollImmersion = false
    private weak var draggedScrollView: UIScrollView?
    // Scroll Reader reparents its text pan onto the containing viewport.
    private let panOwners = NSMapTable<UIPanGestureRecognizer, UIScrollView>.weakToWeakObjects()
    private var lastFingerTranslation: CGFloat = 0
    private var startingProgress: CGFloat?
    private var lastProgress: CGFloat?
    private var pendingBottomRestore = false
    private var momentumSettle: Timer?

    /// Finger travel from fully surfaced to fully immersed.
    private static let transitionTravel: CGFloat = 100
    /// A downward reading gesture this close to the bottom must not dismiss
    /// chrome. The position-driven bottom restore is about to take ownership,
    /// and letting the directional rule fire in the same region makes the two
    /// states fight while the scroll view is still decelerating.
    private static let bottomDismissalDeadZoneViewportFraction: CGFloat = 0.5
    /// How near the very end of the article counts as "reached the end" for the
    /// bottom restore. Small on purpose: the chrome returns as the last of the
    /// content arrives at the viewport's bottom edge, not a card-height early.
    /// (A settling scroll can stop a point or two short of the exact maximum.)
    private static let bottomRestoreTolerance: CGFloat = 12

    /// A dead zone may never be more than this much of the whole scroll range.
    /// The zone above is a fraction of the VIEWPORT measured from the end of the
    /// CONTENT, so on an article only a little longer than one screen it covers
    /// the entire scroll range — and then no downward gesture anywhere in the
    /// article can dismiss the chrome at all. Keeping it proportional to the
    /// article as well leaves the dismissal reachable on a short one (`0.25`
    /// leaves the fade-out's own travel clear for any range over ~133pt, below
    /// which there is barely a card's worth of content to immerse into).
    private static let bottomDismissalDeadZoneRangeFraction: CGFloat = 0.25

    /// Where the bottom dead zone begins, as a distance from the article's end.
    /// A long article takes the viewport-proportional zone unchanged; a short one
    /// is capped by its own length so it keeps a region where reading on still
    /// dismisses the chrome.
    private static func dismissalDeadZoneStart(viewportHeight: CGFloat, scrollableRange: CGFloat) -> CGFloat {
        min(viewportHeight * bottomDismissalDeadZoneViewportFraction,
            scrollableRange * bottomDismissalDeadZoneRangeFraction)
    }

    /// Hooks the immersion triggers onto `root`'s live content (KVO on every
    /// scroll view, play-state callbacks on every RSVP controller). Idempotent
    /// for scroll views (already-observed ones are skipped) — call again
    /// whenever the reader's hierarchy changes (a dive, pop, mode switch, or
    /// late embed swaps the live scroll views / RSVP controllers).
    func observe(_ root: UIViewController) {
        for rsvp in Self.rsvpControllers(of: root) {
            rsvp.playbackObserver = self
        }
        for scrollView in Self.scrollViews(in: root.view) {
            let key = ObjectIdentifier(scrollView)
            guard scrollObservations[key] == nil else { continue }
            panOwners.setObject(scrollView, forKey: scrollView.panGestureRecognizer)
            scrollView.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
            // Synchronous on purpose: isDragging/isDecelerating must be sampled
            // at change time — deferred to the next runloop, a quick flick's
            // whole gesture reads as already-settled.
            scrollObservations[key] = scrollView.observe(\.contentOffset, options: [.old]) {
                [weak self] scrollView, change in
                self?.handleOffsetChange(of: scrollView, previousOffset: change.oldValue?.y)
            }
        }
    }

    private func handleOffsetChange(of scrollView: UIScrollView, previousOffset: CGFloat?) {
        guard isActive, allowsScrollDrivenImmersion, !applyingScrollImmersion,
              scrollView.isDecelerating, !scrollView.isDragging,
              !ScrollPresentationState.isSuppressed(for: scrollView),
              let progress = delegate?.immersionProgress(in: scrollView)
        else { return }
        let (position, maximum) = scrollPosition(in: scrollView)
        guard maximum > 0 else { return }
        let oldPosition = min(max(0, (previousOffset ?? scrollView.contentOffset.y)
                                    + scrollView.adjustedContentInset.top), maximum)
        if progress == 1 { _ = delegate?.canReverseScrollDismissal(self, in: scrollView) }
        if progress > 0, maximum - position <= Self.bottomRestoreTolerance, position > oldPosition {
            apply { delegate?.immersionTracker(self, didChangeImmersion: false, extendsCard: true) }
        } else if position < oldPosition, position < Self.transitionTravel {
            let next = min(progress, position / Self.transitionTravel)
            if next < progress {
                apply { delegate?.trackImmersion(progress: next) }
                settleAfterMomentum(at: next, in: scrollView)
            }
        }
    }

    private func scrollPosition(in scrollView: UIScrollView) -> (position: CGFloat, maximum: CGFloat) {
        let insets = scrollView.adjustedContentInset
        let maximum = max(0, scrollView.contentSize.height + insets.top + insets.bottom - scrollView.bounds.height)
        return (min(max(0, scrollView.contentOffset.y + insets.top), maximum), maximum)
    }

    /// UIKit can clamp or compensate the offset while preparing a new viewport.
    /// Finger translation in the window survives both changes and rubber-banding.
    func trackDrag(in scrollView: UIScrollView, translation: CGPoint) {
        guard isActive, allowsScrollDrivenImmersion,
              let progress = delegate?.immersionProgress(in: scrollView) else { return }
        if draggedScrollView !== scrollView {
            guard abs(translation.y) > abs(translation.x) else { return }
            draggedScrollView = scrollView
            lastFingerTranslation = 0
        }
        let delta = lastFingerTranslation - translation.y
        lastFingerTranslation = translation.y
        guard delta != 0 else { return }
        cancelMomentumSettle()
        let (position, maximum) = scrollPosition(in: scrollView)
        guard maximum > 0 else { return }
        let remaining = maximum - position
        pendingBottomRestore = progress > 0 && remaining <= Self.bottomRestoreTolerance && delta > 0

        // A completed dismissal is reversible near the top or while its old
        // column is still visible. Sample the column when fully immersed so
        // revisiting it later cannot re-arm reversal.
        let canReverse = progress == 1 && delegate?.canReverseScrollDismissal(self, in: scrollView) == true
        let next: CGFloat
        if delta > 0 {
            let deadZone = Self.dismissalDeadZoneStart(viewportHeight: scrollView.bounds.height,
                                                      scrollableRange: maximum)
            guard remaining > deadZone else { return }
            next = min(1, progress + delta / Self.transitionTravel)
        } else if progress < 1 {
            next = max(0, progress + delta / Self.transitionTravel)
        } else {
            let directional = canReverse ? max(0, 1 + delta / Self.transitionTravel) : 1
            next = min(directional, position / Self.transitionTravel)
        }
        guard next != progress else { return }
        if startingProgress == nil { startingProgress = progress }
        lastProgress = next
        apply {
            delegate?.trackImmersion(progress: next)
            // No animation is owed at an endpoint the finger already reached.
            if next == 0 || next == 1 { delegate?.settleImmersion(immersed: next == 1) }
        }
    }

    /// UIKit may coast to rest partway through the top band. Keep the same
    /// position-driven presentation through its last offset, then settle it.
    private func settleAfterMomentum(at progress: CGFloat, in scrollView: UIScrollView) {
        if progress == 0 {
            cancelMomentumSettle()
            delegate?.settleImmersion(immersed: false)
            return
        }
        guard momentumSettle == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak scrollView] timer in
            guard let self, let scrollView else { timer.invalidate(); return }
            guard !scrollView.isDecelerating, !scrollView.isTracking else { return }
            self.cancelMomentumSettle()
            if let current = self.delegate?.immersionProgress(in: scrollView) {
                self.delegate?.settleImmersion(immersed: current >= 0.5)
            }
        }
        momentumSettle = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelMomentumSettle() {
        momentumSettle?.invalidate()
        momentumSettle = nil
    }

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        guard let scrollView = panOwners.object(forKey: pan) else { return }
        switch pan.state {
        case .began, .changed:
            trackDrag(in: scrollView, translation: pan.translation(in: scrollView.window))
        case .ended where scrollView === draggedScrollView:
            trackDrag(in: scrollView, translation: pan.translation(in: scrollView.window))
            endDrag(cancelled: false)
        case .cancelled, .failed:
            if scrollView === draggedScrollView { endDrag(cancelled: true) }
        default: break
        }
    }

    func endDrag(cancelled: Bool) {
        let progress = cancelled ? startingProgress : lastProgress
        let restoreEnd = pendingBottomRestore && !cancelled
        draggedScrollView = nil
        startingProgress = nil
        lastFingerTranslation = 0
        lastProgress = nil
        pendingBottomRestore = false
        apply {
            if restoreEnd {
                delegate?.immersionTracker(self, didChangeImmersion: false, extendsCard: true)
            } else if let progress {
                delegate?.settleImmersion(immersed: progress >= 0.5)
            }
        }
    }

    private func cancelDrag() {
        if momentumSettle != nil, let delegate {
            cancelMomentumSettle()
            delegate.settleImmersion(immersed: false)
        }
        if draggedScrollView != nil { endDrag(cancelled: true) }
    }

    private func apply(_ change: () -> Void) {
        applyingScrollImmersion = true
        defer { applyingScrollImmersion = false }
        change()
    }

    /// RSVP immerses without the card-bottom extension: its layout is fixed, so
    /// play/pause must not move anything on screen.
    func rsvpReader(_ reader: RSVPViewController, didChangePlaybackState playing: Bool) {
        guard isActive else { return }
        delegate?.immersionTracker(self, didChangeImmersion: playing, extendsCard: false)
    }

    private static func rsvpControllers(of root: UIViewController) -> [RSVPViewController] {
        var found: [RSVPViewController] = []
        for child in root.children {
            if let rsvp = child as? RSVPViewController { found.append(rsvp) }
            found.append(contentsOf: rsvpControllers(of: child))
        }
        return found
    }

    private static func scrollViews(in root: UIView, depth: Int = 0) -> [UIScrollView] {
        guard depth < 8 else { return [] }
        var found: [UIScrollView] = []
        for subview in root.subviews {
            if let scroll = subview as? UIScrollView { found.append(scroll) }
            found.append(contentsOf: scrollViews(in: subview, depth: depth + 1))
        }
        return found
    }
}
