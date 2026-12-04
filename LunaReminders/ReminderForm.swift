import UIKit

final class ReminderForm: UIView {
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    weak var initialScrollTarget: UIView?

    init() {
        super.init(frame: .zero)
        backgroundColor = RemindersStyle.paper
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let content = scroll.contentLayoutGuide
        let frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -44)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func add(_ title: String, _ rows: UIView...) {
        let label = Self.label(title)
        label.accessibilityTraits.insert(.header)
        if let field = rows.first as? UITextField { field.accessibilityLabel = title }
        add(row: label)
        rows.forEach { add(row: $0) }
        if let last = rows.last { stack.setCustomSpacing(20, after: last) }
    }

    func add(row: UIView) { stack.addArrangedSubview(row) }

    func applyInitialScrollPosition() {
        guard let row = initialScrollTarget else { return }
        scroll.layoutIfNeeded()
        stack.layoutIfNeeded()
        let y = row.convert(row.bounds, to: scroll).minY - 10
        let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
        let offset = CGPoint(x: 0, y: min(maximum, max(0, y)))
        if scroll.contentOffset != offset {
            scroll.setContentOffset(offset, animated: false)
        }
    }

    func updateLayout(animated: Bool, _ updates: @escaping () -> Void) {
        layoutIfNeeded()
        let changes = {
            updates()
            self.layoutIfNeeded()
        }
        if animated && window != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        } else {
            UIView.performWithoutAnimation(changes)
        }
    }

    static func panel(_ rows: [UIView], spacing: CGFloat = 8) -> UIStackView {
        let panel = UIStackView(arrangedSubviews: rows)
        panel.axis = .vertical
        panel.spacing = spacing
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        panel.backgroundColor = RemindersStyle.surface
        panel.layer.cornerRadius = 16
        panel.layer.cornerCurve = .continuous
        return panel
    }

    static func label(_ title: String) -> UILabel {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    static func field(placeholder: String, id: String, inset: Bool = false) -> UITextField {
        let field = inset ? InsetField() : UITextField()
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.placeholder = placeholder
        if inset {
            field.backgroundColor = .tertiarySystemFill
            field.layer.cornerRadius = 8
            field.layer.cornerCurve = .continuous
        } else {
            field.borderStyle = .roundedRect
        }
        field.clearButtonMode = .whileEditing
        field.accessibilityIdentifier = id
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return field
    }

    private final class InsetField: UITextField {
        override func textRect(forBounds bounds: CGRect) -> CGRect {
            super.textRect(forBounds: bounds).insetBy(dx: 10, dy: 0)
        }

        override func editingRect(forBounds bounds: CGRect) -> CGRect {
            super.editingRect(forBounds: bounds).insetBy(dx: 10, dy: 0)
        }

        override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
            super.placeholderRect(forBounds: bounds).insetBy(dx: 10, dy: 0)
        }
    }

    static func menuButton(id: String) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = UIImage(systemName: "chevron.up.chevron.down")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 12
        configuration.cornerStyle = .medium
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = id
        let minimumHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimumHeight.priority = .defaultHigh
        minimumHeight.isActive = true
        return button
    }

    static func toggle(_ title: String, control: UISwitch, id: String) -> UIStackView {
        control.accessibilityLabel = title
        control.accessibilityIdentifier = id
        control.onTintColor = RemindersStyle.accent
        let label = Self.label(title)
        label.isAccessibilityElement = false
        let row = UIStackView(arrangedSubviews: [label, control])
        row.alignment = .center
        row.spacing = 12
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return row
    }
}

extension UIViewController {
    func presentReminderError(_ error: Error) {
        let alert = UIAlertController(title: String(localized: "Something went wrong"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }
}
