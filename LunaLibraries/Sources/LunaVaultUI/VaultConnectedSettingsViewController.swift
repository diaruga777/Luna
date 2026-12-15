import UIKit
import VisionKit
import AVFoundation
import LunaVaultStore
import LunaVaultBEP

enum LunaMacDownload {
    static let url = URL(string: "https://github.com/diaruga777/Luna/releases/latest/download/Luna-Mac.dmg")!
}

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
    private let pairingHandler: (String, VaultNetworkSelection) async throws -> Void
    private var network: VaultNetworkSelection = .syncthingPublic
    private let methods: [VaultNetworkSelection] = [.syncthingPublic, .irohOnly, .tailscaleOnly]
    private let code = UITextField()
    private var canScan: Bool {
        guard hasVaultOptions, DataScannerViewController.isSupported else { return false }
        return AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined || DataScannerViewController.isAvailable
    }
    private var hasCode: Bool {
        !(code.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private let hasPrefilledCode: Bool

    private let paste = UIPasteControl(configuration: {
        let config = UIPasteControl.Configuration()
        config.displayMode = .labelOnly
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .clear
        config.baseForegroundColor = .tintColor
        return config
    }())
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
        self.init(services: runtime, prefilledCode: prefilledCode, client: client, pairingHandler: { try await runtime.pair(code: $0, network: $1) })
    }
    public init(services: any VaultPresentationProviding, prefilledCode: String? = nil, client: LunaMacClient = .vault, defaults: UserDefaults? = .standard,
                pairingHandler: @escaping (String, VaultNetworkSelection) async throws -> Void) {
        hasPrefilledCode = prefilledCode?.isEmpty == false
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
        code.placeholder = "Pairing code"
        paste.target = code
        connectButton.accessibilityIdentifier = "vault.mac.pair"
        connectButton.addAction(UIAction { [weak self] _ in self?.connectOrScan() }, for: .primaryActionTriggered)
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
            if hasVaultOptions, isPaired, operation == nil, !messageIsError, let onContinue {
                onContinue()
                return
            }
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
        title = isDemo ? "Demo Mac" : (isPaired || !hasVaultOptions ? "Luna Mac" : nil)
        var progress = UIContentUnavailableConfiguration.loading()
        progress.text = "Loading…"
        contentUnavailableConfiguration = loading ? progress : nil
        navigationItem.rightBarButtonItem?.isEnabled = operation == nil
        code.isEnabled = operation == nil
        paste.isUserInteractionEnabled = operation == nil
        if loading {
            tableView.tableHeaderView = nil
        } else if isPaired {
            tableView.tableHeaderView = onContinue == nil
                ? header(UIStackView(arrangedSubviews: [downloadControls()]))
                : connectedHeader()
        } else {
            tableView.tableHeaderView = setupHeader()
        }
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
        stack.addArrangedSubview(downloadControls())
        return header(stack)
    }
    private func downloadControls() -> UIView {
        let download = UIButton(type: .system)
        download.tintColor = .label
        var configuration = UIButton.Configuration.filled()
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .secondarySystemFill
        configuration.title = "get Luna Mac"
        if let mark = UIImage(named: "GitHub", in: .module, compatibleWith: nil) {
            let size = CGSize(width: 20, height: 20)
            configuration.image = UIGraphicsImageRenderer(size: size).image { _ in
                mark.draw(in: CGRect(origin: .zero, size: size))
            }.withRenderingMode(.alwaysTemplate)
        }
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        download.configuration = configuration
        download.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        download.accessibilityIdentifier = "luna.mac.download"
        download.addAction(UIAction { _ in UIApplication.shared.open(LunaMacDownload.url) }, for: .primaryActionTriggered)

        let share = UIButton(type: .system)
        share.tintColor = .label
        var shareConfiguration = UIButton.Configuration.filled()
        shareConfiguration.baseForegroundColor = .label
        shareConfiguration.background.backgroundColor = .secondarySystemFill
        shareConfiguration.image = UIImage(systemName: "square.and.arrow.up",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
        shareConfiguration.cornerStyle = .capsule
        share.configuration = shareConfiguration
        NSLayoutConstraint.activate([
            share.widthAnchor.constraint(equalToConstant: 44),
            share.heightAnchor.constraint(equalToConstant: 44)
        ])
        share.accessibilityLabel = "Share Luna Mac download"
        share.accessibilityIdentifier = "luna.mac.download.share"
        share.addAction(UIAction { [weak self, weak share] _ in
            guard let self, let share else { return }
            let sheet = UIActivityViewController(activityItems: [LunaMacDownload.url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = share
            sheet.popoverPresentationController?.sourceRect = share.bounds
            self.present(sheet, animated: true)
        }, for: .primaryActionTriggered)
        let controls = UIStackView(arrangedSubviews: [download, share])
        controls.axis = .horizontal
        controls.alignment = .center
        controls.spacing = 8
        controls.distribution = .fill
        share.setContentHuggingPriority(.required, for: .horizontal)
        share.setContentCompressionResistancePriority(.required, for: .horizontal)
        return controls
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
        let intro = UIStackView(arrangedSubviews: [symbol, title])
        intro.axis = .vertical
        intro.spacing = 12
        if !hasPrefilledCode || !hasCode {
            let instruction = canScan ? "Scan the code in Luna Mac, or paste it below." : "Copy the pairing code from Luna Mac and paste it below."
            let subtitle = label(instruction, style: .body, color: .secondaryLabel)
            subtitle.textAlignment = .center
            intro.addArrangedSubview(subtitle)
        }
        if hasVaultOptions {
            let control = UISegmentedControl(items: methods.map(\.title))
            control.selectedSegmentIndex = methods.firstIndex(of: network) ?? 0
            control.isEnabled = operation == nil
            control.accessibilityIdentifier = "vault.mac.connection-method"
            control.addTarget(self, action: #selector(changeMethod(_:)), for: .valueChanged)
            if let last = intro.arrangedSubviews.last { intro.setCustomSpacing(24, after: last) }
            intro.addArrangedSubview(control)
            if network == .tailscaleOnly || network == .irohOnly {
                let hint = network == .tailscaleOnly ? "Connect both devices to the same Tailscale network." : "Iroh is built into Luna on both devices."
                let detail = label(hint, style: .footnote, color: .secondaryLabel)
                detail.textAlignment = .center
                intro.addArrangedSubview(detail)
            }
        }
        if !hasPrefilledCode || messageIsError || !hasCode {
            intro.addArrangedSubview(codeEntry())
        }
        configurePairButton()
        intro.addArrangedSubview(connectButton)
        if let message {
            let status = label(message, style: .footnote, color: messageIsError ? .systemRed : .secondaryLabel)
            status.textAlignment = .center
            status.accessibilityIdentifier = "vault.mac.status"
            intro.addArrangedSubview(status)
        }
        if let onTryDemo {
            let demo = UIButton(type: .system)
            demo.configuration = .plain()
            demo.configuration?.title = "Try Demo"
            demo.isEnabled = operation == nil
            demo.accessibilityIdentifier = "vault.mac.try-demo"
            demo.addAction(UIAction { [weak self] _ in
                self?.dismissKeyboard()
                self?.run(message: "Opening demo…") { try await onTryDemo(); return nil }
            }, for: .primaryActionTriggered)
            intro.addArrangedSubview(demo)
        }
        intro.addArrangedSubview(downloadControls())
        return header(intro)
    }
    private func codeEntry() -> UIView {
        let input = UIStackView(arrangedSubviews: [code, paste])
        input.alignment = .center
        input.spacing = 8
        input.isLayoutMarginsRelativeArrangement = true
        input.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 4, trailing: 6)
        input.backgroundColor = .secondarySystemGroupedBackground
        input.layer.cornerRadius = 16
        input.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        paste.setContentHuggingPriority(.required, for: .horizontal)
        paste.setContentCompressionResistancePriority(.required, for: .horizontal)
        return input
    }
    @objc private func changeMethod(_ control: UISegmentedControl) {
        network = methods[control.selectedSegmentIndex]
        message = nil
        messageIsError = false
        needsNetworkSettings = false
        render()
    }
    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel(); label.text = text; label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true; label.numberOfLines = 0; label.textColor = color
        return label
    }
    public func textFieldShouldReturn(_ textField: UITextField) -> Bool { pair(); return true }
    @objc private func dismissKeyboard() { view.endEditing(true) }
    @objc private func codeChanged() {
        configurePairButton()
    }
    public override func numberOfSections(in tableView: UITableView) -> Int {
        guard !loading else { return 0 }
        if !isPaired { return 1 }
        return additionalSection + (additionalSettings.isEmpty ? 0 : 1)
    }
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if !isPaired {
            return needsNetworkSettings ? 1 : 0
        }
        if section == additionalSection { return additionalSettings.count }
        let section = settingsSection(section)
        if section == 5 { return max(1, storage?.volumes.count ?? 0) + 1 }
        if section == 4 && isDemo { return 0 }
        return section == 0 ? 3 : (section == 1 || section == 3 ? 2 : 1)
    }
    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if !isPaired { return nil }
        if section == additionalSection { return nil }
        return ["Connection", "On This iPhone", "Search", "Photos Export", "", "Mac Disk Usage"][settingsSection(section)]
    }
    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if !isPaired { return nil }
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
            content.text = "Open Settings"
            content.image = UIImage(systemName: "gearshape")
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
                usage.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                usage.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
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
    private func configurePairButton() {
        let scan = !hasCode && canScan
        let enabled = operation == nil && (hasCode || scan)
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) { configuration = .prominentGlass() }
        else { configuration = .filled() }
        configuration.title = operation == nil ? (scan ? "Scan Code" : "Connect") : "Connecting…"
        configuration.image = scan && operation == nil ? UIImage(systemName: "qrcode.viewfinder") : nil
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        configuration.showsActivityIndicator = operation != nil
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20)
        connectButton.configuration = configuration
        connectButton.isEnabled = enabled
    }

    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard operation == nil else { return }
        if !isPaired {
            if needsNetworkSettings && indexPath.row == 0 {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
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
            return await runtime.connectionStatus() == .connected ? "Your Mac is connected." : "Your Mac is offline. Open Luna Mac and try again."
        }
        case (0, 2):
            if let onExitDemo { onExitDemo(); return }
            let setup = LunaMacConnectionViewController(services: runtime, prefilledCode: "", client: client,
                                                        pairingHandler: pairingHandler)
            if let network = snapshot?.network, methods.contains(network) { setup.network = network }
            navigationController?.pushViewController(setup, animated: true)
        case (1, 1):
            confirm(title: "Remove Local Files?", message: "Files on your Mac and pending transfers will be kept. You’ll need a connection to transfer other files again.", action: "Remove Local Copies") { [weak self] in
                guard let self else { return }
                run(message: "Removing local copies…") { [runtime] in try await runtime.clearCache(); return "Local copies removed." }
            }
        case (2, _): run(message: "Rebuilding search index…") { [runtime] in try await runtime.rebuildIndex(); return "Search index is up to date." }
        case (3, 0): chooseImageFormat(from: indexPath)
        case (3, 1): chooseVideoFormat(from: indexPath)
        case (4, _):
            confirm(title: "Disconnect All Luna Apps?", message: "This disconnects Vault and Music on all devices sharing your iCloud Passwords & Keychain. Files stay on your Mac. You can reconnect with a new pairing code.", action: "Disconnect") { [weak self] in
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
    private func connectOrScan() {
        guard operation == nil else { return }
        if hasCode { pair(); return }
        guard canScan else { return }
        dismissKeyboard()
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard viewIfLoaded?.window != nil, navigationController?.topViewController === self,
                      presentedViewController == nil else { return }
                if granted { showScanner() } else { render() }
            }
        } else { showScanner() }
    }

    private func showScanner() {
        guard DataScannerViewController.isAvailable else { render(); return }
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = self
        scanner.title = "Scan Mac Code"
        scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak scanner] _ in scanner?.dismiss(animated: true) })
        present(UINavigationController(rootViewController: scanner), animated: true) { [weak self] in
            do { try scanner.startScanning() }
            catch { self?.scannerUnavailable(scanner) }
        }
    }

    private func scannerUnavailable(_ scanner: DataScannerViewController) {
        scanner.stopScanning()
        scanner.dismiss(animated: true) { [weak self] in
            self?.message = "Camera unavailable. Paste the pairing code from Luna Mac."
            self?.render()
        }
    }

    private func pair() {
        let input = (code.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard operation == nil, !input.isEmpty else { return }
        dismissKeyboard()
        wantsPairing = true
        run(message: "Approve the connection on your Mac.", returnToFiles: true) { [pairingHandler, network] in
            try await pairingHandler(input, network)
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
                needsNetworkSettings = error as? VaultTransportError == .localNetworkDenied
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            guard let self else { return }
            operation = nil
            if returnToFiles, !messageIsError, hasVaultOptions, let onContinue {
                onContinue()
                return
            }
            await loadStatus()
            UIAccessibility.post(notification: .announcement, argument: self.message)
            if returnToFiles && !messageIsError && onContinue == nil { navigationController?.popToRootViewController(animated: true) }
        }
        render()
    }
}

extension LunaMacConnectionViewController: DataScannerViewControllerDelegate {
    public func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                            allItems: [RecognizedItem]) {
        guard dataScanner.isScanning else { return }
        for case .barcode(let barcode) in addedItems {
            guard let text = barcode.payloadStringValue, let url = URL(string: text),
                  ["luna-vault", "lunavault"].contains(url.scheme ?? ""), url.host == "pair",
                  (try? VaultPairingCode(string: text)) != nil else { continue }
            dataScanner.stopScanning()
            code.text = text
            dataScanner.dismiss(animated: true) { [weak self] in self?.pair() }
            return
        }
    }

    public func dataScanner(_ dataScanner: DataScannerViewController,
                            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        scannerUnavailable(dataScanner)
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
