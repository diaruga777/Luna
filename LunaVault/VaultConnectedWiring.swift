import LunaAppConfig
import BackgroundTasks
import UIKit
import UniformTypeIdentifiers
import LunaVaultBEP
import LunaVaultMacPeer
import LunaVaultStore
import LunaVaultTailscale
import LunaVaultUI

@MainActor enum VaultConnectedWiring {
    private static var runtime: VaultConnectedRuntime?
    private static var commands: VaultMacCommandClient?
    private static var commandWaits = 0
    private static var commandIdleTask: Task<Void, Never>?
    private static var pendingJob: UUID?
    private static weak var commandHome: VaultCommandHomeViewController?
    private static weak var tabs: UITabBarController?
    private static weak var launch: LunaMacLaunchViewController?
    private static var initializationError: Error?
    private static var foregroundTask: Task<Void, Never>?
    private static var presenter: VaultConnectedFilePresenter?
    private static var transfers: VaultTransferController?
    private static var incomingQueue: VaultIncomingQueue?
    private static weak var home: VaultSyncthingHomeViewController?
    private static let demoWorkspace = FileManager.default.temporaryDirectory.appendingPathComponent("VaultDemos", isDirectory: true)
    private static var demo: (runtime: VaultConnectedRuntime, transfers: VaultTransferController, commands: VaultMacCommandClient)?
    private static weak var demoCommandHome: VaultCommandHomeViewController?
    private static weak var demoTabs: UITabBarController?
    private static weak var demoHome: VaultSyncthingHomeViewController?

    static func install() {
        // A previous process may have exited without closing its demo. Clean
        // up only before opening any runtime, when no demo database is in use.
        if runtime == nil { try? FileManager.default.removeItem(at: demoWorkspace) }
        do {
            let store = try VaultFolderStore.production()
            let connectedRuntime = try LunaMacConnection.makeRuntime(client: .vault, store: store)
            let queue = try VaultIncomingQueue.production()
            runtime = connectedRuntime
            commands = try? VaultMacCommandClient(runtime: connectedRuntime, shell: VaultShellBridge.shell)
            initializationError = nil
            incomingQueue = queue
            transfers = VaultTransferController(runtime: connectedRuntime, queue: queue,
                bundleID: Bundle.main.bundleIdentifier ?? "com.hsanabria.luna.vault")
        } catch { initializationError = error }
    }

    static func intentRuntime() throws -> VaultConnectedRuntime {
        if runtime == nil { install() }
        guard let runtime else { throw initializationError ?? VaultIntentError.unpaired }
        return runtime
    }
    static func resumeIntentTransfers() { transfers?.start() }

    static func commandClient() throws -> VaultMacCommandClient {
        if let demo { return demo.commands }
        let runtime = try intentRuntime()
        if commands == nil { commands = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell) }
        guard let commands else { throw VaultMacCommand.Failure("Vault couldn’t open its command history.") }
        return commands
    }

    static func openCommand(_ id: UUID) {
        pendingJob = id
        launch?.showVaultContent()
        routeCommand()
    }

    private static func routeCommand() {
        guard let id = pendingJob else { return }
        let targetTabs = demo == nil ? tabs : demoTabs
        let targetHome = demo == nil ? commandHome : demoCommandHome
        guard let targetTabs, let targetHome, demo != nil || launch?.isShowingContent == true else { return }
        pendingJob = nil
        targetTabs.selectedIndex = 1
        targetHome.showJob(id)
    }

    static func beginCommandWait() {
        commandIdleTask?.cancel()
        commandIdleTask = nil
        commandWaits += 1
    }

    static func endCommandWait() {
        commandWaits -= 1
        guard commandWaits == 0, UIApplication.shared.applicationState == .background else { return }
        // Shortcuts can invoke more actions in this process immediately after
        // a result. Give the next action a chance to reuse the paired socket.
        commandIdleTask = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            commandIdleTask = nil
            if UIApplication.shared.applicationState == .background { stopWhenIdle() }
        }
    }

    static func stopWhenIdle() {
        if commandWaits == 0, commandIdleTask == nil, transfers?.isRunning != true, presenter?.isReceiving != true, let runtime {
            Task { await runtime.stop() }
        }
    }

    static func makeRootViewController() -> UIViewController {
        guard let runtime, let transfers, let incomingQueue else {
            let controller = UIViewController(); controller.title = "Luna Vault"
            controller.view.backgroundColor = .systemBackground
            var unavailable = UIContentUnavailableConfiguration.empty()
            unavailable.image = UIImage(systemName: "externaldrive.badge.exclamationmark")
            unavailable.text = "Couldn’t Open Vault"
            unavailable.button.title = "Try Again"
            unavailable.buttonProperties.primaryAction = UIAction { [weak controller] _ in
                guard let window = controller?.view.window else { return }
                install()
                window.rootViewController = makeRootViewController()
            }
            controller.contentUnavailableConfiguration = unavailable
            return controller
        }
        let content = makeContent(runtime: runtime, transfers: transfers, queue: incomingQueue,
                                  commands: try? commandClient())
        let launch = LunaMacLaunchViewController(runtime: runtime, client: .vault, content: content)
        self.launch = launch
        launch.onTryDemo = { try await startDemo() }
        launch.onContentReady = { transfers.start(); home?.refresh(); routeCommand() }
        if pendingJob != nil { launch.showVaultContent() }
        applicationWillEnterForeground()
        return launch
    }

    private static func makeContent(runtime: VaultConnectedRuntime, transfers: VaultTransferController,
                                    queue: VaultIncomingQueue, commands: VaultMacCommandClient?,
                                    onExitDemo: (() -> Void)? = nil) -> UIViewController {
        let files = VaultConnectedFilePresenter(runtime: runtime, queue: queue, transfers: transfers)
        let root = VaultSyncthingHomeViewController(runtime: runtime,
            importHandler: { files.importFile() }, importFolderHandler: { files.importFolder() },
            importPhotosHandler: { files.importPhotos() }, importPhotoAlbumHandler: { files.importPhotoAlbum() },
            openHandler: { files.open($0) }, macOpenHandler: { files.open($0, macFile: true) },
            settingsController: { settingsController(runtime: runtime, onExitDemo: onExitDemo) })
        files.presenter = root
        transfers.didChange = { [weak root] in root?.refresh() }
        let filesNavigation = UINavigationController(rootViewController: root)
        filesNavigation.tabBarItem = UITabBarItem(title: "Files", image: UIImage(systemName: "folder"), tag: 0)
        let content = UITabBarController()
        content.viewControllers = [filesNavigation]
        if let commands {
            let terminal = VaultCommandHomeViewController(client: commands)
            let navigation = UINavigationController(rootViewController: terminal)
            navigation.navigationBar.prefersLargeTitles = true
            navigation.tabBarItem = terminal.tabBarItem
            content.viewControllers?.append(navigation)
            if onExitDemo == nil { commandHome = terminal }
            else { demoCommandHome = terminal; demoTabs = content }
        }
        if onExitDemo == nil {
            presenter = files
            home = root
            tabs = content
        } else {
            root.navigationItem.prompt = "Demo Mode"
            demoHome = root
        }
        return content
    }

    private static func startDemo() async throws {
        guard demo == nil, let launch, let runtime else { return }
        guard try await !runtime.pairingSnapshot().isPaired else {
            throw VaultMacBrowseError("This iPhone is already connected to a Mac.")
        }
        let peer = try VaultDemoMac(temporaryDirectory: demoWorkspace)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        try store.savePeer(VaultPeerRecord(deviceID: peer.macID, name: VaultDemoMac.name,
            manualAddresses: [VaultDemoMac.address], folderID: VaultDemoMac.folderID, lastConnectedAt: Date()))
        let preview = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID, demoFiles: true)
        let queue = try VaultIncomingQueue(rootURL: store.rootURL.appendingPathComponent("Incoming", isDirectory: true))
        let commands = try VaultMacCommandClient(runtime: preview, shell: VaultShellBridge.shell, demo: true)
        let transfers = VaultTransferController(runtime: preview, queue: queue, bundleID: nil)
        await preview.reconnect()
        guard await preview.connectionStatus() == .connected else {
            throw VaultMacBrowseError("Couldn’t open the demo Mac. Try again.")
        }
        try await peer.seedLocalFiles(at: preview.localFiles.root)
        try Task.checkCancellation()
        let content = makeContent(runtime: preview, transfers: transfers, queue: queue, commands: commands,
                                  onExitDemo: { endDemo() })
        demo = (preview, transfers, commands)
        launch.showDemo(content)
        foregroundTask?.cancel(); foregroundTask = nil
        applicationWillEnterForeground()
    }

    private static func endDemo() {
        guard let demo else { return }
        self.demo = nil
        demo.transfers.cancel()
        demoHome = nil
        demoCommandHome = nil
        demoTabs = nil
        launch?.closeDemo()
        foregroundTask?.cancel(); foregroundTask = nil
        Task {
            await demo.commands.closeLocalShell()
            await demo.runtime.stop()
        }
        applicationWillEnterForeground()
    }

    static func pairingController(code: String) -> LunaMacConnectionViewController? {
        endDemo()
        return runtime.map { settingsController(runtime: $0, prefilledCode: code) }
    }

    private static func settingsController(runtime: VaultConnectedRuntime, prefilledCode: String? = nil,
                                           onExitDemo: (() -> Void)? = nil) -> LunaMacConnectionViewController {
        let controller = LunaMacConnectionViewController(services: runtime, prefilledCode: prefilledCode,
            defaults: onExitDemo == nil ? .standard : nil) { code, network in
            try await runtime.pair(code: code, network: network)
            transfers?.start()
        }
        controller.onExitDemo = onExitDemo
        if onExitDemo == nil {
            if prefilledCode == nil { controller.onTryDemo = { try await startDemo() } }
            controller.additionalSettings = [("Automations", { AutomationSettingsViewController(app: .vault) })]
        }
        return controller
    }

    static func applicationWillEnterForeground() {
        commandIdleTask?.cancel()
        commandIdleTask = nil
        routeCommand()
        let activeTransfers = demo?.transfers ?? transfers
        let activeHome = demo == nil ? home : demoHome
        activeTransfers?.resumeFromUserOpen()
        guard foregroundTask == nil, let activeRuntime = demo?.runtime ?? runtime else { return }
        foregroundTask = Task { [weak activeHome] in
            while !Task.isCancelled {
                await activeRuntime.reconnect()
                guard !Task.isCancelled else { return }
                activeTransfers?.start()
                activeHome?.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }
    static func applicationDidEnterBackground() {
        foregroundTask?.cancel(); foregroundTask = nil
        stopWhenIdle()
    }
    static func handleSyncBackgroundTask(_ task: BGTask) {
        guard let transfers else { task.setTaskCompleted(success: false); return }
        transfers.handle(task)
    }
    static func handleMaintenanceBackgroundTask(_ task: BGTask, kind: VaultBackgroundTaskKind) {
        guard let runtime else { task.setTaskCompleted(success: false); return }
        let work = Task {
            do { try await runtime.rebuildIndex(); task.setTaskCompleted(success: !Task.isCancelled) }
            catch { task.setTaskCompleted(success: false) }
        }
        task.expirationHandler = { work.cancel() }
    }
}

@MainActor private final class VaultConnectedFilePresenter: NSObject, UIDocumentPickerDelegate {
    let runtime: VaultConnectedRuntime
    let queue: VaultIncomingQueue
    let transfers: VaultTransferController
    private let photos = VaultPhotoSelectionCoordinator()
    weak var presenter: VaultSyncthingHomeViewController?
    private var previewURL: URL?
    private weak var transferProgress: VaultTransferProgressViewController?
    private(set) var isReceiving = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var previousIdleTimerDisabled = false
    private var receiveExpired = false
    private var work: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private weak var progress: UIViewController?
    private var visiblePresenter: UIViewController? { presenter?.navigationController?.topViewController ?? presenter }
    init(runtime: VaultConnectedRuntime, queue: VaultIncomingQueue, transfers: VaultTransferController) {
        self.runtime = runtime; self.queue = queue; self.transfers = transfers
        super.init()
        photos.onExportStart = { [weak self] in self?.transfers.beginIntake() }
    }

    func importFile() {
        guard work == nil else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        visiblePresenter?.present(picker, animated: true)
    }
    func importFolder() {
        guard work == nil else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        visiblePresenter?.present(picker, animated: true)
    }
    func importPhotos() { presentPhotos(album: false) }
    func importPhotoAlbum() { presentPhotos(album: true) }

    private func presentPhotos(album: Bool) {
        guard let presenter = visiblePresenter else { return }
        do {
            let settings = try runtime.store.settings()
            photos.imageFormat = settings.photoImageFormat
            photos.videoFormat = settings.photoVideoFormat
        } catch { show(error, title: "Couldn’t Load Photo Settings"); return }
        let root = queue.rootURL.appendingPathComponent(".photo-export-" + UUID().uuidString, isDirectory: true)
        let completion: VaultPhotoSelectionCoordinator.Completion = { [weak self] result in
            guard let self else { return }
            Task {
                defer { self.transfers.endIntake(); try? FileManager.default.removeItem(at: root) }
                switch result {
                case .success(let files):
                    do {
                        let local = try await self.runtime.usesLocalFiles()
                        let localFiles = self.runtime.localFiles
                        try await Task.detached(priority: .userInitiated) { [queue = self.queue] in
                            for file in files {
                                if local {
                                    try localFiles.importItem(at: file.stagedURL, named: file.relativeName)
                                } else {
                                    try queue.enqueueFile(at: file.stagedURL, relativeName: file.relativeName,
                                                          isDirectory: file.isDirectory)
                                }
                            }
                        }.value
                        self.transfers.start()
                        self.presenter?.refresh()
                    } catch { self.show(error, title: "Photos Not Imported") }
                case .failure(let error):
                    if case VaultPhotoSelectionError.cancelled = error { break }
                    self.show(error, title: "Photos Not Imported")
                }
            }
        }
        if album { photos.presentAlbumPicker(from: presenter, destinationRootURL: root, completion: completion) }
        else { photos.presentItemPicker(from: presenter, destinationRootURL: root, completion: completion) }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Dismiss the picker before presenting progress or an error.
        controller.dismiss(animated: true) { [weak self] in self?.startImport(urls) }
    }
    private func startImport(_ urls: [URL]) {
        guard work == nil else { return }
        transfers.beginIntake()
        showProgress(title: "Queuing", filename: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")
        work = Task {
            do {
                let local = try await runtime.usesLocalFiles()
                let preparation = Task.detached(priority: .userInitiated) { [queue, localFiles = runtime.localFiles] in
                    for url in urls {
                        try Task.checkCancellation()
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        if local {
                            try localFiles.importItem(at: url, named: url.lastPathComponent.precomposedStringWithCanonicalMapping)
                            continue
                        }
                        let rootValues = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard rootValues.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
                        let isFolder = rootValues.isDirectory == true
                        if isFolder {
                            _ = try queue.enqueueDirectory(relativeName: url.lastPathComponent.precomposedStringWithCanonicalMapping)
                            let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                            while let file = enumerator?.nextObject() as? URL {
                                try Task.checkCancellation()
                                let relative = url.lastPathComponent + "/" + file.path.dropFirst(url.path.count + 1)
                                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                                if values.isSymbolicLink == true { enumerator?.skipDescendants(); continue }
                                if values.isDirectory == true {
                                    _ = try queue.enqueueDirectory(relativeName: relative.precomposedStringWithCanonicalMapping)
                                } else if values.isRegularFile == true {
                                    _ = try queue.enqueueFile(at: file, relativeName: relative.precomposedStringWithCanonicalMapping)
                                }
                            }
                        } else { _ = try queue.enqueueFile(at: url, relativeName: url.lastPathComponent.precomposedStringWithCanonicalMapping) }
                    }
                }
                try await withTaskCancellationHandler {
                    try await preparation.value
                    try Task.checkCancellation()
                } onCancel: { preparation.cancel() }
                await hideProgress()
                presenter?.refresh()
                UIAccessibility.post(notification: .announcement, argument: local ? "Imported" : "Queued for sync to your Mac")
            } catch {
                await hideProgress()
                presenter?.refresh()
                if !Task.isCancelled, !(error is CancellationError) { show(error, title: "Import Not Complete") }
            }
            transfers.endIntake()
            transfers.start()
            work = nil
        }
    }
    func open(_ name: String, macFile: Bool = false) {
        guard work == nil else { return }
        if !macFile {
            do {
                if let local = try runtime.localFileURL(named: name) {
                    let preview = VaultFilePreviewViewController(url: local) {}
                    visiblePresenter?.present(preview, animated: true)
                    return
                }
            } catch { show(error, title: "Couldn’t Open File"); return }
        }
        isReceiving = true
        receiveExpired = false
        previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Vault file transfer") { [weak self] in
            guard let self else { return }
            receiveExpired = true
            work?.cancel()
            endReceiving()
        }
        showProgress(title: "Transferring", filename: (name as NSString).lastPathComponent)
        work = Task {
            defer { endReceiving() }
            let report: VaultTransferProgressHandler = { [weak self] value in
                await self?.updateProgress(value)
            }
            var prepared: URL?
            do {
                if VaultVideoEpisodes.isVideo(name) {
                    let source = try await runtime.videoSource(named: name, macFile: macFile)
                    try Task.checkCancellation()
                    await hideProgress()
                    try Task.checkCancellation()
                    let player = VaultVideoPlayerViewController(source: source, history: VaultVideoHistory(store: runtime.store),
                        sourceProvider: { [runtime] in try await runtime.videoSource(named: $0, macFile: macFile) },
                        siblingsProvider: { [runtime] in try await runtime.videoSiblings(named: name, macFile: macFile) })
                    visiblePresenter?.present(player, animated: true)
                    work = nil
                    return
                }
                if macFile {
                    let target = try await runtime.macFileURL(path: name, progress: report)
                    prepared = target
                    try Task.checkCancellation()
                    await hideProgress()
                    try Task.checkCancellation()
                    removePreview(); previewURL = target
                    let preview = VaultFilePreviewViewController(url: target) { [weak self] in self?.removePreview() }
                    visiblePresenter?.present(preview, animated: true)
                    work = nil
                    return
                }
                let source = try await runtime.fileURL(named: name, progress: report)
                try Task.checkCancellation()
                // Quick Look needs the original extension; the durable cache uses
                // hashed filenames. A hard link preserves the complete downloaded
                // file without copying gigabytes into the preview directory.
                let preparation = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VaultPreview-\(UUID().uuidString)")
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let target = directory.appendingPathComponent((name as NSString).lastPathComponent)
                        do { try FileManager.default.linkItem(at: source, to: target) }
                        catch { try FileManager.default.copyItem(at: source, to: target) }
                        try Task.checkCancellation()
                        return target
                    } catch { try? FileManager.default.removeItem(at: directory); throw error }
                }
                let target = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
                prepared = target
                try Task.checkCancellation()
                await hideProgress()
                try Task.checkCancellation()
                removePreview()
                previewURL = target
                let preview = VaultFilePreviewViewController(url: target) { [weak self] in self?.removePreview() }
                visiblePresenter?.present(preview, animated: true)
            } catch {
                if let prepared { try? FileManager.default.removeItem(at: prepared.deletingLastPathComponent()) }
                await hideProgress()
                if receiveExpired {
                    show(VaultMacBrowseError("The transfer was interrupted while Vault was in the background. Keep Vault open and try again."), title: "Transfer Interrupted")
                } else if !Task.isCancelled { show(error, title: "Couldn’t Open File") }
            }
            work = nil
        }
    }
    private func showProgress(title: String, filename: String) {
        let controller = VaultTransferProgressViewController(filename: filename, transferring: title == "Transferring")
        transferProgress = controller
        controller.onCancel = { [weak self] in self?.work?.cancel() }
        progressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            let navigation = UINavigationController(rootViewController: controller)
            navigation.isModalInPresentation = true
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            if visiblePresenter?.traitCollection.preferredContentSizeCategory.isAccessibilityCategory == true {
                navigation.sheetPresentationController?.selectedDetentIdentifier = .large
            }
            progress = navigation
            visiblePresenter?.present(navigation, animated: true)
        }
    }
    private func updateProgress(_ value: VaultTransferProgress) {
        transferProgress?.update(value)
    }
    private func endReceiving() {
        guard isReceiving else { return }
        isReceiving = false
        presenter?.refresh()
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        if UIApplication.shared.applicationState == .background { VaultConnectedWiring.stopWhenIdle() }
    }
    private func hideProgress() async {
        progressTask?.cancel(); progressTask = nil
        transferProgress = nil
        guard let progress, progress.presentingViewController != nil else { return }
        await withCheckedContinuation { continuation in progress.dismiss(animated: true) { continuation.resume() } }
        self.progress = nil
    }
    private func removePreview() {
        if let previewURL { try? FileManager.default.removeItem(at: previewURL.deletingLastPathComponent()) }
        previewURL = nil
    }
    private func show(_ error: Error, title: String) {
        let alert = UIAlertController(title: title, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        visiblePresenter?.present(alert, animated: true)
    }
}
