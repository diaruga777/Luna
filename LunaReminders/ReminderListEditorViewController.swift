import EventKit
import UIKit

final class ReminderListEditorViewController: UIViewController, UIColorPickerViewControllerDelegate {
    private let id: String?
    private let didSave: (String) -> Void
    private var profile: ReminderListProfile
    private let kindButton = ReminderForm.MenuButton(String(localized: "List Type"), id: "list-type")
    private let emojiField = ReminderForm.field(placeholder: String(localized: "Optional"), id: "list-emoji", inset: true)
    static let symbols: [(String, String)] = [
        (ReminderListProfile.defaultSymbol, String(localized: "Checklist")),
        ("cart", String(localized: "Shopping")), ("airplane", String(localized: "Travel")),
        ("gift", String(localized: "Gifts")), ("house", String(localized: "Home")),
        ("briefcase", String(localized: "Work")), ("book", String(localized: "Reading")),
        ("graduationcap", String(localized: "School")), ("stethoscope", String(localized: "Health")),
        ("heart", String(localized: "Favorites")), ("carrot.fill", String(localized: "Groceries")),
        ("fork.knife", String(localized: "Meals")), ("cup.and.saucer.fill", String(localized: "Coffee")),
        ("birthday.cake.fill", String(localized: "Birthdays")), ("person.2.fill", String(localized: "Family")),
        ("pawprint.fill", String(localized: "Pets")), ("car.fill", String(localized: "Car")),
        ("bicycle", String(localized: "Cycling")), ("dumbbell.fill", String(localized: "Fitness")),
        ("cross.case.fill", String(localized: "First Aid")), ("creditcard.fill", String(localized: "Finances")),
        ("camera.fill", String(localized: "Photography")), ("music.note", String(localized: "Music")),
        ("gamecontroller.fill", String(localized: "Games")), ("hammer.fill", String(localized: "Projects"))
    ]
    private let form = ReminderForm()
    private let name = ReminderForm.field(placeholder: String(localized: "List name"), id: "list-name", inset: true)
    private var selectedColor: UIColor
    private let preview = UIView()
    private let previewSymbol = UIImageView()
    private let previewEmoji = UILabel()
    private var iconButtons: [UIButton] = []
    private var swatchButtons: [UIButton] = []
    private static let colors: [(UIColor, String)] = [
        (RemindersStyle.deepTeal, String(localized: "Teal")), (.systemBlue, String(localized: "Blue")),
        (.systemIndigo, String(localized: "Indigo")), (.systemPurple, String(localized: "Purple")),
        (.systemPink, String(localized: "Pink")), (.systemRed, String(localized: "Red")),
        (.systemOrange, String(localized: "Orange")), (.systemGreen, String(localized: "Green"))
    ]

    init(list: EKCalendar?, didSave: @escaping (String) -> Void) {
        id = list?.calendarIdentifier
        profile = list.map { ReminderListProfiles.profile(for: $0.calendarIdentifier) } ?? ReminderListProfile()
        selectedColor = list?.cgColor.map { UIColor(cgColor: $0) } ?? RemindersStyle.deepTeal
        self.didSave = didSave
        super.init(nibName: nil, bundle: nil)
        name.text = list?.title
        emojiField.text = profile.emoji
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(list:didSave:)") }

    override func loadView() { view = form }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = id == nil ? String(localized: "New List") : String(localized: "Edit List")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in
            self?.save()
        })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "save-list"
        name.accessibilityLabel = String(localized: "List Name")
        name.textAlignment = .center
        name.addAction(UIAction { [weak self] _ in self?.updateSaveAvailability() }, for: .editingChanged)
        emojiField.addAction(UIAction { [weak self] _ in self?.updateAppearance(animated: true) }, for: .editingChanged)

        let header = ReminderForm.panel([makePreview(), name], spacing: 14)
        form.add(row: header)
        if id == nil {
            var configuration = UIButton.Configuration.tinted()
            configuration.title = String(localized: "Browse Templates")
            configuration.image = UIImage(systemName: "square.on.square")
            configuration.imagePadding = 8
            form.add(row: UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                self?.browseTemplates()
            }))
        }
        form.add(row: ReminderForm.selectorPanel(kindButton))
        form.add(String(localized: "Color"), makeSwatches())
        form.add(String(localized: "Icon"), makeIcons())
        form.add(String(localized: "Emoji"), emojiField)

        updateKindMenu()
        updateAppearance(animated: false)
        updateSaveAvailability()
    }

    private func makePreview() -> UIView {
        let row = UIView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.layer.cornerRadius = 22
        preview.layer.cornerCurve = .continuous
        previewSymbol.translatesAutoresizingMaskIntoConstraints = false
        previewSymbol.tintColor = .white
        previewSymbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)
        previewSymbol.contentMode = .center
        previewEmoji.translatesAutoresizingMaskIntoConstraints = false
        previewEmoji.font = .systemFont(ofSize: 32)
        row.addSubview(preview)
        preview.addSubview(previewSymbol)
        preview.addSubview(previewEmoji)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: row.topAnchor),
            preview.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            preview.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            preview.widthAnchor.constraint(equalToConstant: 74),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor),
            previewSymbol.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            previewSymbol.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            previewEmoji.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            previewEmoji.centerYAnchor.constraint(equalTo: preview.centerYAnchor)
        ])
        return row
    }

    private func grid(_ buttons: [UIButton], columns: Int) -> UIView {
        let rows = stride(from: 0, to: buttons.count, by: columns).map { start in
            let row = UIStackView()
            row.spacing = 6
            row.distribution = .fillEqually
            for index in start..<start + columns {
                row.addArrangedSubview(index < buttons.count ? buttons[index] : UIView())
            }
            return row
        }
        return ReminderForm.panel(rows, spacing: 6)
    }

    private func choiceButton(title: String, image: UIImage?, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = image
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityLabel = title
        return button
    }

    private func makeSwatches() -> UIView {
        swatchButtons = Self.colors.map { color, label in
            choiceButton(title: label, image: UIImage(systemName: "circle.fill")) { [weak self] in
                self?.selectedColor = color
                self?.updateAppearance(animated: true)
            }
        }
        let custom = choiceButton(title: String(localized: "Custom Color"),
                                  image: UIImage(systemName: "eyedropper")) { [weak self] in self?.pickColor() }
        return grid(swatchButtons + [custom], columns: 5)
    }

    private func makeIcons() -> UIView {
        iconButtons = Self.symbols.map { symbol, label in
            choiceButton(title: label, image: UIImage(systemName: symbol)) { [weak self] in
                self?.profile.symbol = symbol
                self?.emojiField.text = ""
                self?.updateAppearance(animated: true)
            }
        }
        return grid(iconButtons, columns: 5)
    }

    private var emoji: String? {
        (emojiField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init)
    }

    private func updateAppearance(animated: Bool) {
        let emoji = emoji
        let symbol = profile.symbolImage
        let color = selectedColor
        let update = {
            self.preview.backgroundColor = color
            self.previewSymbol.image = symbol
            self.previewSymbol.isHidden = emoji != nil
            self.previewEmoji.text = emoji
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: preview, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction],
                              animations: update)
        } else {
            update()
        }
        for (button, choice) in zip(iconButtons, Self.symbols) {
            button.isSelected = emoji == nil && choice.0 == profile.symbol
            button.configuration?.background.strokeColor = button.isSelected ? RemindersStyle.accent : .clear
            button.configuration?.background.strokeWidth = 1.5
        }
        for (button, choice) in zip(swatchButtons, Self.colors) {
            let swatch = choice.0.resolvedColor(with: traitCollection)
            button.isSelected = color.resolvedColor(with: traitCollection).cgColor == swatch.cgColor
            button.configuration?.baseForegroundColor = choice.0
            button.configuration?.background.strokeColor = button.isSelected ? RemindersStyle.accent : .clear
            button.configuration?.background.strokeWidth = 1.5
        }
    }

    private func updateKindMenu() {
        kindButton.value = profile.kind.label
        kindButton.menu = UIMenu(children: ReminderListKind.allCases.map { kind in
            UIAction(title: kind.label, state: profile.kind == kind ? .on : .off) { [weak self] _ in
                self?.profile.kind = kind
                self?.updateKindMenu()
            }
        })
    }

    private func updateSaveAvailability() {
        navigationItem.rightBarButtonItem?.isEnabled =
            !(name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func browseTemplates() {
        let browser = ReminderTemplatesViewController(didCreate: didSave)
        navigationController?.pushViewController(browser, animated: true)
    }

    private func pickColor() {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = selectedColor
        picker.delegate = self
        present(picker, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController,
                                   didSelect color: UIColor, continuously: Bool) {
        selectedColor = color
        updateAppearance(animated: !continuously)
    }

    private func save() {
        do {
            profile.emoji = emoji
            let list = try ReminderStore.shared.saveList(name: name.text ?? "", color: selectedColor.cgColor,
                                                         editing: id, profile: profile)
            dismiss(animated: true) { [didSave] in didSave(list.calendarIdentifier) }
        } catch {
            presentReminderError(error)
        }
    }
}
