import UIKit

@MainActor
enum WallpaperShortcutsDiscovery {
    private static let key = "wallpaper-shortcuts-seen"
    static let didSee = Notification.Name("WallpaperShortcutsDidBecomeSeen")

    static var hasSeen: Bool { UserDefaults.standard.bool(forKey: key) }

    static func markSeen() {
        guard !hasSeen else { return }
        UserDefaults.standard.set(true, forKey: key)
        NotificationCenter.default.post(name: didSee, object: nil)
    }
}

final class WallpaperShortcutsIndicator: UIImageView {
    private let badge = UIView()
    private let pulseKey = "wallpaper-shortcuts-pulse"

    var showsBadge = false {
        didSet { updateBadge() }
    }

    override init(image: UIImage?) {
        super.init(image: image)
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        isAccessibilityElement = false

        badge.isHidden = true
        badge.backgroundColor = .systemRed
        badge.layer.cornerRadius = 4
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 8),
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
        guard showsBadge, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAnimation(forKey: pulseKey)
            return
        }
        guard layer.animation(forKey: pulseKey) == nil else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1, 1.14, 1, 1]
        pulse.keyTimes = [0, 0.15, 0.30, 1]
        pulse.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut), .init(name: .linear)]
        pulse.duration = 2.4
        pulse.repeatCount = .infinity
        layer.add(pulse, forKey: pulseKey)
    }
}
