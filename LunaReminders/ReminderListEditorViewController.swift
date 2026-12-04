import EventKit
import UIKit

final class ReminderListEditorViewController: UIViewController, UIColorPickerViewControllerDelegate {
    private let id: String?
    private let didSave: (String) -> Void
    private var profile: ReminderListProfile
    private let kindButton = ReminderForm.menuButton(id: "list-type")
    private let symbolButton = ReminderForm.menuButton(id: "list-icon")
    private let emojiField = ReminderForm.field(placeholder: String(localized: "Optional"), id: "list-emoji")
    private static let symbols: [(String, String)] = [
        ("list.bullet", String(localized: "Checklist")), ("cart", String(localized: "Shopping")),
        ("airplane", String(localized: "Travel")), ("gift", String(localized: "Gifts")),
        ("house", String(localized: "Home")), ("briefcase", String(localized: "Work")),
        ("book", String(localized: "Reading")), ("graduationcap", String(localized: "School")),
        ("stethoscope", String(localized: "Health")), ("heart", String(localized: "Favorites"))
    ]
    private let form = ReminderForm()
    private let name = ReminderForm.field(placeholder: String(localized: "List name"), id: "list-name")
    private var selectedColor: UIColor
    private let colorButton = UIButton(configuration: .tinted())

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
        colorButton.configuration?.title = String(localized: "Choose Color")
        colorButton.configuration?.image = UIImage(systemName: "circle.fill")
        colorButton.configuration?.imagePadding = 10
        colorButton.contentHorizontalAlignment = .leading
        colorButton.tintColor = selectedColor
        colorButton.addAction(UIAction { [weak self] _ in self?.pickColor() }, for: .touchUpInside)
        form.add(String(localized: "Name"), name)
        form.add(String(localized: "List Type"), kindButton)
        form.add(row: colorButton)
        form.add(String(localized: "Icon"), symbolButton)
        form.add(String(localized: "Emoji"), emojiField)
        updateMenus()
    }

    private func updateMenus() {
        kindButton.configuration?.title = profile.kind.label
        kindButton.menu = UIMenu(children: ReminderListKind.allCases.map { kind in
            UIAction(title: kind.label, state: profile.kind == kind ? .on : .off) { [weak self] _ in
                self?.profile.kind = kind
                self?.updateMenus()
            }
        })
        symbolButton.configuration?.title = Self.symbols.first { $0.0 == profile.symbol }?.1
        symbolButton.configuration?.image = UIImage(systemName: profile.symbol)
        symbolButton.menu = UIMenu(children: Self.symbols.map { symbol, name in
            UIAction(title: name, image: UIImage(systemName: symbol),
                     state: symbol == profile.symbol ? .on : .off) { [weak self] _ in
                self?.profile.symbol = symbol
                self?.updateMenus()
            }
        })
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
        colorButton.tintColor = color
    }

    private func save() {
        do {
            let characters = (emojiField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            profile.emoji = characters.first.map(String.init)
            let list = try ReminderStore.shared.saveList(name: name.text ?? "", color: selectedColor.cgColor,
                                                         editing: id, profile: profile)
            didSave(list.calendarIdentifier)
            dismiss(animated: true)
        } catch {
            presentReminderError(error)
        }
    }
}
