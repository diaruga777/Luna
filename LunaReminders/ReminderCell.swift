import UIKit

final class ReminderCell: UITableViewCell {
    private let marker = UIButton(type: .system)
    private let heading = UILabel()
    private let subtitle = UILabel()
    private let locationLabel = UILabel()
    private let locationBadge = UIView()
    private let flag = UIImageView(image: UIImage(systemName: "flag.fill"))
    private let row = UIStackView()
    private lazy var rowBottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
    private var editorBottom: NSLayoutConstraint?
    private(set) var inlineEditor: ReminderInlineEditor?
    private var complete: (() -> Void)?
    private var edit: (() -> Void)?
    private lazy var rowTap = UITapGestureRecognizer(target: self, action: #selector(editTappedReminder))

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .systemBackground
        accessibilityIdentifier = "reminder-row"
        contentView.clipsToBounds = true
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
        subtitle.numberOfLines = 0

        let pin = UIImageView(image: UIImage(systemName: "mappin.circle.fill"))
        pin.tintColor = .systemRed
        pin.setContentCompressionResistancePriority(.required, for: .horizontal)
        locationLabel.font = .preferredFont(forTextStyle: .subheadline)
        locationLabel.adjustsFontForContentSizeCategory = true
        locationLabel.numberOfLines = 0
        locationBadge.backgroundColor = .tertiarySystemFill
        locationBadge.layer.cornerRadius = 10
        let badgeContent = UIStackView(arrangedSubviews: [pin, locationLabel])
        badgeContent.alignment = .center
        badgeContent.spacing = 5
        badgeContent.translatesAutoresizingMaskIntoConstraints = false
        locationBadge.addSubview(badgeContent)
        NSLayoutConstraint.activate([
            badgeContent.topAnchor.constraint(equalTo: locationBadge.topAnchor, constant: 4),
            badgeContent.bottomAnchor.constraint(equalTo: locationBadge.bottomAnchor, constant: -4),
            badgeContent.leadingAnchor.constraint(equalTo: locationBadge.leadingAnchor, constant: 6),
            badgeContent.trailingAnchor.constraint(equalTo: locationBadge.trailingAnchor, constant: -9)
        ])
        rowTap.delegate = self
        addGestureRecognizer(rowTap)
        let labels = UIStackView(arrangedSubviews: [heading, locationBadge, subtitle])
        labels.axis = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        [marker, labels, flag].forEach(row.addArrangedSubview)
        row.alignment = .center
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            rowBottom
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(style:reuseIdentifier:)") }

    func configure(title: String, location: ReminderLocation?, details: [String], completed: Bool, canComplete: Bool,
                   flagged: Bool, edit: (() -> Void)?, complete: @escaping () -> Void) {
        self.complete = complete
        self.edit = edit
        heading.text = title
        locationBadge.isHidden = location == nil
        locationLabel.text = location?.label
        subtitle.text = details.joined(separator: " · ")
        subtitle.isHidden = details.isEmpty
        flag.isHidden = !flagged
        marker.isEnabled = canComplete
        setCompleted(completed, animated: false)
    }

    @objc private func editTappedReminder() { edit?() }

    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === rowTap else { return true }
        guard edit != nil, inlineEditor == nil else { return false }
        return !marker.bounds.contains(touch.location(in: marker))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setInlineEditor(nil, animated: false)
    }

    func setInlineEditor(_ editor: ReminderInlineEditor?, animated: Bool) {
        guard inlineEditor !== editor else { return }
        let previous = inlineEditor?.superview === contentView ? inlineEditor : nil
        if animated {
            previous?.isUserInteractionEnabled = false
            previous?.accessibilityElementsHidden = true
        }
        editorBottom?.isActive = false
        editorBottom = nil
        inlineEditor = editor
        rowBottom.isActive = editor == nil
        row.accessibilityElementsHidden = editor != nil
        row.isUserInteractionEnabled = editor == nil
        row.alpha = editor == nil ? 1 : 0
        previous?.setTitleVisible(false)
        accessibilityIdentifier = editor == nil ? "reminder-row" : "inline-reminder-row"

        if let editor {
            editor.setTitleVisible(true)
            editor.setControlsVisible(false)
            contentView.addSubview(editor)
            let bottom = editor.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            editorBottom = bottom
            NSLayoutConstraint.activate([
                editor.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                editor.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                editor.topAnchor.constraint(equalTo: contentView.topAnchor),
                bottom
            ])
        }

        let fade = {
            editor?.setControlsVisible(true)
            previous?.setControlsVisible(false)
        }
        let removePrevious = {
            if previous?.superview === self.contentView, previous !== self.inlineEditor {
                previous?.removeFromSuperview()
            }
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: fade, completion: { _ in removePrevious() })
        } else {
            fade()
            removePrevious()
        }
    }

    static func configureMarker(_ button: UIButton, completed: Bool) {
        let configuration = UIImage.SymbolConfiguration(pointSize: 23, weight: .medium)
        let image = UIImage(systemName: ReminderCompletionPresentation.symbol(completed), withConfiguration: configuration)
        button.tintColor = ReminderCompletionPresentation.markerColor(completed)
        button.setImage(image, for: .normal)
    }

    func setCompleted(_ completed: Bool, animated: Bool) {
        let name = completed ? String(localized: "Mark Incomplete") : String(localized: "Mark Complete")
        let title = heading.text ?? ""
        marker.accessibilityLabel = String(localized: "\(name), \(title)")
        let updates = {
            Self.configureMarker(self.marker, completed: completed)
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
