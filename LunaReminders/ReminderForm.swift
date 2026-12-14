import UIKit

final class ReminderForm: UIView {
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private weak var fadingRows: UIView?
    weak var initialScrollTarget: UIView?

    init(header: UIView? = nil) {
        super.init(frame: .zero)
        backgroundColor = .systemGroupedBackground
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 10
        let rows = header.map { header in
            let rows = UIStackView(arrangedSubviews: [header, stack])
            rows.axis = .vertical
            rows.spacing = 10
            return rows
        } ?? stack
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(rows)
        let content = scroll.contentLayoutGuide
        let frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            rows.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            rows.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            rows.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            rows.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            rows.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -44)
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

    func insert(row: UIView, after previous: UIView) {
        guard let index = stack.arrangedSubviews.firstIndex(of: previous) else { return }
        stack.insertArrangedSubview(row, at: index + 1)
    }

    func replaceRows(animated: Bool, _ addRows: () -> Void) {
        fadingRows?.removeFromSuperview()
        layoutIfNeeded()
        let shouldFade = animated && window != nil && !UIAccessibility.isReduceMotionEnabled
        let visibleRows = stack.convert(stack.bounds, to: scroll).intersection(scroll.bounds)
        let outgoing = shouldFade && !visibleRows.isEmpty
            ? scroll.resizableSnapshotView(from: visibleRows, afterScreenUpdates: false, withCapInsets: .zero)
            : nil
        if let outgoing {
            outgoing.frame = scroll.convert(visibleRows, to: self)
            outgoing.isUserInteractionEnabled = false
            outgoing.accessibilityElementsHidden = true
            addSubview(outgoing)
            fadingRows = outgoing
        }
        UIView.performWithoutAnimation {
            stack.layer.removeAllAnimations()
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            addRows()
            layoutIfNeeded()
            stack.alpha = shouldFade ? 0 : 1
        }
        guard shouldFade else { return }
        UIView.animate(withDuration: 0.09, delay: 0, options: [.curveLinear, .allowUserInteraction]) {
            outgoing?.alpha = 0
            self.stack.alpha = 1
        } completion: { _ in
            outgoing?.removeFromSuperview()
        }
    }

    func scrollToTop() { scroll.setContentOffset(.zero, animated: false) }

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
        guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            UIView.performWithoutAnimation(updates)
            return
        }
        layoutIfNeeded()
        UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            updates()
            self.layoutIfNeeded()
        }
    }

    static func selectorPanel(_ rows: MenuButton...) -> UIStackView {
        panel(rows, spacing: 0, fill: .tertiarySystemFill)
    }

    static func panel(_ rows: [UIView], spacing: CGFloat = 8, fill: UIColor = .secondarySystemGroupedBackground) -> UIStackView {
        let panel = UIStackView(arrangedSubviews: rows)
        panel.axis = .vertical
        panel.spacing = spacing
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        panel.backgroundColor = fill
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

    final class MenuButton: UIButton {
        private let nameLabel = UILabel()
        private let valueLabel = UILabel()
        private let pickerFill: UIColor?

        var value: String? {
            get { valueLabel.text }
            set {
                valueLabel.text = newValue
                accessibilityValue = newValue
            }
        }

        init(_ title: String, id: String, symbol: String = "chevron.up.chevron.down", pickerFill: UIColor? = nil) {
            self.pickerFill = pickerFill
            super.init(frame: .zero)
            showsMenuAsPrimaryAction = true
            preferredMenuElementOrder = .fixed
            accessibilityLabel = title
            accessibilityIdentifier = id
            clipsToBounds = true

            let font = UIFont.preferredFont(forTextStyle: .body)
            nameLabel.text = title
            nameLabel.font = font
            nameLabel.adjustsFontForContentSizeCategory = true
            nameLabel.lineBreakMode = .byTruncatingTail

            valueLabel.font = font
            valueLabel.adjustsFontForContentSizeCategory = true
            valueLabel.textColor = .secondaryLabel
            valueLabel.lineBreakMode = .byTruncatingTail
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let chevrons = UIImageView(image: UIImage(systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)))
            chevrons.tintColor = .tertiaryLabel
            chevrons.setContentCompressionResistancePriority(.required, for: .horizontal)

            let picker = UIStackView(arrangedSubviews: [valueLabel, chevrons])
            picker.spacing = 6
            picker.alignment = .center
            if let pickerFill {
                picker.isLayoutMarginsRelativeArrangement = true
                picker.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
                picker.backgroundColor = pickerFill
                picker.layer.cornerRadius = 12
                picker.layer.cornerCurve = .continuous
            }

            for view in [nameLabel, picker] {
                view.isUserInteractionEnabled = false
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
                nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                picker.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 12),
                picker.trailingAnchor.constraint(equalTo: trailingAnchor),
                picker.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: MenuButton, _) in
                button.invalidateIntrinsicContentSize()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(_:id:symbol:)") }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: max(44, ceil(nameLabel.font.lineHeight) + (pickerFill == nil ? 8 : 16)))
        }

        override var isHighlighted: Bool {
            didSet { valueLabel.alpha = isHighlighted ? 0.6 : 1 }
        }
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
