import UIKit

/// Shows where to confirm the import in Shortcuts.
final class WallpaperShortcutInstallDemo: UIView {
    private let importSheet = UIView()
    private let importName = UILabel()
    private let preview = UIImageView(image: UIImage(systemName: "square.stack.3d.up.fill"))
    private let addButton = UILabel()
    private let addTap = UIView()

    var isPlaying = false {
        didSet {
            if isPlaying != oldValue { updateAnimations() }
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "wallpaper-shortcut-install-demo"
        accessibilityLabel = String(localized: "In Shortcuts, tap Add Shortcut.")

        backgroundColor = .tertiarySystemGroupedBackground
        clipsToBounds = true
        layer.cornerRadius = 28
        layer.cornerCurve = .continuous

        importSheet.backgroundColor = .secondarySystemGroupedBackground
        importSheet.layer.cornerRadius = 24
        importSheet.layer.cornerCurve = .continuous
        importSheet.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        importSheet.clipsToBounds = true
        addSubview(importSheet)

        importName.font = .systemFont(ofSize: 18, weight: .bold)
        importName.textAlignment = .center
        importName.numberOfLines = 2
        preview.contentMode = .center
        preview.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 25, weight: .medium)
        preview.tintColor = .white
        preview.layer.cornerRadius = 14
        preview.layer.cornerCurve = .continuous
        addButton.font = .systemFont(ofSize: 14, weight: .semibold)
        addButton.text = String(localized: "Add Shortcut")
        addButton.textAlignment = .center
        addButton.textColor = .white
        addButton.backgroundColor = .systemBlue
        addButton.layer.cornerRadius = 18
        addButton.clipsToBounds = true
        [importName, preview, addButton, addTap].forEach(importSheet.addSubview)

        // Match the translucent touch cue from Reader’s onboarding demos.
        addTap.backgroundColor = UIColor.white.withAlphaComponent(0.52)
        addTap.layer.cornerRadius = 16
        addTap.layer.borderWidth = 1
        addTap.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
        addTap.layer.shadowColor = UIColor.black.cgColor
        addTap.layer.shadowOpacity = 0.4
        addTap.layer.shadowRadius = 5
        addTap.layer.shadowOffset = .zero

        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                               object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func configure(shortcutName: String, color: UIColor) {
        importName.text = shortcutName
        preview.backgroundColor = color
        updateAnimations()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimations()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let importTop: CGFloat = 22
        let importHeight = bounds.height - importTop
        importSheet.frame = CGRect(x: 0, y: importTop, width: width, height: importHeight)
        importName.frame = CGRect(x: 16, y: 22, width: width - 32, height: 44)
        preview.frame = CGRect(x: (width - 116) / 2, y: 103, width: 116, height: 76)
        addButton.frame = CGRect(x: 16, y: importHeight - 52, width: width - 32, height: 36)
        addTap.frame = CGRect(x: width / 2 + 45, y: addButton.frame.midY - 16, width: 32, height: 32)
        updateAnimations()
    }

    @objc private func reduceMotionChanged() {
        updateAnimations()
    }

    private func updateAnimations() {
        addTap.layer.removeAllAnimations()
        addButton.layer.removeAllAnimations()
        addTap.alpha = 0
        guard isPlaying, window != nil, !bounds.isEmpty, !UIAccessibility.isReduceMotionEnabled else { return }

        let cycle: CFTimeInterval = 3.6
        let start = CACurrentMediaTime()
        func animate(_ view: UIView, _ keyPath: String, _ frames: [(Double, CGFloat)]) {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.duration = cycle
            animation.beginTime = view.layer.convertTime(start, from: nil)
            animation.repeatCount = .infinity
            animation.values = frames.map { $0.1 }
            animation.keyTimes = frames.map { NSNumber(value: $0.0 / cycle) }
            animation.timingFunctions = frames.dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            view.layer.add(animation, forKey: keyPath)
        }

        animate(addTap, "opacity", [(0, 0), (1.16, 0), (1.32, 1), (1.47, 1), (1.69, 0), (3.6, 0)])
        animate(addTap, "transform.scale", [(0, 1.6), (1.16, 1.6), (1.32, 1), (1.47, 1), (1.69, 0.7), (3.6, 0.7)])
        animate(addButton, "transform.scale", [(0, 1), (1.32, 1), (1.44, 0.96), (1.72, 1), (3.6, 1)])
    }
}
