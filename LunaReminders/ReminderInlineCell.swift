import UIKit

final class ReminderInlineCell: UITableViewCell {
    init(editor: ReminderInlineEditor) {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        backgroundColor = RemindersStyle.surface
        accessibilityIdentifier = "inline-reminder-row"
        contentView.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            editor.topAnchor.constraint(equalTo: contentView.topAnchor),
            editor.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(editor:)") }
}

final class ReminderInlineEditor: UIView {
    let titleField = ReminderForm.field(placeholder: "", id: "inline-reminder-title")
    let tagField = UITextField()
    let detailsButton = UIButton(configuration: .glass())
    let timeButton = UIButton(configuration: .glass())
    let locationButton = UIButton(configuration: .glass())
    let tagsButton = UIButton(configuration: .glass())
    let flagButton = UIButton(configuration: .glass())
    let captureButton = UIButton(configuration: .glass())
    let completionButton = UIButton(type: .system)
    private let highlight = UIView()
    private let toolRow = UIStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        highlight.isUserInteractionEnabled = false
        highlight.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.08)
                : UIColor.black.withAlphaComponent(0.06)
        }
        highlight.layer.cornerRadius = 20
        highlight.layer.cornerCurve = .continuous
        highlight.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlight)

        completionButton.accessibilityIdentifier = "inline-reminder-completion"
        completionButton.tintColor = RemindersStyle.accent
        completionButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        completionButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        titleField.borderStyle = .none
        titleField.clearButtonMode = .never
        titleField.accessibilityLabel = String(localized: "Reminder title")
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tagField.font = .preferredFont(forTextStyle: .body)
        tagField.adjustsFontForContentSizeCategory = true
        tagField.placeholder = String(localized: "New tag")
        tagField.borderStyle = .roundedRect
        tagField.accessibilityLabel = String(localized: "New tag")
        tagField.accessibilityIdentifier = "inline-reminder-new-tag"
        tagField.isAccessibilityElement = true
        tagField.returnKeyType = .done
        let tagHeight = tagField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        tagHeight.priority = .defaultHigh
        tagHeight.isActive = true
        setTagEntryVisible(false)

        configure(detailsButton, symbol: "info.circle", label: String(localized: "Reminder Details"), id: "details")
        detailsButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        configure(timeButton, symbol: "calendar", label: String(localized: "Time Alert"), id: "time")
        configure(locationButton, symbol: "location", label: String(localized: "Location Alert"), id: "location")
        configure(tagsButton, symbol: "number", label: String(localized: "Tags"), id: "tags")
        configure(flagButton, symbol: "flag", label: String(localized: "Flag"), id: "flag")
        configure(captureButton, symbol: "text.viewfinder", label: String(localized: "Import Text"), id: "capture")
        for button in [timeButton, locationButton, tagsButton, captureButton] {
            button.showsMenuAsPrimaryAction = true
        }

        let titleRow = UIStackView(arrangedSubviews: [titleField, detailsButton])
        titleRow.alignment = .center
        let tools = UIStackView(arrangedSubviews: [timeButton, locationButton, tagsButton, flagButton, captureButton])
        tools.spacing = 5
        toolRow.addArrangedSubview(tools)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        toolRow.addArrangedSubview(spacer)

        let content = UIStackView(arrangedSubviews: [titleRow, tagField, toolRow])
        content.axis = .vertical
        content.spacing = 4
        content.translatesAutoresizingMaskIntoConstraints = false
        completionButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(completionButton)
        addSubview(content)
        NSLayoutConstraint.activate([
            highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            highlight.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            highlight.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            completionButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            completionButton.centerYAnchor.constraint(equalTo: titleRow.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: completionButton.trailingAnchor, constant: 9),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func setCompleted(_ completed: Bool) {
        completionButton.setImage(ReminderCell.markerImage(completed), for: .normal)
        completionButton.accessibilityLabel = completed ? String(localized: "Mark Incomplete") : String(localized: "Mark Complete")
    }

    func setTitleVisible(_ visible: Bool) {
        titleField.alpha = visible ? 1 : 0
        completionButton.alpha = titleField.alpha
    }

    func setControlsVisible(_ visible: Bool) {
        let alpha: CGFloat = visible ? 1 : 0
        highlight.alpha = alpha
        detailsButton.alpha = alpha
        toolRow.alpha = alpha
        tagField.alpha = alpha
    }

    func setTagEntryVisible(_ visible: Bool) {
        tagField.isHidden = !visible
        if !visible { tagField.text = nil }
        var controls: [UIView] = [completionButton, titleField, detailsButton]
        if visible { controls.append(tagField) }
        accessibilityElements = controls + [timeButton, locationButton, tagsButton, flagButton, captureButton]
    }

    func updateTools(for edit: InlineReminderEdit) {
        // Expand one value, keeping all five actions reachable on narrow screens.
        let location = edit.location
        let due = edit.due
        let tags = edit.tags
        let dateTitle = due.map { $0.date.formatted(.dateTime.month(.abbreviated).day()) }
        style(timeButton, symbol: "calendar", value: due?.label,
              title: location == nil ? dateTitle : nil)
        style(locationButton, symbol: location == nil ? "location" : "location.fill",
              value: location?.label, title: location?.place.address)
        style(tagsButton, symbol: "number", value: tags.isEmpty ? nil : tags.joined(separator: ", "),
              title: location == nil && due == nil ? tags.first : nil)
        style(flagButton, symbol: edit.isFlagged ? "flag.fill" : "flag",
              value: edit.isFlagged ? String(localized: "Flagged") : nil, tint: .systemOrange)
        flagButton.accessibilityLabel = edit.isFlagged ? String(localized: "Unflag") : String(localized: "Flag")
    }

    private func style(_ button: UIButton, symbol: String, value: String?, title: String? = nil,
                       tint: UIColor = RemindersStyle.accent) {
        let active = value != nil
        var config: UIButton.Configuration = active ? .prominentGlass() : .glass()
        config.baseForegroundColor = active ? nil : .label
        config.baseBackgroundColor = active ? tint : nil
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18)
        config.title = title
        config.titleLineBreakMode = .byTruncatingTail
        config.imagePadding = 4
        config.contentInsets = title == nil ? .zero : .init(top: 0, leading: 9, bottom: 0, trailing: 9)
        config.cornerStyle = .capsule
        button.configuration = config
        button.accessibilityValue = value
        if active { button.accessibilityTraits.insert(.selected) }
        else { button.accessibilityTraits.remove(.selected) }
    }

    private func configure(_ button: UIButton, symbol: String, label: String, id: String) {
        button.configuration?.image = UIImage(systemName: symbol)
        button.configuration?.cornerStyle = .capsule
        button.configuration?.baseForegroundColor = .label
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20)
        button.configuration?.contentInsets = .zero
        button.accessibilityLabel = label
        button.accessibilityIdentifier = "inline-reminder-" + id
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }
}
