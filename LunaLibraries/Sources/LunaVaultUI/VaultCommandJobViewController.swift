import UIKit
import UniformTypeIdentifiers
import LunaVaultBEP

final class VaultCommandJobViewController: UIViewController, UIDocumentPickerDelegate {
    let id: UUID
    private let client: VaultMacCommandClient
    private let state = UILabel()
    private let message = UILabel()
    private let console = UITextView()
    private let files = UIStackView()
    private var current: VaultMacCommand.Snapshot?
    private var inputs: [VaultMacCommandClient.PendingInput] = []
    private var reselecting: VaultMacCommandClient.PendingInput?
    private var poll: Task<Void, Never>?
    private var transfer: Task<Void, Never>?
    private var offset: Int64 = 0
    private var log = Data()
    private var fileSignature: [UUID] = []
    private var inputsSignature: [Int] = []
    private var resultText: String?
    private var finalLine: String?
    private var missing: [String] = []
    private var needsRender = true
    private var connection: VaultMacCommandClient.Connection?

    init(client: VaultMacCommandClient, id: UUID) {
        self.client = client; self.id = id
        super.init(nibName: nil, bundle: nil)
        title = "Command"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        state.font = .preferredFont(forTextStyle: .headline)
        message.font = .preferredFont(forTextStyle: .subheadline)
        message.textColor = .secondaryLabel
        for label in [state, message] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        state.text = "Connecting…"
        console.isEditable = false
        console.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        console.adjustsFontForContentSizeCategory = true
        console.backgroundColor = .secondarySystemBackground
        console.layer.cornerRadius = 12
        console.textContainerInset = .init(top: 12, left: 10, bottom: 12, right: 10)
        console.accessibilityLabel = "Console Output"
        console.heightAnchor.constraint(equalToConstant: 270).isActive = true
        files.axis = .vertical; files.spacing = 10
        let content = UIStackView(arrangedSubviews: [state, message, console, files])
        content.axis = .vertical; content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        configureMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        poll?.cancel()
        if isMovingFromParent { transfer?.cancel() }
    }

    @objc private func background() {
        poll?.cancel()
        transfer?.cancel()
    }

    @objc private func foreground() {
        if viewIfLoaded?.window != nil, navigationController?.topViewController === self { start() }
    }

    private func start() {
        poll?.cancel()
        poll = Task {
            if let local = await client.localSnapshot(id) {
                let pending = await client.missingInputs(id)
                guard !Task.isCancelled else { return }
                inputs = pending
                render(local)
            }
            while !Task.isCancelled {
                do {
                    let connected = try await client.connection(for: id)
                    connection = connected
                    while !Task.isCancelled {
                        let snapshot = try await client.update(id, on: connected)
                        inputs = await client.missingInputs(id)
                        try Task.checkCancellation()
                        render(snapshot)
                        try await catchUp(snapshot, on: connected)
                        if snapshot.state.isFinished || !inputs.isEmpty { return }
                        try await Task.sleep(for: .milliseconds(550))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    message.isHidden = false
                    message.text = error.localizedDescription
                    configureMenu()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    private func catchUp(_ snapshot: VaultMacCommand.Snapshot, on connection: VaultMacCommandClient.Connection) async throws {
        let viewLimit = 512 * 1024
        let end = snapshot.consoleSize
        if end - offset > viewLimit {
            offset = end - Int64(viewLimit)
            log.removeAll()
        }
        while offset < end {
            let block = try await client.bytes(.console(job: id, offset: offset), on: connection)
            if block.isEmpty { break }
            offset += Int64(block.count)
            log.append(block)
        }
        if log.count > viewLimit { log.removeFirst(log.count - viewLimit) }
        while let first = log.first, first & 0xc0 == 0x80 { log.removeFirst() }
        if console.selectedRange.length > 0 { return }
        let text: String
        if !snapshot.consoleTruncated || log.isEmpty { text = snapshot.console }
        else {
            let partial = snapshot.console.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            var decoded = String(decoding: log, as: UTF8.self)
            if decoded.hasSuffix("\n") { decoded += partial }
            text = decoded
        }
        let nearEnd = console.contentOffset.y + console.bounds.height >= console.contentSize.height - 48
        if console.text != text {
            console.text = text
            if nearEnd { console.scrollRangeToVisible(NSRange(location: text.utf16.count, length: 0)) }
        }
    }

    private func render(_ snapshot: VaultMacCommand.Snapshot) {
        current = snapshot
        let date = snapshot.created.formatted(date: .abbreviated, time: .shortened)
        state.text = snapshot.state.title + " · " + date
        var lines = [snapshot.message].compactMap { $0 }
        if let code = snapshot.exitCode, code != 0 { lines.append("Exit code \(code)") }
        if let signal = snapshot.signal { lines.append("Signal \(signal)") }
        if !snapshot.missing.isEmpty { lines.append("Missing: " + snapshot.missing.joined(separator: ", ")) }
        message.text = lines.joined(separator: "\n")
        message.isHidden = lines.isEmpty
        if offset == 0, console.text.isEmpty { console.text = snapshot.console }
        let artifacts = snapshot.artifacts + snapshot.logs
        if needsRender || fileSignature != artifacts.map(\.id) || inputsSignature != inputs.map(\.slot) ||
            resultText != snapshot.resultText || finalLine != snapshot.finalLine || missing != snapshot.missing {
            needsRender = false
            resultText = snapshot.resultText
            finalLine = snapshot.finalLine
            missing = snapshot.missing
            fileSignature = artifacts.map(\.id)
            inputsSignature = inputs.map(\.slot)
            files.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for input in inputs {
                let button = item("Select \(input.name) Again", icon: "paperclip") { [weak self] in self?.choose(input) }
                files.addArrangedSubview(button)
            }
            if !snapshot.finalLine.isEmpty {
                addText(snapshot.state.isFinished ? "Final Line" : "Latest Line", text: snapshot.finalLine)
            }
            if let text = snapshot.resultText { addText("Result Text", text: text) }
            if !snapshot.artifacts.isEmpty { addHeading("Output Files") }
            for artifact in snapshot.artifacts { addFile(artifact) }
            if !snapshot.logs.isEmpty { addHeading("Logs") }
            for artifact in snapshot.logs { addFile(artifact) }
        }
        configureMenu()
    }

    private func addHeading(_ title: String) {
        let label = UILabel()
        label.text = title; label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        files.addArrangedSubview(label)
    }

    private func addText(_ title: String, text: String) {
        addHeading(title)
        if text.isEmpty { return }
        let body = UITextView()
        body.isEditable = false
        body.isScrollEnabled = false
        body.backgroundColor = .clear
        body.adjustsFontForContentSizeCategory = true
        body.font = .preferredFont(forTextStyle: .body)
        body.text = text
        body.accessibilityLabel = title
        files.addArrangedSubview(body)
    }

    private func addFile(_ artifact: VaultMacCommand.Artifact) {
        let button = item(artifact.name, icon: "arrow.down.circle") { [weak self] in self?.open(artifact) }
        button.configuration?.subtitle = ByteCountFormatter.string(fromByteCount: artifact.size, countStyle: .file)
        button.isEnabled = artifact.available
        files.addArrangedSubview(button)
    }

    private func item(_ title: String, icon: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.image = UIImage(systemName: icon)
        configuration.imagePadding = 8
        configuration.titleAlignment = .leading
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        return button
    }

    private func choose(_ input: VaultMacCommandClient.PendingInput) {
        reselecting = input
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let selected = urls.first, let input = reselecting else { return }
        reselecting = nil
        Task {
            do {
                try await client.stage(.init(url: selected), slot: input.slot, in: id)
                start()
            } catch { showVaultCommandError(error) }
        }
    }

    private func configureMenu() {
        var options: [UIAction] = [
            UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.start() },
            UIAction(title: "Copy Command ID", image: UIImage(systemName: "doc.on.doc")) { [id] _ in
                UIPasteboard.general.string = id.uuidString
            },
        ]
        if let current {
            if current.state.isFinished {
                options.append(UIAction(title: "Delete Command", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDelete()
                })
            } else {
                options.append(UIAction(title: "Cancel Command", image: UIImage(systemName: "stop.circle"), attributes: .destructive) { [weak self] _ in
                    self?.cancel()
                })
            }
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: options))
    }

    private func confirmDelete() {
        let alert = UIAlertController(title: "Delete Command?", message: "Its saved result and files will be removed.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in self?.delete() })
        present(alert, animated: true)
    }

    private func delete() {
        Task {
            do {
                let connected = try await client.connection(for: id)
                poll?.cancel()
                try await client.delete(id, on: connected)
                navigationController?.popViewController(animated: true)
            } catch { showVaultCommandError(error) }
        }
    }

    private func cancel() {
        Task {
            do {
                let connected = try await client.connection(for: id)
                try await client.cancel(id, on: connected)
                start()
            } catch { showVaultCommandError(error) }
        }
    }

    private func open(_ artifact: VaultMacCommand.Artifact) {
        guard transfer == nil else { return }
        let detail = VaultTransferProgressViewController(filename: artifact.name)
        let sheet = UINavigationController(rootViewController: detail)
        sheet.isModalInPresentation = true
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        detail.onCancel = { [weak self] in self?.transfer?.cancel() }
        present(sheet, animated: true)
        transfer = Task {
            defer { transfer = nil }
            do {
                let connected = try await client.connection(for: id)
                let url = try await client.file(artifact, job: id, on: connected) { completed, total in
                    await detail.update(.init(completedBytes: completed, totalBytes: total))
                }
                try Task.checkCancellation()
                sheet.dismiss(animated: true) { self.present(VaultFilePreviewViewController(url: url), animated: true) }
            } catch {
                let cancelled = Task.isCancelled
                sheet.dismiss(animated: true) {
                    if !cancelled { self.showVaultCommandError(error, title: "Couldn’t Open File") }
                }
            }
        }
    }
}
