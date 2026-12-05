import UIKit

@MainActor
enum WallpaperShortcutsDiscovery {
    private static let key = "wallpaper-shortcuts-seen"
    static let didUpdate = Notification.Name("WallpaperShortcutsDiscoveryDidUpdate")

    static var hasSeen: Bool { UserDefaults.standard.bool(forKey: key) }

    static func markSeen() {
        if !hasSeen { UserDefaults.standard.set(true, forKey: key) }
        NotificationCenter.default.post(name: didUpdate, object: nil)
    }

    static func reset() {
        guard hasSeen else { return }
        UserDefaults.standard.removeObject(forKey: key)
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
        layer.cornerCurve = .continuous
        layer.borderWidth = 1.5
        layer.shadowOffset = .zero
        layer.shadowOpacity = 0.9
        layer.shadowRadius = 9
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
        layer.cornerRadius = bounds.height / 2
        let rim = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius)
        rim.append(UIBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2),
                                 cornerRadius: max(0, layer.cornerRadius - 2)).reversing())
        layer.shadowPath = rim.cgPath
    }

    private func updateColor() {
        let color = UIColor.systemRed.resolvedColor(with: traitCollection)
        layer.borderColor = color.cgColor
        layer.shadowColor = color.cgColor
    }

    @objc private func updatePulse() {
        isHidden = !isHighlighted
        guard isHighlighted, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAnimation(forKey: "discoveryGlow")
            return
        }
        guard layer.animation(forKey: "discoveryGlow") == nil else { return }
        layer.add(Self.pulse(keyPath: "opacity", values: [0.28, 0.95, 0.28, 0.28]), forKey: "discoveryGlow")
    }

    static func pulse(keyPath: String, values: [Double]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = [0, 0.18, 0.36, 1]
        animation.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut), .init(name: .linear)]
        animation.duration = 2
        animation.repeatCount = .infinity
        return animation
    }
}

final class WallpaperShortcutsIndicator: UIImageView {
    private let badge = UIView()
    private let glow = WallpaperShortcutsGlow()

    var showsBadge = false {
        didSet { updateBadge() }
    }

    override init(image: UIImage?) {
        super.init(image: image)
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        isAccessibilityElement = false

        glow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glow)
        badge.isHidden = true
        badge.backgroundColor = .systemRed
        badge.layer.cornerRadius = 4.5
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            glow.widthAnchor.constraint(equalTo: widthAnchor, constant: 8),
            glow.heightAnchor.constraint(equalTo: heightAnchor, constant: 8),
            glow.centerXAnchor.constraint(equalTo: centerXAnchor),
            glow.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 9),
            badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
            badge.centerXAnchor.constraint(equalTo: trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: topAnchor, constant: 1)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(updateBadge),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(image:)") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBadge()
    }

    @objc private func updateBadge() {
        badge.isHidden = !showsBadge
        glow.isHighlighted = showsBadge
        guard showsBadge, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAnimation(forKey: "discoveryPulse")
            return
        }
        guard layer.animation(forKey: "discoveryPulse") == nil else { return }
        layer.add(WallpaperShortcutsGlow.pulse(keyPath: "transform.scale", values: [1, 1.10, 1, 1]),
                  forKey: "discoveryPulse")
    }
}
