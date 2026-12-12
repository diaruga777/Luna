import UIKit
import UniformTypeIdentifiers
import LunaVaultBEP

final class VaultCommandComposerViewController: UITableViewController, UIDocumentPickerDelegate, UITextViewDelegate {
    private struct Attachment {
        let url: URL
        var path = ""
    }

    private let client: VaultMacCommandClient
    private let named: Bool
    private let didCreate: (UUID) -> Void
    private let script = UITextView()
    private var arguments: [String] = []
    private var attachments: [Attachment] = []
    private var outputs: [String] = []
    private var staging: Task<Void, Never>?

    init(client: VaultMacCommandClient, named: Bool, didCreate: @escaping (UUID) -> Void) {
        self.client = client
        self.named = named
        self.didCreate = didCreate
        super.init(style: .insetGrouped)
        title = named ? "Send Mac Command" : "Run Bash Script"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension
        script.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        script.autocapitalizationType = .none
        script.autocorrectionType = .no
        script.smartQuotesType = .no
        script.smartDashesType = .no
        script.accessibilityLabel = named ? "Command" : "Bash Script"
        script.delegate = self
        script.backgroundColor = .clear
        script.translatesAutoresizingMaskIntoConstraints = false
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: named ? "Send" : "Run", primaryAction: UIAction { [weak self] _ in self?.run() })
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { staging?.cancel() }
    }

    func textViewDidChange(_ textView: UITextView) {
        navigationItem.rightBarButtonItem?.isEnabled = staging == nil && !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    override func numberOfSections(in tableView: UITableView) -> Int { named ? 1 : 4 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        named ? "Command" : ["Bash Script", "Arguments", "Input Files", "Output Paths"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 1: return arguments.isEmpty ? nil : "Use \"$1\", \"$2\" and so on in your script."
        case 2: return attachments.isEmpty ? nil : "Use \"$LUNA_INPUT_1\" for the first file."
        case 3: return outputs.isEmpty ? nil : "Use \"$LUNA_OUTPUT_1\" for the first output."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        named ? 1 : [2, arguments.count + 1, attachments.count + 1, outputs.count + 1][section]
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        if indexPath == IndexPath(row: 0, section: 0) {
            cell.contentView.addSubview(script)
            let margins = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                script.topAnchor.constraint(equalTo: margins.topAnchor),
                script.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
                script.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
                script.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
                script.heightAnchor.constraint(equalToConstant: 160)
            ])
            cell.selectionStyle = .none
            return cell
        }
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 2
        let row = indexPath.row
        switch indexPath.section {
        case 0:
            content = actionCell(cell, "Insert Example", icon: "folder")
        case 1:
            if row == arguments.count { content = actionCell(cell, "Add Argument") }
            else { content.text = arguments[row].isEmpty ? "Empty Argument" : arguments[row] }
        case 2:
            if row == attachments.count { content = actionCell(cell, "Attach Files", icon: "paperclip") }
            else {
                content.text = attachments[row].url.lastPathComponent
                content.secondaryText = attachments[row].path.isEmpty ? nil : attachments[row].path
                cell.accessoryType = .disclosureIndicator
            }
        default:
            if row == outputs.count { content = actionCell(cell, "Add Output Path") }
            else { content.text = outputs[row] }
        }
        cell.contentConfiguration = content
        return cell
    }

    private func actionCell(_ cell: UITableViewCell, _ title: String, icon: String = "plus.circle") -> UIListContentConfiguration {
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.color = view.tintColor
        content.image = UIImage(systemName: icon)
        content.imageProperties.tintColor = view.tintColor
        return content
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard staging == nil else { return }
        let row = indexPath.row
        switch indexPath.section {
        case 0:
            if row == 1 { showExamples() }
        case 1:
            edit("Argument", value: row < arguments.count ? arguments[row] : "") { [weak self] value in
                guard let self else { return }
                if row == arguments.count { arguments.append(value) } else { arguments[row] = value }
                tableView.reloadSections(IndexSet(integer: 1), with: .none)
            }
        case 2:
            if row == attachments.count {
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
                picker.allowsMultipleSelection = true
                picker.delegate = self
                present(picker, animated: true)
            } else {
                edit("Input Path", value: attachments[row].path, placeholder: attachments[row].url.lastPathComponent) { [weak self] value in
                    self?.attachments[row].path = value
                    tableView.reloadSections(IndexSet(integer: 2), with: .none)
                }
            }
        default:
            edit("Output Path", value: row < outputs.count ? outputs[row] : "", placeholder: "notes.txt") { [weak self] value in
                guard let self, !value.isEmpty else { return }
                if row == outputs.count { outputs.append(value) } else { outputs[row] = value }
                tableView.reloadSections(IndexSet(integer: 3), with: .none)
            }
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard staging == nil, indexPath.section > 0,
              indexPath.row < self.tableView(tableView, numberOfRowsInSection: indexPath.section) - 1 else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, done in
            switch indexPath.section {
            case 1: self?.arguments.remove(at: indexPath.row)
            case 2: self?.attachments.remove(at: indexPath.row)
            default: self?.outputs.remove(at: indexPath.row)
            }
            tableView.reloadSections(IndexSet(integer: indexPath.section), with: .automatic)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        attachments.append(contentsOf: urls.map { Attachment(url: $0) })
        tableView.reloadSections(IndexSet(integer: 2), with: .none)
    }

    private func edit(_ title: String, value: String, placeholder: String? = nil, apply: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.text = value; $0.placeholder = placeholder; $0.autocapitalizationType = .none
            $0.autocorrectionType = .no; $0.smartQuotesType = .no; $0.smartDashesType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Done", style: .default) { [weak alert] _ in apply(alert?.textFields?.first?.text ?? "") })
        present(alert, animated: true)
    }

    private func showExamples() {
        let menu = UIAlertController(title: "Command Examples", message: nil, preferredStyle: .actionSheet)
        for example in ["pwd", "ls -la", "cat \"$LUNA_INPUT_1\"", "printf '%s\\n' \"$1\""] {
            menu.addAction(UIAlertAction(title: example, style: .default) { [weak self] _ in
                self?.script.insertText(example)
            })
        }
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        menu.popoverPresentationController?.sourceView = tableView.cellForRow(at: IndexPath(row: 1, section: 0))
        present(menu, animated: true)
    }

    private func run() {
        guard staging == nil else { return }
        view.endEditing(true)
        tableView.isUserInteractionEnabled = false
        navigationItem.rightBarButtonItem?.isEnabled = false
        let activity = UIActivityIndicatorView(style: .medium)
        activity.startAnimating()
        navigationItem.titleView = activity
        staging = Task {
            var job: UUID?
            do {
                let id: UUID
                if named {
                    id = try await client.create(command: script.text)
                } else {
                    id = try await client.create(script: script.text, arguments: arguments,
                        names: attachments.map { $0.url.lastPathComponent }, paths: attachments.map(\.path), outputs: outputs)
                }
                job = id
                for (slot, attachment) in attachments.enumerated() {
                    try await client.stage(.init(url: attachment.url), slot: slot, in: id)
                }
                try Task.checkCancellation()
                didCreate(id)
            } catch {
                if !Task.isCancelled {
                    if let job { didCreate(job) }
                    else { showVaultCommandError(error) }
                }
            }
            navigationItem.titleView = nil
            tableView.isUserInteractionEnabled = true
            staging = nil
            textViewDidChange(script)
        }
    }
}
