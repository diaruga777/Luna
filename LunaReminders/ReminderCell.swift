import UIKit

final class ReminderCell: UITableViewCell {
    private let marker = UIButton(type: .system)
    private let heading = UILabel()
    private let subtitle = UILabel()
    private let flag = UIImageView(image: UIImage(systemName: "flag.fill"))
    private var complete: (() -> Void)?
    private var edit: (() -> Void)?
    private lazy var textTap = UITapGestureRecognizer(target: self, action: #selector(editTappedReminder))

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = RemindersStyle.surface
        accessibilityIdentifier = "reminder-row"
        marker.accessibilityIdentifier = "complete-reminder"
        marker.addAction(UIAction { [weak self] _ in self?.complete?() }, for: .touchUpInside)
        marker.widthAnchor.constraint(equalToConstant: 44).isActive = true
        marker.heightAnchor.constraint(equalToConstant: 44).isActive = true
        flag.tintColor = RemindersStyle.accent
        flag.contentMode = .center
        flag.widthAnchor.constraint(equalToConstant: 20).isActive = true

        heading.font = .preferredFont(forTextStyle: .body)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        subtitle.font = .preferredFont(forTextStyle: .footnote)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 2
        textTap.delegate = self
        contentView.addGestureRecognizer(textTap)
        let labels = UIStackView(arrangedSubviews: [heading, subtitle])
        labels.axis = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        let row = UIStackView(arrangedSubviews: [marker, labels, flag])
        row.alignment = .center
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func configure(title: String, details: [String], completed: Bool, canComplete: Bool,
                   flagged: Bool, edit: (() -> Void)?, complete: @escaping () -> Void) {
        self.complete = complete
        self.edit = edit
        heading.text = title
        subtitle.text = details.joined(separator: " · ")
        subtitle.isHidden = details.isEmpty
        flag.isHidden = !flagged
        marker.isEnabled = canComplete
        setCompleted(completed, animated: false)
    }

    @objc private func editTappedReminder() { edit?() }

    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === textTap else { return true }
        guard edit != nil, !(touch.view is UIControl) else { return false }
        let point = touch.location(in: self)
        return contains(point, in: heading) || contains(point, in: subtitle)
    }

    func containsReminderContent(at point: CGPoint) -> Bool {
        [marker as UIView, heading, subtitle, flag].contains { contains(point, in: $0) }
    }

    private func contains(_ point: CGPoint, in view: UIView) -> Bool {
        !view.isHidden && view.bounds.insetBy(dx: -4, dy: -4).contains(view.convert(point, from: self))
    }

    static func markerImage(_ completed: Bool) -> UIImage? {
        UIImage(systemName: ReminderCompletionPresentation.symbol(completed),
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .regular))
    }

    func setCompleted(_ completed: Bool, animated: Bool) {
        let name = completed ? String(localized: "Mark Incomplete") : String(localized: "Mark Complete")
        let title = heading.text ?? ""
        marker.accessibilityLabel = String(localized: "\(name), \(title)")
        let image = Self.markerImage(completed)
        let updates = {
            self.marker.setImage(image, for: .normal)
            self.heading.textColor = completed ? .secondaryLabel : .label
        }
        if animated {
            UIView.transition(with: contentView, duration: ReminderCompletionPresentation.animationDuration,
                              options: [.transitionCrossDissolve, .allowUserInteraction], animations: updates)
        } else {
            updates()
        }
    }
}
