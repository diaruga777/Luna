import UIKit

final class WallpaperShortcutInstallDemo: UITableViewHeaderFooterView {
    private let shareTap = UIView()
    private let addTap = UIView()

    init(shortcutName: String) {
        super.init(reuseIdentifier: nil)

        contentView.isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "wallpaper-shortcut-install-demo"
        accessibilityLabel = String(localized: "In the share sheet, choose Shortcuts, then tap Add Shortcut.")

        let shareSheet = Self.card([
            Self.header(shortcutName + ".shortcut", icon: UIImage(systemName: "doc")),
            Self.shareTarget(tap: shareTap)
        ])
        let importSheet = Self.card([
            Self.header(shortcutName, icon: Self.shortcutsIcon),
            Self.addShortcutButton(tap: addTap)
        ])
        let arrow = UIImageView(image: UIImage(systemName: "arrow.down",
                                               withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)))
        arrow.tintColor = .secondaryLabel
        arrow.contentMode = .scaleAspectFit

        let sequence = UIStackView(arrangedSubviews: [shareSheet, arrow, importSheet])
        sequence.axis = .vertical
        sequence.spacing = 8
        sequence.isLayoutMarginsRelativeArrangement = true
        sequence.directionalLayoutMargins = .init(top: 14, leading: 14, bottom: 14, trailing: 14)
        sequence.backgroundColor = UIColor.systemIndigo.withAlphaComponent(0.08)
        sequence.layer.cornerRadius = 24
        sequence.layer.cornerCurve = .continuous

        sequence.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sequence)
        NSLayoutConstraint.activate([
            sequence.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            sequence.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            sequence.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            sequence.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor),
            sequence.widthAnchor.constraint(lessThanOrEqualToConstant: 350)
        ])
        let fill = sequence.widthAnchor.constraint(equalTo: contentView.widthAnchor)
        fill.priority = .defaultHigh
        fill.isActive = true

        NotificationCenter.default.addObserver(self, selector: #selector(updateAnimation),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                               object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(shortcutName:)") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private static let shortcutsIcon = Bundle.main.url(forResource: "ShortcutsAppIcon", withExtension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }

    private static func card(_ rows: [UIView]) -> UIStackView {
        let card = UIStackView(arrangedSubviews: rows)
        card.axis = .vertical
        card.spacing = 8
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        return card
    }

    private static func header(_ title: String, icon: UIImage?) -> UIView {
        let text = label(title, style: .footnote)
        let row = UIStackView(arrangedSubviews: [iconView(icon), text])
        row.alignment = .center
        row.spacing = 8
        return row
    }

    private static func shareTarget(tap: UIView) -> UIView {
        let icon = iconView(shortcutsIcon, size: 38)
        icon.layer.cornerRadius = 9
        let target = UIStackView(arrangedSubviews: [icon, label(String(localized: "Shortcuts"), style: .footnote)])
        target.axis = .vertical
        target.alignment = .center
        target.spacing = 3
        addTapMarker(tap, to: target, color: .systemIndigo, trailingInset: 0)
        return UIStackView(arrangedSubviews: [target, UIView()])
    }

    private static func addShortcutButton(tap: UIView) -> UIView {
        let text = label(String(localized: "Add Shortcut"), style: .subheadline)
        text.textAlignment = .center
        text.textColor = .white
        let button = UIStackView(arrangedSubviews: [text])
        button.isLayoutMarginsRelativeArrangement = true
        button.directionalLayoutMargins = .init(top: 8, leading: 42, bottom: 8, trailing: 42)
        button.backgroundColor = .systemIndigo
        button.layer.cornerRadius = 16
        button.layer.cornerCurve = .continuous
        addTapMarker(tap, to: button, color: .white, trailingInset: 19)
        return button
    }

    private static func addTapMarker(_ tap: UIView, to target: UIView, color: UIColor, trailingInset: CGFloat) {
        let diameter: CGFloat = 22
        let dot = UIView()
        dot.backgroundColor = color
        dot.layer.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        tap.layer.cornerRadius = diameter / 2
        tap.layer.borderWidth = 2
        tap.layer.borderColor = dot.backgroundColor?.cgColor
        tap.translatesAutoresizingMaskIntoConstraints = false
        target.addSubview(dot)
        target.addSubview(tap)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalTo: dot.widthAnchor),
            dot.centerYAnchor.constraint(equalTo: target.centerYAnchor),
            dot.centerXAnchor.constraint(equalTo: target.trailingAnchor, constant: -trailingInset),
            tap.widthAnchor.constraint(equalToConstant: diameter),
            tap.heightAnchor.constraint(equalTo: tap.widthAnchor),
            tap.centerXAnchor.constraint(equalTo: dot.centerXAnchor),
            tap.centerYAnchor.constraint(equalTo: dot.centerYAnchor)
        ])
    }

    private static func iconView(_ image: UIImage?, size: CGFloat = 22) -> UIImageView {
        let icon = UIImageView(image: image)
        icon.tintColor = .systemIndigo
        icon.contentMode = .scaleAspectFit
        icon.layer.cornerRadius = 5
        icon.clipsToBounds = true
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: size),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor)
        ])
        return icon
    }

    private static func label(_ title: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    @objc private func updateAnimation() {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let cycle: CFTimeInterval = 3.6
        for (tap, start) in [(shareTap, 0.12), (addTap, 0.51)] {
            tap.layer.removeAnimation(forKey: "tap")
            tap.alpha = reduceMotion ? 1 : 0
            guard window != nil, !reduceMotion else { continue }

            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            opacity.duration = cycle
            opacity.values = [0, 0, 1, 0, 0]
            opacity.keyTimes = [0, NSNumber(value: start), NSNumber(value: start + 0.04),
                                NSNumber(value: start + 0.22), 1]

            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.duration = cycle
            scale.values = [0.4, 0.4, 1.5, 1.5]
            scale.keyTimes = [0, NSNumber(value: start), NSNumber(value: start + 0.22), 1]

            let pulse = CAAnimationGroup()
            pulse.animations = [opacity, scale]
            pulse.duration = cycle
            pulse.repeatCount = .infinity
            tap.layer.add(pulse, forKey: "tap")
        }
    }
}
