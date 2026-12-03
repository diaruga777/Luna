import EventKit
import UIKit

final class ReminderListEditorViewController: UIViewController, UIColorPickerViewControllerDelegate {
    private let id: String?
    private let didSave: (String) -> Void
    private let form = ReminderForm()
    private let name = ReminderForm.field(placeholder: String(localized: "List name"), id: "list-name")
    private var selectedColor: UIColor
    private let colorButton = UIButton(configuration: .tinted())

    init(list: EKCalendar?, didSave: @escaping (String) -> Void) {
        id = list?.calendarIdentifier
        selectedColor = list?.cgColor.map { UIColor(cgColor: $0) } ?? RemindersStyle.deepTeal
        self.didSave = didSave
        super.init(nibName: nil, bundle: nil)
        name.text = list?.title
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
        form.add(row: colorButton)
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
            let list = try ReminderStore.shared.saveList(name: name.text ?? "", color: selectedColor.cgColor, editing: id)
            didSave(list.calendarIdentifier)
            dismiss(animated: true)
        } catch {
            presentReminderError(error)
        }
    }
}
