import PhotosUI
import UniformTypeIdentifiers
import UIKit

@MainActor
final class ReminderDetailSections: NSObject, PHPickerViewControllerDelegate {
    private weak var presenter: UIViewController?
    private var details: ReminderDetails
    private var newPhotos: [UUID: Data] = [:]
    private let onChange: (ReminderDetails, [UUID: Data]) -> Void
    private let tags = ReminderForm.panel([], spacing: 0)
    private let subtasks = ReminderForm.panel([], spacing: 0)
    private let photos = ReminderForm.panel([], spacing: 0)

    init(presenter: UIViewController, details: ReminderDetails,
         onChange: @escaping (ReminderDetails, [UUID: Data]) -> Void) {
        self.presenter = presenter
        self.details = details
        self.onChange = onChange
    }

    func add(to form: ReminderForm) {
        form.add(String(localized: "Tags"), tags)
        form.add(String(localized: "Subtasks"), subtasks)
        form.add(String(localized: "Photos"), photos)
        updateRows()
    }

    private func updateRows() {
        let tagRows = details.tags.map { tag in
            let label = UILabel()
            label.text = tag
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            return removableRow(label, name: tag) { [weak self] in
                self?.details.tags.removeAll { $0 == tag }
                self?.saveChanges()
            }
        }
        setRows(tagRows, in: tags, add: action(String(localized: "Add Tags"), symbol: "plus") { [weak self] in
            self?.addTags()
        })

        let stepRows = details.steps.map { step in
            let toggle = action(step.title, symbol: ReminderCompletionPresentation.symbol(step.isComplete),
                                color: step.isComplete ? .secondaryLabel : .label) { [weak self] in
                guard let self, let index = details.steps.firstIndex(where: { $0.id == step.id }) else { return }
                details.steps[index].isComplete.toggle()
                saveChanges()
            }
            toggle.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in
                ReminderCompletionPresentation.markerColor(step.isComplete)
            }
            if step.isComplete { toggle.accessibilityTraits.insert(.selected) }
            return removableRow(toggle, name: step.title) { [weak self] in
                self?.details.steps.removeAll { $0.id == step.id }
                self?.saveChanges()
            }
        }
        setRows(stepRows, in: subtasks, add: action(String(localized: "Add Subtask"), symbol: "plus") { [weak self] in
            self?.addStep()
        })

        let photoRows = details.photos.enumerated().map { index, id in
            let number = index + 1
            let title = String(localized: "Photo \(number)")
            let preview = action(title, symbol: "photo", color: .label) { [weak self] in self?.previewPhoto(id) }
            return removableRow(preview, name: title) { [weak self] in
                self?.details.photos.removeAll { $0 == id }
                self?.newPhotos.removeValue(forKey: id)
                self?.saveChanges()
            }
        }
        setRows(photoRows, in: photos, add: action(String(localized: "Add Photo"), symbol: "plus") { [weak self] in
            self?.pickPhoto()
        })
    }

    private func setRows(_ rows: [UIView], in panel: UIStackView, add: UIButton) {
        panel.arrangedSubviews.forEach { $0.removeFromSuperview() }
        (rows + [add]).forEach(panel.addArrangedSubview)
    }

    private func action(_ title: String, symbol: String, color: UIColor = RemindersStyle.accent,
                        perform: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePadding = 10
        configuration.baseForegroundColor = color
        configuration.contentInsets = .init(top: 7, leading: 0, bottom: 7, trailing: 0)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in perform() })
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func removableRow(_ content: UIView, name: String, remove: @escaping () -> Void) -> UIView {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "minus.circle")
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in remove() })
        button.accessibilityLabel = String(localized: "Remove \(name)")
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let row = UIStackView(arrangedSubviews: [content, button])
        row.alignment = .center
        return row
    }

    private func addTags() {
        askForText(title: String(localized: "Add Tags"), placeholder: String(localized: "Separate tags with commas")) {
            [weak self] text in
            guard let self else { return }
            let tags = details.tags + ReminderDetails.tags(from: text)
            details.tags = ReminderDetails.tags(from: tags.joined(separator: ","))
            saveChanges()
        }
    }

    private func addStep() {
        askForText(title: String(localized: "Add Subtask"), placeholder: String(localized: "Subtask")) {
            [weak self] text in
            self?.details.steps.append(ReminderStep(title: text))
            self?.saveChanges()
        }
    }

    private func askForText(title: String, placeholder: String, completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = placeholder }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Add"), style: .default) { [weak alert] _ in
            guard let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return }
            completion(value)
        })
        presenter?.present(alert, animated: true)
    }

    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, error in
            // The provider's URL is only valid for the duration of this callback.
            let data = url.flatMap(ReminderPhoto.jpeg(at:))
            Task { @MainActor [weak self] in
                guard let self, let presenter, let view = presenter.viewIfLoaded, view.window != nil,
                      view.isUserInteractionEnabled, presenter.navigationController?.isBeingDismissed == false else { return }
                guard let data else {
                    presenter.presentReminderError(error ?? ReminderProblem.photoFailed)
                    return
                }
                let id = UUID()
                newPhotos[id] = data
                details.photos.append(id)
                saveChanges()
            }
        }
    }

    private func previewPhoto(_ id: UUID) {
        let image = newPhotos[id].flatMap { UIImage(data: $0) }
            ?? UIImage(contentsOfFile: ReminderDetailsStore.shared.photoURL(for: id).path)
        guard let image else {
            presenter?.presentReminderError(ReminderProblem.photoFailed)
            return
        }
        let controller = UIViewController()
        controller.title = String(localized: "Photo")
        controller.view.backgroundColor = .systemGroupedBackground
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(imageView)
        let guide = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
        presenter?.navigationController?.pushViewController(controller, animated: true)
    }

    private func saveChanges() {
        onChange(details, newPhotos)
        updateRows()
    }
}
