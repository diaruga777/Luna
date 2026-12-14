import EventKit
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ReminderCSVImporter: NSObject, UIDocumentPickerDelegate {
    private weak var presenter: UIViewController?
    private var existingListID: String?
    private let didCreate: ((String) -> Void)?

    init(presenter: UIViewController, didCreate: ((String) -> Void)? = nil) {
        self.presenter = presenter
        self.didCreate = didCreate
    }

    func action(existingListID: String? = nil) -> UIAction {
        UIAction(title: String(localized: "Import CSV"), image: UIImage(systemName: "square.and.arrow.down")) {
            [weak self] _ in
            guard let self else { return }
            self.existingListID = existingListID
            Task {
                do {
                    try await ReminderStore.shared.requireAccess()
                    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.commaSeparatedText, .plainText],
                                                                asCopy: true)
                    picker.delegate = self
                    self.presenter?.present(picker, animated: true)
                } catch { self.presenter?.presentReminderError(error) }
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task { [existingListID] in
            do {
                let batch = try await Task.detached(priority: .userInitiated) {
                    try ReminderImport(csv: WallpaperCSV.read(url))
                }.value
                let list = try existingListID.map { try ReminderStore.shared.list(id: $0) }
                let preview = ReminderImportPreview(batch: batch, list: list,
                                                    filename: url.deletingPathExtension().lastPathComponent,
                                                    didCreate: didCreate)
                presenter?.present(UINavigationController(rootViewController: preview), animated: true)
            } catch { presenter?.presentReminderError(error) }
        }
    }
}

private final class ReminderImportPreview: UITableViewController {
    private let batch: ReminderImport
    private let list: EKCalendar?
    private let didCreate: ((String) -> Void)?
    private let name = ReminderForm.field(placeholder: String(localized: "Imported Reminders"), id: "import-list-name")

    init(batch: ReminderImport, list: EKCalendar?, filename: String, didCreate: ((String) -> Void)?) {
        self.batch = batch
        self.list = list
        self.didCreate = didCreate
        super.init(style: .insetGrouped)
        name.text = filename
        name.accessibilityLabel = String(localized: "List Name")
        name.borderStyle = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Import Reminders")
        tableView.backgroundColor = .systemGroupedBackground
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "item")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Import"), primaryAction: UIAction {
            [weak self] _ in self?.save()
        })
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : batch.items.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 { return list == nil ? String(localized: "New List") : String(localized: "Add to List") }
        return batch.items.count == 1 ? String(localized: "1 reminder") : String(localized: "\(batch.items.count) reminders")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell()
            if let list {
                var content = UIListContentConfiguration.cell()
                content.text = list.title
                content.image = ReminderListProfiles.profile(for: list.calendarIdentifier).iconImage
                content.imageProperties.tintColor = list.cgColor.map(UIColor.init(cgColor:))
                cell.contentConfiguration = content
            } else {
                name.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(name)
                let margins = cell.contentView.layoutMarginsGuide
                NSLayoutConstraint.activate([
                    name.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
                    name.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
                    name.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                    name.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor)
                ])
            }
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "item", for: indexPath)
        let item = batch.items[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = item.title
        content.secondaryText = item.due?.label
        cell.contentConfiguration = content
        return cell
    }

    private func save() {
        do {
            let destination = try ReminderStore.shared.importReminders(batch, newListName: name.text,
                                                                       existingListID: list?.calendarIdentifier)
            navigationItem.rightBarButtonItem?.isEnabled = false
            dismiss(animated: true) { [didCreate] in didCreate?(destination.calendarIdentifier) }
        } catch { presentReminderError(error) }
    }
}
