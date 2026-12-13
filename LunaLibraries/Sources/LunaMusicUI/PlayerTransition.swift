import UIKit

/// The player retains this delegate, including while a podcast detail is pushed.
@MainActor final class PlayerTransition: NSObject, UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate {
    private weak var player: UIViewController?
    private weak var artwork: UIImageView?
    private weak var table: UITableView?
    private var interaction: UIPercentDrivenInteractiveTransition?
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(drag))

    func install(on player: UIViewController, artwork: UIImageView, table: UITableView, queuePan: UIPanGestureRecognizer) {
        self.player = player
        self.artwork = artwork
        self.table = table
        pan.delegate = self
        player.view.addGestureRecognizer(pan)
        // The compact header owns downward pulls. The list gets first-class
        // scrolling everywhere except a downward pull starting at its top.
        pan.require(toFail: queuePan)
        table.panGestureRecognizer.require(toFail: pan)
    }

    private var modal: UIViewController? { player?.navigationController ?? player }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: player?.view)
        guard velocity.y > abs(velocity.x), modal?.transitionCoordinator == nil,
              modal?.presentedViewController == nil, interaction == nil else { return false }
        if let table, table.window != nil, table.alpha > 0, !table.isHidden,
           table.bounds.contains(pan.location(in: table)) {
            return table.contentOffset.y <= -table.adjustedContentInset.top + 0.5
        }
        return true
    }

    @objc private func drag() {
        guard let modal, let window = pan.view?.window else { return }
        let distance = max(1, window.bounds.height * 0.65)
        let y = pan.translation(in: window).y
        switch pan.state {
        case .began:
            let driver = UIPercentDrivenInteractiveTransition()
            driver.completionCurve = .easeOut
            interaction = driver
            modal.dismiss(animated: true)
        case .changed:
            interaction?.update(min(1, max(0, y / distance)))
        case .ended, .failed, .cancelled:
            let projected = y + pan.velocity(in: window).y * 0.18
            if pan.state == .ended && projected > distance * 0.3 {
                interaction?.finish()
            } else {
                interaction?.cancel()
            }
            interaction = nil
        default: break
        }
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PlayerAnimator(opening: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PlayerAnimator(opening: false)
    }

    func configure(_ container: UIViewController) {
        container.modalPresentationStyle = .custom
        container.modalPresentationCapturesStatusBarAppearance = true
        container.transitioningDelegate = self
    }

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        PlayerPresentation(presentedViewController: presented, presenting: presenting)
    }

    fileprivate var visibleArt: UIImageView? {
        if let navigation = player?.navigationController, navigation.topViewController !== player { return nil }
        return artwork
    }
}

/// Keep the library rendered underneath for scrubbing, but expose only the
/// full-screen transport to VoiceOver while it covers the mini player.
@MainActor private final class PlayerPresentation: UIPresentationController {
    private var previousAccessibilityState = false

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        previousAccessibilityState = presentingViewController.view.accessibilityElementsHidden
        presentingViewController.view.accessibilityElementsHidden = true
        presentedView?.accessibilityViewIsModal = true
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        if !completed { presentingViewController.view.accessibilityElementsHidden = previousAccessibilityState }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        if completed { presentingViewController.view.accessibilityElementsHidden = previousAccessibilityState }
    }
}

@MainActor private final class PlayerAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let opening: Bool
    init(opening: Bool) { self.opening = opening }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0.2 : 0.55
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        let container = context.containerView
        let modal = context.viewController(forKey: opening ? .to : .from)!
        let presenter = context.viewController(forKey: opening ? .from : .to)
        let library = (presenter as? UINavigationController)?.topViewController ?? presenter
        let mini = (library as? MusicScreenViewController)?.mini
        let full = modal.view!
        if opening {
            full.frame = context.finalFrame(for: modal)
            container.addSubview(full)
        }
        full.layoutIfNeeded()
        library?.view.layoutIfNeeded()
        let duration = transitionDuration(using: context)
        guard let mini, mini.window != nil, !UIAccessibility.isReduceMotionEnabled,
              let art = (modal.transitioningDelegate as? PlayerTransition)?.visibleArt else {
            full.alpha = opening ? 0 : 1
            UIView.animate(withDuration: duration, animations: {
                full.alpha = self.opening ? 1 : 0
            }) { _ in
                context.completeTransition(!context.transitionWasCancelled)
                full.alpha = 1
            }
            return
        }

        let bar = mini.convert(mini.bounds, to: container)
        let small = mini.art.convert(mini.art.bounds, to: container)
        let large = art.convert(art.bounds, to: container)
        let cover = UIImageView(image: art.image ?? mini.art.image)
        cover.contentMode = art.contentMode
        cover.backgroundColor = art.backgroundColor
        cover.tintColor = art.tintColor
        cover.clipsToBounds = true
        art.isHidden = true
        mini.art.alpha = 0

        // Crop the live player without relaying out its controls. The cover is
        // a sibling so it can travel independently of the shrinking viewport.
        let viewport = UIView(frame: full.frame)
        viewport.clipsToBounds = true
        viewport.layer.cornerCurve = .continuous
        let expanded = full.frame
        let resize = full.autoresizingMask
        full.autoresizingMask = []
        container.addSubview(viewport)
        viewport.addSubview(full)
        container.addSubview(cover)
        func setExpanded(_ isFull: Bool) {
            viewport.frame = isFull ? expanded : bar
            viewport.layer.cornerRadius = isFull ? 0 : mini.layer.cornerRadius
            full.center = CGPoint(x: viewport.bounds.midX, y: viewport.bounds.midY)
            cover.frame = isFull ? large : small
            cover.layer.cornerRadius = isFull ? art.layer.cornerRadius : mini.art.layer.cornerRadius
        }
        setExpanded(!opening)
        full.alpha = opening ? 0 : 1
        UIView.animateKeyframes(withDuration: duration, delay: 0, options: [.calculationModeLinear]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 1) {
                setExpanded(self.opening)
            }
            UIView.addKeyframe(withRelativeStartTime: self.opening ? 0 : 0.58, relativeDuration: 0.42) {
                full.alpha = self.opening ? 1 : 0
            }
        } completion: { _ in
            let finished = !context.transitionWasCancelled
            if self.opening == finished { container.addSubview(full) }
            else { full.removeFromSuperview() }
            full.autoresizingMask = resize
            full.frame = expanded
            full.alpha = 1
            art.isHidden = false
            mini.art.alpha = 1
            cover.removeFromSuperview()
            viewport.removeFromSuperview()
            context.completeTransition(finished)
        }
    }
}
