//
//  CardEclipseAnimator.swift
//  LunaDesignSystem
//
//  The carousel's page transition, staged as a solar eclipse. The incoming side
//  card (the moon) slides over the centered outgoing card (the sun), growing
//  slightly past full size, its resting darkness easing from 70% to 60% and then
//  snapping to full color right at the zenith. The outgoing card stays put and
//  holds almost unchanged for most of the crossing — only in the final stretch
//  does it flash bright and the corona (a hot rim inside a wide halo) bloom
//  around its silhouette, while the rest of the screen darkens. Just at the
//  zenith a star-shaped point light — white-hot core, quick falloff, diffraction
//  spikes — flares on the edge covered last (the final sliver of sun), centered
//  vertically. Meanwhile the far peek card fades to black, merging with the
//  darkened background, and is retired at totality. As the scene lifts back out
//  of totality the two reappearing side cards — the outgoing card, now living on
//  the opposite side, and a freshly mounted peek on the vacated side — slide in
//  from their screen edges to their peek positions (at the resting side-card
//  darkness) on a smooth curve, rather than popping in place.
//
//  The ingress runs inside a UIViewPropertyAnimator so an interactive pan can
//  scrub it forward and back with the finger; releasing either finishes through
//  the zenith or reverses back to rest. Taps and scrub commits run the same
//  transition non-interactively. The transition owns only the dressing (dimmer, whitening,
//  corona, flare, black veils) and the incoming card's motion — the carousel's
//  `atZenith` callback does the slot bookkeeping and reports the affected views
//  back for the egress reveal.
//
//  Two other transitions in the app stage the same "solar eclipse" motif.
//  `InlineReaderEclipseTransition` (LunaReaderUI) reuses `makeCorona` and
//  `EclipseFlareView` from here directly for its own reveal. `LunarEclipseTransition`
//  (LunaTransitions) draws its own corona and point light instead, because it
//  eclipses an arbitrary snapshot shape (a save row) rather than a
//  rounded card, so it can't share this file's card-shaped drawing.
//

import UIKit

/// What the carousel changed at the zenith, for the transition to reveal on egress.
public struct CardEclipseZenithResult {
    /// Side cards revealed after totality. An adjacent page reuses the outgoing
    /// card on one side and mounts the next peek on the other; a multi-card jump
    /// instead supplies the two peeks surrounding its new center.
    public let reappearingPeeks: [UIView]

    public init(reappearingPeeks: [UIView]) {
        self.reappearingPeeks = reappearingPeeks
    }
}

/// One eclipse page transition — interactive or automatic. Create it, then either
/// `animateToFinish()` (taps, scrub commits) or drive it with `update(fraction:)` +
/// `finishInteractive()` / `cancelInteractive()` from a pan.
public final class CardEclipseTransition {

    /// Standard timing for peek taps and finger-driven page transitions.
    public static let duration: TimeInterval = 0.62
    /// Direct scrubber taps are intentional jumps and should resolve more
    /// briskly than a page gesture while preserving the same choreography.
    public static let scrubberTapDuration: TimeInterval = 0.44
    /// The incoming card overshoots full size slightly at the zenith, guaranteeing
    /// the outgoing card is entirely covered when the slots are re-stacked.
    public static let zenithScale: CGFloat = 1.03

    private let container: UIView
    private let outgoing: CarouselCardView
    private let incoming: CarouselCardView
    private let atZenith: () -> CardEclipseZenithResult
    private let completion: (_ finished: Bool) -> Void
    private let totalDuration: TimeInterval

    private let ingress: UIViewPropertyAnimator
    private let dimmer: UIView
    private let corona: UIView
    private let flare: EclipseFlareView
    private let whitening: UIView
    private var oppositeVeil: UIView?
    private var egress: UIViewPropertyAnimator?

    /// One monotonic state is enough to make every exit path deterministic.
    /// In particular, an interruption after totality is a finished page turn,
    /// while an interruption before totality is a cancelled one.
    private enum Phase: Equatable {
        case ready
        case tracking
        case ingress
        case egress
        case completed
    }
    private var phase: Phase = .ready

    /// - Parameters:
    ///   - container: the card area; dressing views are added to it.
    ///   - forward: paging direction (true = to the next card, incoming from the
    ///     trailing side).
    ///   - incomingTargetCenter: the centered slot's center point.
    ///   - dimmingBounds: region (in container coordinates) the darkening veil
    ///     covers — typically extending past the cards over the scrub area.
    ///   - atZenith: slot bookkeeping, run behind the veils at total coverage.
    ///   - completion: `finished` is false when an interactive run was cancelled
    ///     (everything is back at rest and no swap happened).
    public init(
        in container: UIView,
        outgoing: CarouselCardView,
        incoming: CarouselCardView,
        oppositePeek: UIView?,
        forward: Bool,
        incomingTargetCenter: CGPoint,
        dimmingBounds: CGRect,
        duration: TimeInterval = CardEclipseTransition.duration,
        atZenith: @escaping () -> CardEclipseZenithResult,
        completion: @escaping (_ finished: Bool) -> Void
    ) {
        self.container = container
        self.outgoing = outgoing
        self.incoming = incoming
        self.atZenith = atZenith
        self.completion = completion
        totalDuration = max(duration, 0.01)

        let outgoingFrame = outgoing.frame

        // Dressing, bottom to top: the black-veiled opposite peek stays below the
        // dimmer; the corona, sun (outgoing), flare, and moon (incoming) above it —
        // the moon on top, so it masks the flare as it covers the sun's last edge.
        dimmer = UIView(frame: dimmingBounds)
        dimmer.backgroundColor = .black
        dimmer.alpha = 0
        container.addSubview(dimmer)

        corona = Self.makeCorona(frame: outgoingFrame, loadsHaloAsynchronously: true)
        corona.alpha = 0
        container.addSubview(corona)

        container.bringSubviewToFront(outgoing)
        container.bringSubviewToFront(incoming)

        whitening = UIView(frame: outgoing.bounds)
        whitening.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        whitening.backgroundColor = .white
        whitening.alpha = 0
        whitening.isUserInteractionEnabled = false
        outgoing.addSubview(whitening)

        if let oppositePeek {
            let veil = UIView(frame: oppositePeek.bounds)
            veil.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            veil.backgroundColor = .black
            veil.alpha = 0
            veil.isUserInteractionEnabled = false
            oppositePeek.addSubview(veil)
            oppositeVeil = veil
        }

        // The last sliver of sun: the edge the moon covers last. The incoming card
        // sweeps from one side, so coverage completes at the outgoing card's
        // opposite edge, centered vertically. The frame is much larger than the
        // visible core — the diffraction spikes need the room.
        flare = EclipseFlareView()
        let flareDiameter: CGFloat = 130
        let flareCenter = CGPoint(
            x: forward ? outgoingFrame.minX : outgoingFrame.maxX,
            y: outgoingFrame.midY)
        flare.frame = CGRect(
            x: flareCenter.x - flareDiameter / 2,
            y: flareCenter.y - flareDiameter / 2,
            width: flareDiameter,
            height: flareDiameter)
        flare.alpha = 0
        flare.transform = CGAffineTransform(scaleX: 0.45, y: 0.45)
        // Below the moon: the incoming card masks the bright point, so only the
        // part of the star still outside the moon's edge shows (diamond ring),
        // and it is swallowed as the edge sweeps past.
        container.insertSubview(flare, belowSubview: incoming)

        let ingressDuration = totalDuration * 0.66
        let dimmer = self.dimmer
        let corona = self.corona
        let flare = self.flare
        let whitening = self.whitening
        let oppositeVeil = self.oppositeVeil

        // The ingress is keyframed inside a property animator so a pan can scrub
        // it (scrubs linearly — keyframe timing then maps to finger travel).
        ingress = UIViewPropertyAnimator(duration: ingressDuration, curve: .easeInOut) {
            incoming.center = incomingTargetCenter
            incoming.transform = CGAffineTransform(scaleX: Self.zenithScale, y: Self.zenithScale)
            UIView.animateKeyframes(withDuration: ingressDuration, delay: 0) {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 1) {
                    oppositeVeil?.alpha = 1
                }
                // The incoming card's resting darkness lifts only slightly while
                // it crosses…
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.85) {
                    incoming.dimAlpha = 0.6
                }
                // …then drops to full color very rapidly right at the zenith.
                UIView.addKeyframe(withRelativeStartTime: 0.85, relativeDuration: 0.15) {
                    incoming.dimAlpha = 0
                }
                // The sun stays essentially unchanged for most of the crossing…
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.8) {
                    whitening.alpha = 0.06
                }
                // …then flashes bright in the last moments before totality.
                UIView.addKeyframe(withRelativeStartTime: 0.8, relativeDuration: 0.2) {
                    whitening.alpha = 0.92
                }
                // The corona is barely there until the sun is nearly covered…
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.8) {
                    corona.alpha = 0.08
                }
                // …and blooms to full only right at the moment of overlap, as
                // the rest of the screen falls dark.
                UIView.addKeyframe(withRelativeStartTime: 0.8, relativeDuration: 0.2) {
                    corona.alpha = 1
                }
                UIView.addKeyframe(withRelativeStartTime: 0.3, relativeDuration: 0.7) {
                    dimmer.alpha = 0.72
                }
                UIView.addKeyframe(withRelativeStartTime: 0.82, relativeDuration: 0.18) {
                    flare.alpha = 1
                    flare.transform = .identity
                }
            }
        }
        ingress.addCompletion { [weak self] position in
            guard let self else { return }
            guard self.phase == .ingress else { return }
            if position == .end {
                self.runZenithAndEgress()
            } else {
                self.terminate(finished: false)
            }
        }
    }

    // MARK: - Automatic run (taps, scrub commits)

    public func animateToFinish() {
        guard phase == .ready else { return }
        phase = .ingress
        ingress.startAnimation()
    }

    // MARK: - Interactive driving (inset pan)

    /// Scrubs the ingress to `fraction` (clamped to 0...1) of the way to zenith.
    public func update(fraction: CGFloat) {
        guard phase == .ready || phase == .tracking else { return }
        if phase == .ready {
            phase = .tracking
            ingress.pauseAnimation()
        }
        if ingress.state == .active {
            ingress.fractionComplete = min(max(fraction, 0), 0.999)
        }
    }

    /// Plays the rest of the ingress, then the zenith swap and egress.
    public func finishInteractive() {
        guard phase != .completed else { return }
        guard phase != .ready else {
            animateToFinish()
            return
        }
        guard phase == .tracking else { return }
        phase = .ingress
        guard ingress.state == .active else { runZenithAndEgress(); return }
        ingress.isReversed = false
        ingress.continueAnimation(
            withTimingParameters: UICubicTimingParameters(animationCurve: .easeIn),
            durationFactor: 1 - ingress.fractionComplete)
    }

    /// Plays the ingress backwards to rest; no swap happens.
    public func cancelInteractive() {
        guard phase != .completed else { return }
        guard phase != .ready else {
            terminate(finished: false)
            return
        }
        guard phase == .tracking else { return }
        phase = .ingress
        guard ingress.state == .active else { terminate(finished: false); return }
        ingress.isReversed = true
        ingress.continueAnimation(
            withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut),
            durationFactor: max(ingress.fractionComplete, 0.15))
    }

    /// Stops the transition immediately and removes every dressing view. If
    /// totality already swapped the cards, the page turn is settled as
    /// successful; otherwise it is restored to its original card. Safe to call
    /// repeatedly (for example from overlapping lifecycle callbacks).
    public func cancel() {
        switch phase {
        case .ready:
            terminate(finished: false)
        case .tracking, .ingress:
            ingress.stopAnimation(true)
            terminate(finished: false)
        case .egress:
            egress?.stopAnimation(true)
            terminate(finished: true)
        case .completed:
            break
        }
    }

    // MARK: - Zenith + egress

    private func runZenithAndEgress() {
        guard phase == .ingress else { return }
        phase = .egress
        // Total coverage: re-stack the slots behind the veils.
        whitening.removeFromSuperview()
        oppositeVeil?.removeFromSuperview()
        let result = atZenith()

        // Both reappearing side cards are placed at their resting peek slots by the
        // zenith swap; park each just past its screen edge (its outer edge flush
        // with the container edge) so the egress slides it in to its peek position
        // rather than popping it in place. The travel is exactly the peek amount.
        let containerWidth = container.bounds.width
        var slideIns: [(card: UIView, restingCenter: CGPoint)] = []
        for card in result.reappearingPeeks {
            container.insertSubview(card, belowSubview: dimmer)
            let restingCenter = card.center
            card.center = Self.offscreenPeekCenter(for: card, containerWidth: containerWidth)
            slideIns.append((card, restingCenter))
        }

        let incoming = self.incoming
        let dimmer = self.dimmer
        let corona = self.corona
        let flare = self.flare
        let egress = UIViewPropertyAnimator(
            duration: max(totalDuration - ingress.duration, 0.01),
            curve: .easeInOut)
        egress.addAnimations {
            dimmer.alpha = 0
            corona.alpha = 0
            incoming.transform = .identity
            for slideIn in slideIns { slideIn.card.center = slideIn.restingCenter }
            flare.alpha = 0
            flare.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        }
        egress.addCompletion { [weak self] _ in self?.terminate(finished: true) }
        self.egress = egress
        egress.startAnimation()
    }

    /// The off-screen center a resting peek card slides in from: its outer edge
    /// flush with the nearer container edge (fully off screen), on whichever side
    /// its resting slot lies. `card.frame` already reflects the card's scale, so
    /// the resulting travel to the resting center is exactly the peek amount.
    private static func offscreenPeekCenter(for card: UIView, containerWidth: CGFloat) -> CGPoint {
        let halfWidth = card.frame.width / 2
        let onLeft = card.center.x < containerWidth / 2
        let x = onLeft ? -halfWidth : containerWidth + halfWidth
        return CGPoint(x: x, y: card.center.y)
    }

    private func removeDressing() {
        for view in [dimmer, corona, flare, whitening, oppositeVeil].compactMap({ $0 }) {
            view.layer.removeAllAnimations()
        }
        dimmer.removeFromSuperview()
        corona.removeFromSuperview()
        flare.removeFromSuperview()
        whitening.removeFromSuperview()
        oppositeVeil?.removeFromSuperview()
    }

    private func terminate(finished: Bool) {
        guard phase != .completed else { return }
        phase = .completed
        ingress.stopAnimation(true)
        egress?.stopAnimation(true)
        egress = nil
        incoming.layer.removeAllAnimations()
        outgoing.layer.removeAllAnimations()
        removeDressing()
        completion(finished)
    }

    /// The corona around the sun's card-shaped silhouette. `EclipseCorona` draws
    /// a chromosphere hairline on the limb, a power-law halo, and uneven
    /// equatorial streamers, so the light reads as a corona rather than a lamp
    /// behind the card.
    public static func makeCorona(frame: CGRect, loadsHaloAsynchronously: Bool = false) -> UIView {
        let corona = EclipseCoronaView(
            bodySize: frame.size,
            cornerRadius: CarouselCardView.cornerRadius,
            tint: LunaSurfacePalette.atmosphereTint, loadsHaloAsynchronously: loadsHaloAsynchronously)
        corona.frame = frame
        return corona
    }
}

/// The diamond-ring point, drawn like a bright point light caught by a camera:
/// a white-hot core with a very quick radial falloff into a faint diffuse halo,
/// plus thin diffraction spikes — four long axis-aligned rays and four shorter
/// diagonals — so it reads as a star, not a dot. Drawn (not shadowed) so the
/// profile stays point-like.
public final class EclipseFlareView: UIView {
    public override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    /// The blown-out core of an overexposed highlight, and the cooler bloom a
    /// sensor smears around it.
    private static let core = UIColor(red: 1.00, green: 0.992, blue: 0.965, alpha: 1)
    private static let bloom = UIColor(red: 1.00, green: 0.965, blue: 0.900, alpha: 1)
    private static let tail = UIColor(red: 0.800, green: 0.860, blue: 1.00, alpha: 1)

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let maxRadius = min(bounds.width, bounds.height) / 2

        // Core: clipped-white, dropping off almost immediately into a warm bloom
        // that cools as it spreads — the chromatic drift of a real overexposure,
        // where the highlight burns out warm and the flare tail goes blue.
        let colors: [CGColor] = [
            Self.core.cgColor,
            Self.core.cgColor,
            Self.bloom.withAlphaComponent(0.62).cgColor,
            Self.bloom.withAlphaComponent(0.24).cgColor,
            Self.tail.withAlphaComponent(0.09).cgColor,
            Self.tail.withAlphaComponent(0.02).cgColor,
            UIColor.clear.cgColor,
        ]
        let locations: [CGFloat] = [0, 0.04, 0.09, 0.17, 0.32, 0.6, 1]
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: locations) {
            context.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: maxRadius,
                options: .drawsAfterEndLocation)
        }

        // Diffraction spikes. A real aperture never produces a perfectly regular
        // star: lengths and brightnesses vary spike to spike and the whole set is
        // rotated off the axes, so the fixed jitter table below is what keeps this
        // from reading as a synthetic asterisk.
        let jitter: [(length: CGFloat, alpha: CGFloat)] = [
            (1.00, 0.92), (0.34, 0.34), (0.62, 0.52), (0.28, 0.26),
            (0.88, 0.78), (0.31, 0.30), (0.55, 0.46), (0.26, 0.24),
        ]
        let rotation: CGFloat = 0.14
        for (index, spike) in jitter.enumerated() {
            let angle = rotation + CGFloat(index) * .pi / 4
            drawSpike(
                context: context,
                center: center,
                angle: angle,
                length: maxRadius * spike.length,
                halfWidth: maxRadius * (0.018 + 0.012 * spike.length),
                peakAlpha: spike.alpha)
        }

        // The lens ghost: a faint ring concentric with the highlight, thrown by
        // internal reflections. Barely visible, but it is the detail that makes a
        // bright point read as photographed rather than drawn.
        drawGhostRing(context: context, center: center, radius: maxRadius * 0.52)
    }

    private func drawGhostRing(context: CGContext, center: CGPoint, radius: CGFloat) {
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                Self.tail.withAlphaComponent(0).cgColor,
                Self.tail.withAlphaComponent(0.034).cgColor,
                Self.bloom.withAlphaComponent(0.018).cgColor,
                Self.tail.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0, 0.45, 0.62, 1])
        else { return }
        context.saveGState()
        context.addEllipse(in: CGRect(
            x: center.x - radius, y: center.y - radius,
            width: radius * 2, height: radius * 2))
        context.addEllipse(in: CGRect(
            x: center.x - radius * 0.78, y: center.y - radius * 0.78,
            width: radius * 1.56, height: radius * 1.56))
        context.clip(using: .evenOdd)
        context.drawRadialGradient(
            gradient,
            startCenter: center, startRadius: radius * 0.78,
            endCenter: center, endRadius: radius,
            options: [])
        context.restoreGState()
    }

    /// One tapered ray from the center: a thin concave-sided kite filled with a
    /// white-to-clear gradient along its length, so it thins and fades to the tip.
    private func drawSpike(context: CGContext, center: CGPoint, angle: CGFloat,
                           length: CGFloat, halfWidth: CGFloat, peakAlpha: CGFloat) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -halfWidth))
        path.addQuadCurve(to: CGPoint(x: length, y: 0),
                          control: CGPoint(x: length * 0.16, y: -halfWidth * 0.18))
        path.addQuadCurve(to: CGPoint(x: 0, y: halfWidth),
                          control: CGPoint(x: length * 0.16, y: halfWidth * 0.18))
        path.closeSubpath()

        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                Self.core.withAlphaComponent(peakAlpha).cgColor,
                Self.bloom.withAlphaComponent(peakAlpha * 0.38).cgColor,
                Self.tail.withAlphaComponent(peakAlpha * 0.10).cgColor,
                UIColor.clear.cgColor,
            ] as CFArray,
            locations: [0, 0.3, 0.6, 1])
        else { return }

        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: angle)
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(
            gradient,
            start: .zero,
            end: CGPoint(x: length, y: 0),
            options: [])
        context.restoreGState()
    }
}
