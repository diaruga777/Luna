import UIKit

/// A self-contained rehearsal of the share sheet and Shortcuts import.
final class WallpaperShortcutInstallDemo: UIView {
    private static let cycle: CFTimeInterval = 7.2
    private static let appStride: CGFloat = 66
    private static let shortcutsIndex = 6

    private let backdrop = UIView()
    private let backdropFile = UIImageView(image: UIImage(systemName: "doc"))
    private let backdropName = UILabel()
    private let backdropShare = UIImageView(image: UIImage(systemName: "square.and.arrow.up"))
    private let shareSheet = UIView()
    private let grabber = UIView()
    private let fileIcon = UIImageView(image: UIImage(systemName: "doc"))
    private let fileName = UILabel()
    private let divider = UIView()
    private let appRow = UIView()
    private let appStrip = UIView()
    private let shortcutsHighlight = UIView()
    private let swipe = UIView()
    private let shortcutsTap = UIView()
    private let actions = UIStackView(arrangedSubviews: [
        WallpaperShortcutInstallDemo.app(String(localized: "Copy"), symbol: "document.on.document", color: .systemGray),
        WallpaperShortcutInstallDemo.app(String(localized: "Save to Files"), symbol: "folder", color: .systemGray)
    ])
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
        accessibilityLabel = String(localized: "Swipe across the apps in the share sheet to Shortcuts, then tap Add Shortcut.")

        backgroundColor = .tertiarySystemGroupedBackground
        clipsToBounds = true
        layer.cornerRadius = 28
        layer.cornerCurve = .continuous

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
        backdropFile.tintColor = .secondaryLabel
        backdropFile.contentMode = .center
        backdropShare.tintColor = .secondaryLabel
        backdropShare.contentMode = .center
        backdropName.font = .systemFont(ofSize: 12, weight: .semibold)
        backdropName.textColor = .secondaryLabel
        backdropName.numberOfLines = 2
        [backdropFile, backdropName, backdropShare, backdrop].forEach(addSubview)

        for sheet in [shareSheet, importSheet] {
            sheet.backgroundColor = .secondarySystemGroupedBackground
            sheet.layer.cornerRadius = 24
            sheet.layer.cornerCurve = .continuous
            sheet.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            sheet.clipsToBounds = true
            addSubview(sheet)
        }

        grabber.backgroundColor = .tertiaryLabel
        grabber.layer.cornerRadius = 2
        fileIcon.tintColor = .secondaryLabel
        fileIcon.contentMode = .center
        fileIcon.backgroundColor = .tertiarySystemGroupedBackground
        fileIcon.layer.cornerRadius = 9
        fileName.font = .systemFont(ofSize: 12, weight: .medium)
        fileName.numberOfLines = 2
        divider.backgroundColor = .separator
        appRow.clipsToBounds = true
        appRow.addSubview(appStrip)
        actions.spacing = 4
        for view in [grabber, fileIcon, fileName, divider, appRow, actions, swipe, shortcutsTap] {
            shareSheet.addSubview(view)
        }

        let apps = [
            Self.app("AirDrop", symbol: "airplayaudio", color: .systemBlue),
            Self.app(String(localized: "Messages"), symbol: "message.fill", color: .systemGreen),
            Self.app(String(localized: "Mail"), symbol: "envelope.fill", color: .systemBlue),
            Self.app(String(localized: "Notes"), symbol: "note.text", color: .systemOrange),
            Self.app(String(localized: "Books"), symbol: "book.fill", color: .systemOrange),
            Self.app(String(localized: "Reminders"), symbol: "list.bullet", color: .systemIndigo),
            Self.app(String(localized: "Shortcuts"), symbol: "square.stack.fill", color: .systemIndigo,
                     image: UIImage(named: "ShortcutsAppIcon.png")),
            Self.app(String(localized: "More"), symbol: "ellipsis", color: .systemGray)
        ]
        for (index, app) in apps.enumerated() {
            app.frame = CGRect(x: CGFloat(index) * Self.appStride, y: 0, width: Self.appStride, height: 64)
            appStrip.addSubview(app)
        }
        shortcutsHighlight.layer.cornerRadius = 13
        shortcutsHighlight.layer.borderWidth = 2
        shortcutsHighlight.layer.borderColor = UIColor.systemBlue.cgColor
        appStrip.addSubview(shortcutsHighlight)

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
        for pointer in [swipe, shortcutsTap, addTap] {
            pointer.backgroundColor = UIColor.white.withAlphaComponent(0.52)
            pointer.layer.cornerRadius = 16
            pointer.layer.borderWidth = 1
            pointer.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
            pointer.layer.shadowColor = UIColor.black.cgColor
            pointer.layer.shadowOpacity = 0.4
            pointer.layer.shadowRadius = 5
            pointer.layer.shadowOffset = .zero
        }

        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                               object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func configure(shortcutName: String, color: UIColor) {
        backdropName.text = shortcutName
        fileName.text = shortcutName + ".shortcut"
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
        let reducedMotion = UIAccessibility.isReduceMotionEnabled
        backdrop.frame = bounds
        backdropFile.frame = CGRect(x: 12, y: 12, width: 32, height: 32)
        backdropName.frame = CGRect(x: 48, y: 10, width: max(0, width - 96), height: 36)
        backdropShare.frame = CGRect(x: width - 44, y: 12, width: 32, height: 32)

        let shareTop: CGFloat = reducedMotion ? 0 : 64
        shareSheet.frame = CGRect(x: 0, y: shareTop, width: width, height: reducedMotion ? 136 : bounds.height - shareTop)
        grabber.frame = CGRect(x: (width - 32) / 2, y: 7, width: 32, height: 4)
        fileIcon.frame = CGRect(x: 16, y: 20, width: 36, height: 36)
        fileName.frame = CGRect(x: 62, y: 18, width: width - 78, height: 40)
        divider.frame = CGRect(x: 16, y: 63, width: width - 32, height: 0.5)
        appRow.frame = CGRect(x: 0, y: 68, width: width, height: 68)
        appStrip.bounds.size = CGSize(width: Self.appStride * CGFloat(Self.shortcutsIndex + 2), height: 68)
        actions.frame = CGRect(x: 13, y: 153, width: 132, height: 64)

        let target = 12 + (CGFloat(Self.shortcutsIndex) + 0.5) * Self.appStride
        shortcutsHighlight.frame = CGRect(x: target - 12 - 24, y: 0, width: 48, height: 48)
        swipe.center = CGPoint(x: width - 38, y: 108)
        swipe.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        shortcutsTap.frame = CGRect(x: target - scrollDistance - 16, y: 77, width: 32, height: 32)

        let importTop: CGFloat = reducedMotion ? 144 : 22
        let importHeight = bounds.height - importTop
        importSheet.frame = CGRect(x: 0, y: importTop, width: width, height: importHeight)
        importName.frame = CGRect(x: 16, y: reducedMotion ? 4 : 22, width: width - 32, height: 44)
        let previewWidth: CGFloat = reducedMotion ? 68 : 116
        preview.frame = CGRect(x: (width - previewWidth) / 2, y: reducedMotion ? 49 : 103,
                               width: previewWidth, height: reducedMotion ? 46 : 76)
        addButton.frame = CGRect(x: 16, y: importHeight - 52, width: width - 32, height: 36)
        addTap.frame = CGRect(x: width / 2 + 45, y: addButton.frame.midY - 16, width: 32, height: 32)
        actions.isHidden = reducedMotion
        updateAnimations()
    }

    private var scrollDistance: CGFloat {
        // Settle with Shortcuts and More visible together, regardless of the panel width.
        max(0, 24 + Self.appStride * CGFloat(Self.shortcutsIndex + 2) - bounds.width)
    }

    @objc private func reduceMotionChanged() {
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func updateAnimations() {
        let animatedViews = [backdrop, shareSheet, appStrip, swipe, shortcutsHighlight, shortcutsTap, importSheet, addButton, addTap]
        for view in animatedViews { view.layer.removeAllAnimations() }
        let reducedMotion = UIAccessibility.isReduceMotionEnabled
        backdrop.alpha = 0
        shareSheet.alpha = 1
        importSheet.alpha = reducedMotion ? 1 : 0
        shortcutsHighlight.alpha = 1
        swipe.alpha = 0
        shortcutsTap.alpha = 0
        addTap.alpha = 0
        let shouldAnimate = isPlaying && window != nil && !bounds.isEmpty && !reducedMotion
        // The parked frame shows the action even before the loop starts.
        appStrip.center = CGPoint(x: 12 + appStrip.bounds.midX - (shouldAnimate ? 0 : scrollDistance),
                                  y: appStrip.bounds.midY)
        guard shouldAnimate else { return }

        let start = CACurrentMediaTime()
        func animate(_ view: UIView, _ keyPath: String, _ frames: [(Double, CGFloat)]) {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.duration = Self.cycle
            animation.beginTime = view.layer.convertTime(start, from: nil)
            animation.repeatCount = .infinity
            animation.values = frames.map { $0.1 }
            animation.keyTimes = frames.map { NSNumber(value: $0.0 / Self.cycle) }
            animation.timingFunctions = frames.dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            view.layer.add(animation, forKey: keyPath)
        }

        let shareHeight = shareSheet.bounds.height
        let importHeight = importSheet.bounds.height
        animate(backdrop, "opacity", [(0, 0), (0.25, 0), (0.8, 1), (6.55, 1), (6.93, 0), (7.2, 0)])
        animate(shareSheet, "transform.translation.y", [
            (0, shareHeight), (0.25, shareHeight), (0.8, 0), (3.55, 0), (3.93, shareHeight), (7.2, shareHeight)
        ])
        animate(appStrip, "transform.translation.x", [(0, 0), (1.35, 0), (2.08, -scrollDistance), (7.2, -scrollDistance)])
        animate(swipe, "transform.translation.x", [(0, 0), (1.35, 0), (2.08, -min(scrollDistance, max(0, bounds.width - 76))),
                                                   (7.2, -min(scrollDistance, max(0, bounds.width - 76)))])
        animate(swipe, "opacity", [(0, 0), (1.18, 0), (1.35, 1), (2.08, 1), (2.25, 0), (7.2, 0)])
        animate(shortcutsHighlight, "opacity", [(0, 0), (2.08, 0), (2.32, 1), (3.55, 1), (3.93, 0), (7.2, 0)])
        animate(shortcutsTap, "opacity", [(0, 0), (2.77, 0), (2.93, 1), (3.08, 1), (3.3, 0), (7.2, 0)])
        animate(shortcutsTap, "transform.scale", [(0, 1.6), (2.77, 1.6), (2.93, 1), (3.08, 1), (3.3, 0.7), (7.2, 0.7)])
        animate(importSheet, "opacity", [(0, 0), (3.36, 0), (3.37, 1), (6.93, 1), (6.94, 0), (7.2, 0)])
        animate(importSheet, "transform.translation.y", [
            (0, importHeight), (3.37, importHeight), (3.92, 0), (6.55, 0), (6.93, importHeight), (7.2, importHeight)
        ])
        animate(addTap, "opacity", [(0, 0), (5.48, 0), (5.64, 1), (5.79, 1), (6.01, 0), (7.2, 0)])
        animate(addTap, "transform.scale", [(0, 1.6), (5.48, 1.6), (5.64, 1), (5.79, 1), (6.01, 0.7), (7.2, 0.7)])
        animate(addButton, "transform.scale", [(0, 1), (5.64, 1), (5.76, 0.96), (6.04, 1), (7.2, 1)])
    }

    private static func app(_ name: String, symbol: String, color: UIColor, image: UIImage? = nil) -> UIView {
        let icon = UIView()
        icon.backgroundColor = color
        icon.layer.cornerRadius = 10
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        let artwork = UIImageView(image: image ?? UIImage(systemName: symbol))
        artwork.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        artwork.contentMode = image == nil ? .center : .scaleAspectFit
        artwork.tintColor = .white
        icon.addSubview(artwork)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor)
        ])

        let label = UILabel()
        label.text = name
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 1, bottom: 0, trailing: 1)
        return stack
    }
}
