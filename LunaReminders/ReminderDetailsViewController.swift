import ImageIO
import PhotosUI
import UniformTypeIdentifiers
import UIKit

final class ReminderDetailsViewController: UITableViewController, PHPickerViewControllerDelegate {
    private enum Section: Int, CaseIterable { case tags, steps, photos }
    private var details: ReminderDetails
    private var newPhotos: [UUID: Data]
    private let onChange: (ReminderDetails, [UUID: Data]) -> Void

    init(details: ReminderDetails, newPhotos: [UUID: Data],
         onChange: @escaping (ReminderDetails, [UUID: Data]) -> Void) {
        self.details = details
        self.newPhotos = newPhotos
        self.onChange = onChange
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(details:newPhotos:onChange:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Details")
        tableView.backgroundColor = RemindersStyle.paper
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .tags: return String(localized: "Tags")
        case .steps: return String(localized: "Subtasks")
        case .photos: return String(localized: "Photos")
        case nil: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        itemCount(section) + 1
    }

    private func itemCount(_ section: Int) -> Int {
        switch Section(rawValue: section) {
        case .tags: return details.tags.count
        case .steps: return details.steps.count
        case .photos: return details.photos.count
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        let isAdd = indexPath.row == itemCount(indexPath.section)
        var content = cell.defaultContentConfiguration()
        switch Section(rawValue: indexPath.section) {
        case .tags:
            content.text = isAdd ? String(localized: "Add Tags") : details.tags[indexPath.row]
            content.image = UIImage(systemName: isAdd ? "plus" : "number")
        case .steps:
            if isAdd {
                content.text = String(localized: "Add Subtask")
                content.image = UIImage(systemName: "plus")
            } else {
                let step = details.steps[indexPath.row]
                content.text = step.title
                content.image = UIImage(systemName: RemindersStyle.completionSymbol(step.isComplete))
                cell.accessibilityTraits = step.isComplete ? [.button, .selected] : .button
            }
        case .photos:
            let number = indexPath.row + 1
            content.text = isAdd ? String(localized: "Add Photo") : String(localized: "Photo \(number)")
            content.image = UIImage(systemName: isAdd ? "plus" : "photo")
            if !isAdd { cell.accessoryType = .disclosureIndicator }
        case nil:
            break
        }
        content.textProperties.numberOfLines = 0
        if isAdd { content.textProperties.color = RemindersStyle.accent }
        cell.contentConfiguration = content
        cell.backgroundColor = RemindersStyle.surface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let isAdd = indexPath.row == itemCount(indexPath.section)
        switch Section(rawValue: indexPath.section) {
        case .tags:
            if isAdd { addTags() }
        case .steps:
            if isAdd { addStep() }
            else {
                details.steps[indexPath.row].isComplete.toggle()
                saveChanges()
            }
        case .photos:
            if isAdd { pickPhoto() }
            else { previewPhoto(details.photos[indexPath.row]) }
        case nil: break
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.row < itemCount(indexPath.section)
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
                            forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        switch Section(rawValue: indexPath.section) {
        case .tags: details.tags.remove(at: indexPath.row)
        case .steps: details.steps.remove(at: indexPath.row)
        case .photos:
            let id = details.photos.remove(at: indexPath.row)
            newPhotos.removeValue(forKey: id)
        case nil: return
        }
        saveChanges()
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
        present(alert, animated: true)
    }

    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, error in
            // The provider's URL is only valid for the duration of this callback.
            let data = url.flatMap(Self.photoData)
            Task { @MainActor [weak self] in
                guard let self, navigationController?.topViewController === self else { return }
                guard let data else {
                    presentReminderError(error ?? ReminderProblem.photoFailed)
                    return
                }
                let id = UUID()
                newPhotos[id] = data
                details.photos.append(id)
                saveChanges()
            }
        }
    }

    nonisolated private static func photoData(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_920
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85)
    }

    private func previewPhoto(_ id: UUID) {
        let image = newPhotos[id].flatMap { UIImage(data: $0) }
            ?? UIImage(contentsOfFile: ReminderDetailsStore.shared.photoURL(for: id).path)
        guard let image else {
            presentReminderError(ReminderProblem.photoFailed)
            return
        }
        let controller = UIViewController()
        controller.title = String(localized: "Photo")
        controller.view.backgroundColor = RemindersStyle.paper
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
        navigationController?.pushViewController(controller, animated: true)
    }

    private func saveChanges() {
        onChange(details, newPhotos)
        tableView.reloadData()
    }
}
