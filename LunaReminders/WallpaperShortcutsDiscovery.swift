import UIKit

@MainActor
enum WallpaperShortcutsDiscovery {
    private typealias Mode = ReminderWallpaperSettings.ContentMode
    private static func key(for mode: Mode) -> String { "wallpaper-shortcuts-seen.\(mode.rawValue)" }

    static let didUpdate = Notification.Name("WallpaperShortcutsDiscoveryDidUpdate")

    static func hasSeen(_ mode: ReminderWallpaperSettings.ContentMode) -> Bool {
        UserDefaults.standard.bool(forKey: key(for: mode))
    }

    static func markSeen(for mode: ReminderWallpaperSettings.ContentMode) {
        UserDefaults.standard.set(true, forKey: key(for: mode))
        NotificationCenter.default.post(name: didUpdate, object: nil)
    }

    static func reset(for mode: ReminderWallpaperSettings.ContentMode) {
        UserDefaults.standard.removeObject(forKey: key(for: mode))
        NotificationCenter.default.post(name: didUpdate, object: nil)
    }
}

final class WallpaperShortcutsGlow: UIView {
    var isHighlighted = false {
        didSet {
            if oldValue != isHighlighted { updatePulse() }
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isHidden = true
        alpha = 0.42
        layer.shadowOffset = .zero
        layer.shadowOpacity = 1
        layer.shadowRadius = 5
        updateColor()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
            (glow: WallpaperShortcutsGlow, _) in glow.updateColor()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updatePulse),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePulse()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let thickness: CGFloat = 3
        guard min(bounds.width, bounds.height) > 2 * thickness else {
            layer.shadowPath = nil
            return
        }
        let radius = min(bounds.width, bounds.height) / 2
        let rim = UIBezierPath(roundedRect: bounds, cornerRadius: radius)
        rim.append(UIBezierPath(roundedRect: bounds.insetBy(dx: thickness, dy: thickness),
                                 cornerRadius: radius - thickness).reversing())
        layer.shadowPath = rim.cgPath
    }

    private func updateColor() {
        layer.shadowColor = UIColor.systemGreen.resolvedColor(with: traitCollection).cgColor
    }

    @objc private func updatePulse() {
        isHidden = !isHighlighted
        guard isHighlighted, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAnimation(forKey: "discoveryGlow")
            return
        }
        guard layer.animation(forKey: "discoveryGlow") == nil else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.12
        animation.toValue = 0.95
        animation.duration = 1.25
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.autoreverses = true
        animation.repeatCount = .infinity
        layer.add(animation, forKey: "discoveryGlow")
    }
}

final class WallpaperShortcutsIndicator: UIImageView {
    private let badge = UIView()

    var showsBadge = false {
        didSet { badge.isHidden = !showsBadge }
    }

    override init(image: UIImage?) {
        super.init(image: image)
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        isAccessibilityElement = false

        badge.isHidden = true
        badge.backgroundColor = .systemRed
        badge.layer.cornerRadius = 4.5
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 9),
            badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
            badge.centerXAnchor.constraint(equalTo: trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: topAnchor, constant: 1)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(image:)") }
}
