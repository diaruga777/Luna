import UIKit
import LunaVaultStore
import LunaVaultBEP

/// Connection setup and maintenance are distinct states, backed by the same verified runtime.
public final class LunaMacConnectionViewController: UITableViewController, UITextFieldDelegate {
    public var onContinue: (() -> Void)?
    public var onTryDemo: (() async throws -> Void)?
    public var onExitDemo: (() -> Void)?
    /// App-owned settings injected without making shared connection UI depend on Code.
    public var additionalSettings: [(String, () -> UIViewController)] = []
    private var additionalSection: Int { hasVaultOptions ? 6 : 3 }
    private let client: LunaMacClient
    private var hasVaultOptions: Bool { client == .vault }
    private let runtime: any VaultPresentationProviding
    private let pairingHandler: (String) async throws -> Void
    private let code = UITextField()
    private let connectButton = UIButton(type: .system)
    private var snapshot: VaultPairingSnapshot?
    private var connection: VaultConnectionStatus = .notPaired
    private let defaults: UserDefaults?
    private let storageKey = "LunaMac.storageSnapshot"
    private struct StoredStorage: Codable { var peer: String; var snapshot: LunaMacStorageSnapshot }
    private var storage: LunaMacStorageSnapshot?
    private var storageMessage: String?
    private var storageLoading = false
    private var storageTask: Task<Void, Never>?
    private var storageAttemptAt = Date.distantPast
    private var storagePeerID: String?
    private var cache: VaultCachePresentation?
    private var imageFormat: VaultPhotoImageFormat = .jpeg
    private var videoFormat: VaultPhotoVideoFormat = .mp4
    private var message: String?
    private var messageIsError = false
    private var operation: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var loading = true
    private var needsNetworkSettings = false
    private var wantsPairing = false
    private var isDemo: Bool { onExitDemo != nil }
    private var isPaired: Bool { snapshot?.isPaired == true && !wantsPairing }

    public convenience init(runtime: VaultConnectedRuntime, prefilledCode: String? = nil, client: LunaMacClient = .vault) {
        self.init(services: runtime, prefilledCode: prefilledCode, client: client, pairingHandler: { try await runtime.pair(code: $0) })
    }
    public init(services: any VaultPresentationProviding, prefilledCode: String? = nil, client: LunaMacClient = .vault, defaults: UserDefaults? = .standard,
                pairingHandler: @escaping (String) async throws -> Void) {
        self.client = client; self.defaults = defaults
        self.runtime = services
        self.pairingHandler = pairingHandler
        super.init(style: .insetGrouped)
        code.text = prefilledCode
        wantsPairing = prefilledCode != nil
    }
    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.accessibilityIdentifier = "vault.settings.list"
        code.placeholder = "Paste pairing code"
        code.font = .preferredFont(forTextStyle: .body)
        code.adjustsFontForContentSizeCategory = true
        code.autocapitalizationType = .none
        code.autocorrectionType = .no
        code.spellCheckingType = .no
        code.clearButtonMode = .whileEditing
        code.returnKeyType = .go
        code.enablesReturnKeyAutomatically = true
        code.delegate = self
        code.accessibilityIdentifier = "vault.mac.pairing-code"
        code.accessibilityLabel = "Mac pairing code"
        code.addTarget(self, action: #selector(codeChanged), for: .editingChanged)
        let toolbar = UIToolbar(); toolbar.sizeToFit()
        toolbar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                         UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(dismissKeyboard))]
        code.inputAccessoryView = toolbar
        render()
    }
    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        statusTask?.cancel()
        storageAttemptAt = .distantPast
        statusTask = Task { [weak self] in
            await self?.loadStatus()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
                await self?.loadStatus(onlyIfChanged: true)
            }
        }
    }
    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        statusTask?.cancel(); statusTask = nil
        storageTask?.cancel(); storageTask = nil; storageLoading = false; storageAttemptAt = .distantPast
    }
    deinit { statusTask?.cancel(); storageTask?.cancel() }
    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let header = tableView.tableHeaderView else { return }
        let size = header.systemLayoutSizeFitting(CGSize(width: tableView.bounds.width, height: 0),
                                                  withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        if abs(header.frame.height - size.height) > 1 || header.frame.width != tableView.bounds.width {
            header.frame.size = CGSize(width: tableView.bounds.width, height: size.height)
            tableView.tableHeaderView = header
        }
    }
    private func loadStatus(onlyIfChanged: Bool = false) async {
        let previousSnapshot = snapshot, previousConnection = connection
        let previousMessage = message
        do {
            let currentSnapshot = try await runtime.pairingSnapshot()
            guard !Task.isCancelled else { return }
            snapshot = currentSnapshot
            if storagePeerID != snapshot?.remoteDeviceID {
                storageTask?.cancel(); storageTask = nil; storageLoading = false
                storage = nil; storageMessage = nil; storageAttemptAt = .distantPast
                storagePeerID = snapshot?.remoteDeviceID
                if let peer = storagePeerID, let data = defaults?.data(forKey: storageKey),
                   let stored = try? JSONDecoder().decode(StoredStorage.self, from: data), stored.peer == peer,
                   (try? stored.snapshot.validate()) != nil {
                    storage = stored.snapshot
                }
            }
            // Pairing and cached measurements are local; show them before live work.
            if loading { loading = false; render() }
            connection = await runtime.connectionStatus()
            cache = try await runtime.cachePresentation()
            (imageFormat, videoFormat) = try await runtime.photoExportFormats()
        } catch { message = error.localizedDescription; messageIsError = true }
        guard !Task.isCancelled else { return }
        let wasLoading = loading
        loading = false
        if connection == .offline || connection == .notPaired {
            storageTask?.cancel(); storageTask = nil; storageLoading = false
            storageAttemptAt = .distantPast
        }
        if !onlyIfChanged || wasLoading || snapshot != previousSnapshot || connection != previousConnection || message != previousMessage { render() }
        if isPaired, connection == .connected || connection == .syncing { loadStorage() }
    }
    private func loadStorage(force: Bool = false) {
        guard storageTask == nil, force || Date().timeIntervalSince(storageAttemptAt) >= 30 else { return }
        guard connection == .connected || connection == .syncing else { return }
        storageAttemptAt = Date(); storageLoading = true; storageMessage = nil
        let peerID = snapshot?.remoteDeviceID
        storageTask = Task { [weak self, runtime] in
            let result: Result<LunaMacStorageSnapshot, Error>
            do { result = .success(try await runtime.macStorage(refresh: force)) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, let self, self.snapshot?.remoteDeviceID == peerID else { return }
            self.storageLoading = false; self.storageTask = nil
            switch result {
            case .success(let value):
                self.storage = value
                if let peerID, let data = try? JSONEncoder().encode(StoredStorage(peer: peerID, snapshot: value)) {
                    self.defaults?.set(data, forKey: self.storageKey)
                }
            case .failure(let error): self.storageMessage = error.localizedDescription
            }
            self.render()
        }
        render()
    }
    private func render() {
        title = isDemo ? "Demo Mac" : "Luna Mac"
        var progress = UIContentUnavailableConfiguration.loading()
        progress.text = "Loading…"
        contentUnavailableConfiguration = loading ? progress : nil
        code.isEnabled = operation == nil
        tableView.tableHeaderView = loading ? nil : (isPaired ? (onContinue == nil ? nil : connectedHeader()) : setupHeader())
        tableView.reloadData()
        view.setNeedsLayout()
    }
    private func connectedHeader() -> UIView {
        let title = label("Already connected", style: .title2, color: .label)
        title.font = .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
        title.accessibilityIdentifier = "luna.mac.already-connected"
        let stack = UIStackView(arrangedSubviews: [title])
        if onContinue != nil {
            let button = UIButton(type: .system)
            var configuration: UIButton.Configuration
            if #available(iOS 26.0, *) { configuration = .prominentGlass() }
            else { configuration = .filled() }
            configuration.title = "Continue to " + client.title
            button.configuration = configuration
            button.accessibilityIdentifier = "luna.mac.continue"
            button.addAction(UIAction { [weak self] _ in self?.onContinue?() }, for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
        }
        return header(stack)
    }
    private func header(_ stack: UIStackView) -> UIView {
        stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView(); container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        ])
        return container
    }
    private func settingsSection(_ section: Int) -> Int {
        if section == 0 { return 0 }
        if section == 1 { return 5 } // Mac storage appears for every client.
        return hasVaultOptions ? section - 1 : 4
    }
    private func setupHeader() -> UIView {
        let symbol = UIImageView(image: UIImage(systemName: "laptopcomputer.and.iphone"))
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 52, weight: .light)
        symbol.tintColor = .tintColor
        symbol.contentMode = .scaleAspectFit
        symbol.isAccessibilityElement = false
        let title = label("Connect to Your Mac", style: .title2, color: .label)
        title.font = .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
        title.textAlignment = .center
        let subtitle = label("Get your pairing code from Luna Mac.", style: .body, color: .secondaryLabel)
        subtitle.textAlignment = .center
        let intro = UIStackView(arrangedSubviews: [symbol, title, subtitle]); intro.axis = .vertical; intro.spacing = 12
        return header(intro)
    }
    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel(); label.text = text; label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true; label.numberOfLines = 0; label.textColor = color
        return label
    }
    public func textFieldShouldReturn(_ textField: UITextField) -> Bool { pair(); return true }
    @objc private func dismissKeyboard() { view.endEditing(true) }
    @objc private func codeChanged() {
        guard !isPaired, let cell = tableView.cellForRow(at: IndexPath(row: 1, section: 0)) else { return }
        configurePairCell(cell)
    }
    public override func numberOfSections(in tableView: UITableView) -> Int {
        guard !loading else { return 0 }
        if !isPaired { return (needsNetworkSettings || onTryDemo != nil) ? 2 : 1 }
        return additionalSection + (additionalSettings.isEmpty ? 0 : 1)
    }
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if !isPaired {
            if section == 0 { return 2 }
            return (needsNetworkSettings ? 1 : 0) + (onTryDemo != nil ? 1 : 0)
        }
        if section == additionalSection { return additionalSettings.count }
        let section = settingsSection(section)
        if section == 5 { return max(1, storage?.volumes.count ?? 0) + 1 }
        if section == 4 && isDemo { return 0 }
        return section == 0 ? 3 : (section == 1 || section == 3 ? 2 : 1)
    }
    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if !isPaired { return section == 0 ? "Pairing Code" : nil }
        if section == additionalSection { return nil }
        return ["Connection", "On This iPhone", "Search", "Photos Export", "", "Mac Disk Usage"][settingsSection(section)]
    }
    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if !isPaired {
            if section == 0 { return message ?? "Turn on iCloud Passwords & Keychain to use an existing connection." }
            if needsNetworkSettings { return "Enable Local Network access for this app, then try again." }
            return "Explore Vault with sample files."
        }
        if section == additionalSection { return nil }
        switch settingsSection(section) {
        case 0:
            if isDemo { return message ?? "Demo files and changes are discarded when you exit." }
            return message ?? (connection == .offline ? "Open Luna Mac and check your network." : "Use iCloud Passwords & Keychain to connect your other devices.")
        case 5:
            guard let storage else { return nil }
            let updated = "Updated \(storage.measuredAt.formatted(date: .abbreviated, time: .shortened)). Storage sizes are estimates."
            return [updated, storageMessage].compactMap { $0 }.joined(separator: "\n")
        case 1: return "Removing local copies frees space on this iPhone. Files on your Mac and pending transfers are kept."
        case 2: return "Missing files in search results? Try rebuilding search."
        case 3: return "Original keeps photos and videos in their existing format."
        default: return nil
        }
    }
    public override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard let footer = view as? UITableViewHeaderFooterView else { return }
        footer.textLabel?.textColor = section == 0 && messageIsError ? .systemRed : .secondaryLabel
        footer.accessibilityIdentifier = section == 0 ? "vault.mac.status" : nil
        if section == 0, message != nil { footer.accessibilityTraits.insert(.updatesFrequently) }
        else { footer.accessibilityTraits.remove(.updatesFrequently) }
    }
    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        content.imageProperties.tintColor = .tintColor
        if !isPaired {
            if indexPath.section == 1 {
                if needsNetworkSettings && indexPath.row == 0 {
                    content.text = "Open iPhone Settings"; content.image = UIImage(systemName: "gearshape")
                } else {
                    content.text = "Try Demo"
                    content.image = UIImage(systemName: "desktopcomputer")
                    cell.accessibilityIdentifier = "vault.mac.try-demo"
                    cell.accessoryType = .disclosureIndicator
                }
            } else if indexPath.row == 0 {
                cell.contentView.addSubview(code); code.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    code.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    code.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    code.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 14),
                    code.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -14)
                ])
                cell.selectionStyle = .none
                return cell
            } else { configurePairCell(cell); return cell }
        } else {
            if indexPath.section == additionalSection {
                content.text = additionalSettings[indexPath.row].0
                cell.contentConfiguration = content; cell.accessoryType = .disclosureIndicator
                return cell
            }
            if settingsSection(indexPath.section) == 5 { return storageCell(at: indexPath) }
            switch (settingsSection(indexPath.section), indexPath.row) {
            case (0, 0):
                content.text = snapshot?.remoteName ?? "My Mac"
                content.secondaryText = connection == .syncing ? "Syncing files…" : connection.rawValue
                content.image = UIImage(systemName: "desktopcomputer")
                cell.selectionStyle = .none
            case (0, 1): content.text = "Reconnect"; content.image = UIImage(systemName: "arrow.clockwise")
            case (0, 2):
                content.text = isDemo ? "Exit Demo" : "Update Connection"
                content.image = UIImage(systemName: isDemo ? "rectangle.portrait.and.arrow.right" : "link")
                cell.accessoryType = .disclosureIndicator
            case (1, 0):
                content.text = "Local Files"
                content.secondaryText = cache.map { "\($0.fileCount) files · \(ByteCountFormatter.string(fromByteCount: $0.usedBytes, countStyle: .file))" }
                content.image = UIImage(systemName: "internaldrive")
                cell.selectionStyle = .none
            case (1, 1): content.text = "Remove Local Copies"; content.image = UIImage(systemName: "arrow.down.circle")
            case (2, _): content.text = "Rebuild Search Index"; content.image = UIImage(systemName: "magnifyingglass")
            case (3, 0):
                content.text = "Images"; content.secondaryText = imageFormat.title
                content.image = UIImage(systemName: "photo"); cell.accessoryType = .disclosureIndicator
            case (3, 1):
                content.text = "Videos"; content.secondaryText = videoFormat.title
                content.image = UIImage(systemName: "video"); cell.accessoryType = .disclosureIndicator
            default:
                content.text = "Disconnect All Luna Apps"; content.textProperties.color = .systemRed
                content.image = UIImage(systemName: "eject"); content.imageProperties.tintColor = .systemRed
            }
        }
        if cell.selectionStyle != .none {
            cell.isUserInteractionEnabled = operation == nil
            if operation != nil { content.textProperties.color = .tertiaryLabel }
        }
        cell.contentConfiguration = content
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = [content.text, content.secondaryText].compactMap { $0 }.joined(separator: ", ")
        if cell.selectionStyle != .none { cell.accessibilityTraits = .button }
        return cell
    }
    private func storageCell(at indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let count = max(1, storage?.volumes.count ?? 0)
        if indexPath.row == count {
            var content = cell.defaultContentConfiguration()
            let canRefresh = connection == .connected || connection == .syncing
            content.text = storageLoading ? "Measuring Storage…" : "Refresh Disk Usage"
            content.image = UIImage(systemName: "arrow.clockwise")
            content.textProperties.color = storageLoading || !canRefresh ? .secondaryLabel : .tintColor
            cell.contentConfiguration = content
            cell.isUserInteractionEnabled = !storageLoading && canRefresh
            cell.accessibilityIdentifier = "luna.mac.storage.refresh"
            cell.accessibilityTraits = .button
        } else if let volume = storage?.volumes[indexPath.row] {
            let usage = LunaMacStorageView(volume: volume)
            usage.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(usage)
            NSLayoutConstraint.activate([
                usage.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                usage.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
                usage.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                usage.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor)
            ])
            cell.selectionStyle = .none
        } else {
            var content = cell.defaultContentConfiguration()
            content.text = storageLoading ? "Measuring Mac Storage…" : "Mac Storage Unavailable"
            content.secondaryText = storageMessage ?? (storageLoading ? "Checking disk space on your Mac." : "Connect to your Mac to see disk usage.")
            content.textProperties.numberOfLines = 0; content.secondaryTextProperties.numberOfLines = 0
            content.image = UIImage(systemName: "internaldrive")
            cell.contentConfiguration = content; cell.selectionStyle = .none
            cell.accessibilityIdentifier = "luna.mac.storage.status"
        }
        return cell
    }
    private func configurePairCell(_ cell: UITableViewCell) {
        let enabled = operation == nil && !(code.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) { configuration = .prominentGlass() }
        else { configuration = .filled() }
        configuration.title = operation == nil ? "Connect Mac" : "Connecting…"
        configuration.cornerStyle = .capsule
        configuration.showsActivityIndicator = operation != nil
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20)
        connectButton.configuration = configuration
        connectButton.isEnabled = enabled
        connectButton.accessibilityIdentifier = "vault.mac.pair"
        connectButton.accessibilityHint = "Approve your Luna apps in Luna Mac on your Mac"
        if connectButton.superview !== cell.contentView {
            connectButton.removeFromSuperview()
            connectButton.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(connectButton)
            connectButton.addAction(UIAction(identifier: .init("vault.connect")) { [weak self] _ in self?.pair() }, for: .primaryActionTriggered)
            NSLayoutConstraint.activate([
                connectButton.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                connectButton.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                connectButton.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                connectButton.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
                connectButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
        }
        cell.selectionStyle = .none
        cell.backgroundConfiguration = .clear()
        cell.isAccessibilityElement = false
    }

    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard operation == nil else { return }
        if !isPaired {
            if indexPath.section == 0 {
                if indexPath.row == 1 { pair() }
            } else if needsNetworkSettings && indexPath.row == 0 {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } else if let onTryDemo {
                dismissKeyboard()
                run(message: "Opening demo…") {
                    try await onTryDemo()
                    return nil
                }
            }
            return
        }
        if indexPath.section == additionalSection {
            navigationController?.pushViewController(additionalSettings[indexPath.row].1(), animated: true); return
        }
        switch (settingsSection(indexPath.section), indexPath.row) {
        case (5, _): loadStorage(force: true)
        case (0, 1): run(message: "Connecting…") { [runtime] in
            await runtime.refresh()
            return await runtime.connectionStatus() == .connected ? "Your Mac is connected." : "Your Mac is still offline. Keep Luna Mac open. If you’re away from home, connect both devices to Tailscale."
        }
        case (0, 2):
            if let onExitDemo { onExitDemo(); return }
            navigationController?.pushViewController(LunaMacConnectionViewController(
                services: runtime, prefilledCode: "", client: client, pairingHandler: pairingHandler), animated: true)
        case (1, 1):
            confirm(title: "Remove Local Files?", message: "Files on your Mac and pending transfers will be kept. You’ll need a connection to transfer other files again.", action: "Remove Local Copies") { [weak self] in
                guard let self else { return }
                run(message: "Removing local copies…") { [runtime] in try await runtime.clearCache(); return "Local copies removed." }
            }
        case (2, _): run(message: "Rebuilding search index…") { [runtime] in try await runtime.rebuildIndex(); return "Search index is up to date." }
        case (3, 0): chooseImageFormat(from: indexPath)
        case (3, 1): chooseVideoFormat(from: indexPath)
        case (4, _):
            confirm(title: "Disconnect All Luna Apps?", message: "This disconnects Vault, Music, and Code on all devices sharing your iCloud Passwords & Keychain. Files stay on your Mac. You can reconnect with a new pairing code.", action: "Disconnect") { [weak self] in
                guard let self else { return }
                run(message: "Disconnecting…") { [runtime] in try await runtime.removePairing(); return "Mac disconnected." }
            }
        default: break
        }
    }
    private func chooseImageFormat(from indexPath: IndexPath) {
        let sheet = UIAlertController(title: "Image Export Format", message: nil, preferredStyle: .actionSheet)
        for format in VaultPhotoImageFormat.allCases {
            sheet.addAction(UIAlertAction(title: format.title, style: .default) { [weak self, runtime] _ in
                self?.run(message: "Saving image format…") {
                    try await runtime.setPhotoImageFormat(format)
                    return "Images will export as \(format.title)."
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = tableView.rectForRow(at: indexPath)
        present(sheet, animated: true)
    }
    private func chooseVideoFormat(from indexPath: IndexPath) {
        let sheet = UIAlertController(title: "Video Export Format", message: nil, preferredStyle: .actionSheet)
        for format in VaultPhotoVideoFormat.allCases {
            sheet.addAction(UIAlertAction(title: format.title, style: .default) { [weak self, runtime] _ in
                self?.run(message: "Saving video format…") {
                    try await runtime.setPhotoVideoFormat(format)
                    return "Videos will export as \(format.title)."
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = tableView.rectForRow(at: indexPath)
        present(sheet, animated: true)
    }
    private func confirm(title: String, message: String, action: String, handler: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .destructive) { _ in handler() })
        present(alert, animated: true)
    }
    private func pair() {
        let input = (code.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard operation == nil, !input.isEmpty else { return }
        dismissKeyboard()
        run(message: "Allow Local Network access if asked, then approve this iPhone on your Mac.", returnToFiles: true) { [pairingHandler] in
            try await pairingHandler(input)
            return "Your Mac is connected."
        }
    }
    private func run(message: String, returnToFiles: Bool = false, work: @escaping () async throws -> String?) {
        guard operation == nil else { return }
        self.message = message; messageIsError = false; needsNetworkSettings = false
        operation = Task { [weak self] in
            do {
                let result = try await work()
                guard let self else { return }
                self.message = result
                if returnToFiles {
                    wantsPairing = false
                    code.text = nil
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                guard let self else { return }
                self.message = error.localizedDescription
                messageIsError = true
                // Only offer network settings for permission failures, not invalid codes.
                let description = error.localizedDescription.lowercased()
                needsNetworkSettings = description.contains("local network") || description.contains("permission")
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            guard let self else { return }
            operation = nil
            await loadStatus()
            UIAccessibility.post(notification: .announcement, argument: self.message)
            if returnToFiles && !messageIsError && onContinue == nil { navigationController?.popToRootViewController(animated: true) }
        }
        render()
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// Compatibility for existing Vault callers and test fixtures.
public typealias VaultConnectedSettingsViewController = LunaMacConnectionViewController
