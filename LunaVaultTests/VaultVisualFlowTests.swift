import XCTest
import UIKit
import LunaVaultUI
import LunaVaultBEP
import QuickLook

@MainActor
final class VaultVisualFlowTests: XCTestCase {
    func testSystemImagePreviewHasReachableDoneAndCleansUpAfterDismissal() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID()).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 300)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 300))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let root = UIViewController()
        try await host(root)
        var dismissals = 0
        let viewer = VaultFilePreviewViewController(url: url) { dismissals += 1 }
        root.present(viewer, animated: false)
        try await capture("system-image-preview")
        viewer.view.layoutIfNeeded()
        let preview = try XCTUnwrap(viewer.topViewController as? QLPreviewController)
        XCTAssertEqual(viewer.numberOfPreviewItems(in: preview), 1)
        XCTAssertEqual(viewer.previewController(preview, previewItemAt: 0) as? URL, url)
        XCTAssertFalse(viewer.isNavigationBarHidden)
        let done = try XCTUnwrap(preview.navigationItem.leftBarButtonItem)
        let button = try XCTUnwrap(views(in: viewer.navigationBar).compactMap { $0 as? UIControl }.first { $0.bounds.width > 0 && !$0.isHidden })
        let frame = button.convert(button.bounds, to: viewer.view)
        XCTAssertGreaterThanOrEqual(frame.minY, viewer.view.safeAreaInsets.top)
        let hit = viewer.view.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
        XCTAssertTrue(hit?.isDescendant(of: button) == true)
        let action = try XCTUnwrap(done.action)
        UIApplication.shared.sendAction(action, to: done.target, from: done, for: nil)
        try await waitUntil { root.presentedViewController == nil && dismissals == 1 }
        XCTAssertEqual(dismissals, 1)
    }

    private func views(in view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + views(in: $0) } }

    func testMacDownloadAndShareAppearForBothClientsBeforeAndAfterPairing() async throws {
        for client in LunaMacClient.allCases {
            for paired in [false, true] {
                let controller = LunaMacConnectionViewController(services: VaultPresentationServices(
                    connectionStatus: { paired ? .connected : .notPaired },
                    pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local",
                        remoteDeviceID: paired ? "remote" : nil) }),
                    client: client, defaults: defaults, pairingHandler: { _, _ in })
                try await host(controller)
                try await waitUntil { controller.tableView.tableHeaderView != nil }
                let controls = views(in: try XCTUnwrap(controller.tableView.tableHeaderView))
                let download = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "luna.mac.download" } as? UIButton)
                XCTAssertEqual(download.configuration?.title, "get Luna Mac")
                XCTAssertEqual(download.configuration?.image?.size, CGSize(width: 20, height: 20))
                let share = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "luna.mac.download.share" } as? UIButton)
                XCTAssertEqual(share.constraints.first { $0.firstAttribute == .width }?.constant, 44)
                XCTAssertEqual(share.constraints.first { $0.firstAttribute == .height }?.constant, 44)
            }
        }
    }
    private var window: UIWindow?
    private let defaults = UserDefaults(suiteName: "VaultVisualFlowTests")!
    override func setUp() { super.setUp(); defaults.removePersistentDomain(forName: "VaultVisualFlowTests") }
    private let files = [
        VaultPresentedFile(id: "Travel/Autumn itinerary.pdf", name: "Autumn itinerary.pdf", path: "Travel/Autumn itinerary.pdf", modifiedAt: Date(), byteCount: 245_760),
        VaultPresentedFile(id: "Home renovation notes.txt", name: "Home renovation notes.txt", path: "Home renovation notes.txt", modifiedAt: Date().addingTimeInterval(-86_400), byteCount: 8_192, isDownloaded: true),
        VaultPresentedFile(id: "Coast.jpg", name: "Coast.jpg", path: "Coast.jpg", modifiedAt: Date().addingTimeInterval(-172_800), byteCount: 2_460_000)
    ]
    override func tearDown() { window?.isHidden = true; window = nil; super.tearDown() }

    private func host(_ controller: UIViewController, size: CGSize = CGSize(width: 402, height: 874)) async throws {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UINavigationController(rootViewController: controller)
        self.window = window
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(100))
        controller.view.layoutIfNeeded()
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("UI did not reach expected state")
        throw TestError.failed
    }
    private func capture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(250))
        guard let window else { return }
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
    func testFirstRunOffersConnectionAndHidesUnavailableActions() async throws {
        let root = VaultSyncthingHomeViewController(runtime: VaultPresentationServices())
        try await host(root)
        try await waitUntil { (root.emptyStateConfiguration)?.button.title == "Connect Mac" }
        XCTAssertNil(root.navigationItem.searchController)
        XCTAssertNil(root.navigationItem.leftBarButtonItem)
        XCTAssertEqual(root.tableView.numberOfSections, 1)
        try await capture("01-first-run-light")
        window?.overrideUserInterfaceStyle = .dark
        try await capture("02-first-run-dark")
    }
    func testSearchCancelsStaleResultsAndRefreshPreservesQuery() async throws {
        let probe = SearchProbe()
        let root = VaultSyncthingHomeViewController(runtime: VaultPresentationServices(
            connectionStatus: { .connected }, search: { query, _ in await probe.search(query) },
            children: { [files] _ in files }))
        try await host(root)
        let search = try XCTUnwrap(root.navigationItem.searchController)
        search.searchBar.text = "slow"
        root.updateSearchResults(for: search)
        try await Task.sleep(for: .milliseconds(240))
        search.searchBar.text = "new"
        root.updateSearchResults(for: search)
        try await waitUntil { root.emptyStateConfiguration == nil && root.tableView.numberOfRows(inSection: 0) == 1 }
        try await Task.sleep(for: .milliseconds(400))
        let row = root.tableView(root.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual((row.contentConfiguration as? UIListContentConfiguration)?.text, "new.txt")
        let before = await probe.count
        root.refresh()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(search.searchBar.text, "new")
        let after = await probe.count
        XCTAssertEqual(before, after, "Connection updates must not restart search or discard results")
        search.searchBar.text = ""
        root.updateSearchResults(for: search)
        XCTAssertEqual(root.tableView.numberOfRows(inSection: 2), files.count)
    }
    func testBrowseSortsFoldersFirstAndReportsFailure() async throws {
        let folder = VaultPresentedFile(id: "Travel", name: "Travel", path: "Travel", modifiedAt: Date(), isDirectory: true)
        let controller = VaultBrowseViewController(runtime: VaultPresentationServices(children: { [files] _ in files + [folder] }), path: "")
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfRows(inSection: 0) == 4 }
        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual((cell.contentConfiguration as? UIListContentConfiguration)?.text, "Travel")
        XCTAssertEqual(cell.accessoryType, .disclosureIndicator)
        try await capture("05-browse")
        let failed = VaultBrowseViewController(runtime: VaultPresentationServices(children: { _ in throw TestError.failed }), path: "Travel")
        try await host(failed)
        try await waitUntil { failed.emptyStateConfiguration != nil }
        let config = try XCTUnwrap(failed.emptyStateConfiguration)
        XCTAssertEqual(config.text, "Couldn’t Open Folder")
        XCTAssertEqual(config.button.title, "Try Again")
        try await capture("06-folder-error")
    }
    func testLibraryVisualsAndSearchEmptyState() async throws {
        let root = VaultSyncthingHomeViewController(runtime: VaultPresentationServices(
            connectionStatus: { .offline }, children: { [files] _ in files }))
        try await host(root)
        try await waitUntil { root.tableView.numberOfSections == 3 }
        try await capture("03-library-light")
        window?.overrideUserInterfaceStyle = .dark
        try await capture("04-library-dark")
        let search = try XCTUnwrap(root.navigationItem.searchController)
        search.searchBar.text = "no matching filename"
        root.updateSearchResults(for: search)
        try await waitUntil { (root.emptyStateConfiguration)?.text == "No Results" }
        try await capture("07-search-no-results")
        search.searchBar.text = ""
        root.updateSearchResults(for: search)
        window?.overrideUserInterfaceStyle = .light
        root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        try await Task.sleep(for: .milliseconds(100))
        try await capture("08-library-accessibility-text")
    }
    func testConnectedEmptyLibraryKeepsBrowseAndImport() async throws {
        let root = VaultSyncthingHomeViewController(runtime: VaultPresentationServices(connectionStatus: { .connected }))
        try await host(root)
        try await waitUntil { (root.emptyStateConfiguration)?.text == "Your Vault Folder Is Empty" }
        XCTAssertNotNil(root.navigationItem.leftBarButtonItem)
        XCTAssertEqual(root.navigationItem.leftBarButtonItem?.menu?.children.map(\.title),
                       ["Import File", "Import Folder", "Select Photos", "Select Photo Album"])
        XCTAssertEqual(root.tableView.numberOfRows(inSection: 0), 3)
        try await capture("09-connected-empty")
    }
    func testPendingTransferShowsByteProgressPerFile() async throws {
        let item = VaultPendingUpload(name: "Archive.zip", totalBytes: 4 * 1_024 * 1_024 * 1_024,
                                      sentBytes: 1 * 1_024 * 1_024 * 1_024,
                                      isDeleting: false, isDirectory: false)
        let root = VaultTransfersViewController(runtime: VaultPresentationServices(
            connectionStatus: { .connected }, pendingUploads: { [item] }))
        try await host(root)
        try await waitUntil { root.tableView.visibleCells.contains { $0.accessibilityIdentifier?.hasPrefix("vault.transfer.") == true } }
        XCTAssertEqual(root.tableView.numberOfRows(inSection: 0), 1)
        let cell = root.tableView(root.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertFalse(cell.isAccessibilityElement, "VoiceOver must reach the Cancel button")
        let controls = descendants(of: cell)
        XCTAssertTrue(controls.compactMap { ($0 as? UILabel)?.text }.contains("Archive.zip"))
        XCTAssertTrue(controls.compactMap { ($0 as? UILabel)?.text }.contains { $0.contains("of") })
        let cancel = try XCTUnwrap(controls.compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(cancel.accessibilityLabel, "Cancel transfer of Archive.zip")
        try await capture("10-pending-transfer")
        root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        root.tableView.layoutIfNeeded()
        root.tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
        try await capture("10-pending-transfer-large-text")
    }
    func testReceivingSheetSwitchesToBytesAndReportsAStalledPeer() async throws {
        var now = Date()
        let root = UIViewController()
        try await host(root)
        window?.overrideUserInterfaceStyle = .light
        let progress = VaultTransferProgressViewController(filename: "Archive.zip", clock: { now })
        let navigation = UINavigationController(rootViewController: progress)
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        root.present(navigation, animated: false)
        progress.loadViewIfNeeded()
        XCTAssertFalse(progress.spinner.isHidden)
        XCTAssertTrue(progress.progressView.isHidden)
        // Even before the Mac returns metadata, a long transfer shows zero
        // bytes and a bar instead of an indefinite activity indicator.
        now = now.addingTimeInterval(2)
        try await waitUntil { !progress.progressView.isHidden }
        XCTAssertTrue(progress.spinner.isHidden)
        XCTAssertFalse(progress.spinner.isAnimating)
        XCTAssertEqual(progress.progressView.progress, 0)
        XCTAssertEqual(progress.byteLabel.text, "Zero KB transferred")
        progress.update(VaultTransferProgress(completedBytes: 194_000_000, totalBytes: 388_000_000))
        XCTAssertEqual(progress.progressView.progress, 0.5)
        XCTAssertTrue(progress.byteLabel.text?.contains("388") == true)
        XCTAssertEqual(progress.title, "Transferring")
        try await capture("transfer-receiving-halfway")
        now = now.addingTimeInterval(16)
        try await waitUntil { progress.statusLabel.text == "Waiting for your Mac…" }
        XCTAssertEqual(progress.progressView.progress, 0.5)
        window?.overrideUserInterfaceStyle = .dark
        progress.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        navigation.sheetPresentationController?.selectedDetentIdentifier = .large
        try await capture("transfer-waiting-dark-large-text")
        progress.update(VaultTransferProgress(completedBytes: 388_000_000, totalBytes: 388_000_000))
        XCTAssertEqual(progress.progressView.progress, 1)
        XCTAssertEqual(progress.statusLabel.text, "Finishing transfer…")
    }

    func testDownloadsAreAccessibleOfflineAndExplainEmptyState() async throws {
        let downloaded = VaultPresentedFile(id: "notes.txt", name: "notes.txt", path: "notes.txt",
            modifiedAt: Date(), byteCount: 512, isDownloaded: true)
        let controller = VaultBrowseViewController(runtime: VaultPresentationServices(
            connectionStatus: { .offline }, downloadedFiles: { [downloaded] }), path: "", downloadsOnly: true)
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfRows(inSection: 0) == 1 }
        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue((cell.contentConfiguration as? UIListContentConfiguration)?.secondaryText?.contains("On This iPhone") == true)
        XCTAssertEqual(cell.accessibilityHint, "Open local file")
        try await capture("13-downloads-offline")
        let empty = VaultBrowseViewController(runtime: VaultPresentationServices(), path: "", downloadsOnly: true)
        try await host(empty)
        try await waitUntil { empty.emptyStateConfiguration?.text == "No Local Files Yet" }
        try await capture("14-downloads-empty")
    }

    func testMacBrowserIsReadOnlyAndOpensNestedDirectories() async throws {
        let runtime = VaultPresentationServices(macDirectory: { path, _, _ in
            if path == nil {
                return VaultMacBrowseResponse(entries: [VaultMacBrowseEntry(path: "/Users/test", name: "Home", isDirectory: true, size: 0, modifiedAt: Date())])
            }
            return VaultMacBrowseResponse(entries: [
                VaultMacBrowseEntry(path: "/Users/test/notes.txt", name: "notes.txt", isDirectory: false, size: 512, modifiedAt: Date()),
                VaultMacBrowseEntry(path: "/Users/test/Documents", name: "Documents", isDirectory: true, size: 0, modifiedAt: Date())])
        })
        let root = VaultMacBrowseViewController(runtime: runtime)
        try await host(root)
        try await waitUntil { root.emptyStateConfiguration == nil }
        try await capture("15-mac-locations")
        root.tableView(root.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await Task.sleep(for: .milliseconds(400))
        let folder = try XCTUnwrap(root.navigationController?.topViewController as? VaultMacBrowseViewController)
        try await waitUntil { folder.tableView.numberOfRows(inSection: 0) == 2 }
        XCTAssertEqual(folder.path, "/Users/test")
        let first = folder.tableView(folder.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual((first.contentConfiguration as? UIListContentConfiguration)?.text, "Documents")
        XCTAssertNil(folder.tableView.delegate?.tableView?(folder.tableView, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 1, section: 0)))
        XCTAssertNil(folder.navigationItem.leftBarButtonItem)
        try await capture("16-mac-files-read-only")
        window?.overrideUserInterfaceStyle = .dark
        try await capture("17-mac-files-dark")
    }

    func testHomeRoutesTransfersAwayFromFileRows() async throws {
        let root = VaultSyncthingHomeViewController(runtime: VaultPresentationServices(connectionStatus: { .connected }))
        try await host(root)
        try await waitUntil { root.tableView.numberOfSections == 3 }
        let activity = root.tableView(root.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
        XCTAssertEqual(activity.accessibilityIdentifier, "vault.transfers")
        root.tableView(root.tableView, didSelectRowAt: IndexPath(row: 0, section: 1))
        XCTAssertTrue(root.navigationController?.topViewController is VaultTransfersViewController)
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    func testConnectedSettingsVisuals() async throws {
        let controller = VaultConnectedSettingsViewController(services: VaultPresentationServices(
            connectionStatus: { .connected },
            pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: "remote", remoteName: "MacBook Pro") },
            cachePresentation: { VaultCachePresentation(usedBytes: 24_500_000, quotaBytes: 500_000_000, fileCount: 12) }), pairingHandler: { _, _ in })
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfSections == 6 }
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 4), 2)
        let image = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 4))
        let video = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 1, section: 4))
        XCTAssertEqual(image.accessibilityLabel, "Images, JPEG")
        XCTAssertEqual(video.accessibilityLabel, "Videos, MP4")
        try await capture("10-connected-settings")
    }
    func testMacDiskUsageAppearsForEveryLunaMacClient() async throws {
        let volume = LunaMacStorageVolume(id: "disk", name: "Macintosh HD", totalBytes: 1_000_000_000_000,
            freeBytes: 400_000_000_000, categories: [.music: 120_000_000_000, .photos: 60_000_000_000,
                .videos: 40_000_000_000, .files: 20_000_000_000, .code: 8_000_000_000, .appData: 2_000_000_000])
        for client in LunaMacClient.allCases {
            let controller = LunaMacConnectionViewController(services: VaultPresentationServices(
                macStorage: { _ in LunaMacStorageSnapshot(volumes: [volume]) },
                connectionStatus: { .connected },
                pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: "remote") }),
                client: client, defaults: defaults, pairingHandler: { _, _ in })
            try await host(controller)
            try await waitUntil {
                guard controller.tableView.numberOfSections > 1 else { return false }
                let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
                return cell.contentView.subviews.contains { $0.accessibilityIdentifier == "luna.mac.storage.volume" }
            }
            XCTAssertEqual(controller.tableView.numberOfSections, client == .vault ? 6 : 3)
            XCTAssertEqual(controller.tableView(controller.tableView, titleForHeaderInSection: 1), "Mac Disk Usage")
            controller.tableView.scrollToRow(at: IndexPath(row: 0, section: 1), at: .top, animated: false)
            try await capture("mac-storage-" + client.rawValue)
            if client == .vault {
                controller.traitOverrides.userInterfaceStyle = .dark
                controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
                try await host(controller, size: CGSize(width: 320, height: 568))
                controller.tableView.scrollToRow(at: IndexPath(row: 0, section: 1), at: .top, animated: false)
                try await capture("mac-storage-small-large-text-dark")
            }
        }
    }

    func testMacStorageShowsEachVolumeSeparately() async throws {
        let volumes = [
            LunaMacStorageVolume(id: "internal", name: "Macintosh HD", totalBytes: 1_000_000, freeBytes: 400_000, categories: [.appData: 1_000]),
            LunaMacStorageVolume(id: "external", name: "External Library", totalBytes: 2_000_000, freeBytes: 800_000, categories: [.music: 500_000])
        ]
        let controller = LunaMacConnectionViewController(services: VaultPresentationServices(
            macStorage: { _ in LunaMacStorageSnapshot(volumes: volumes) },
            connectionStatus: { .connected },
            pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: "remote") }),
            client: .vault, defaults: defaults, pairingHandler: { _, _ in })
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfSections == 6 && controller.tableView.numberOfRows(inSection: 1) == 3 }
        for row in 0..<2 {
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: row, section: 1))
            let usage = try XCTUnwrap(cell.contentView.subviews.first { $0.accessibilityIdentifier == "luna.mac.storage.volume" })
            cell.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
            cell.contentView.directionalLayoutMargins = .init(top: 0, leading: 20, bottom: 0, trailing: 20)
            cell.layoutIfNeeded()
            let margins = cell.contentView.layoutMarginsGuide.layoutFrame
            XCTAssertGreaterThan(margins.minX, 0)
            XCTAssertEqual(usage.frame.minX, margins.minX, accuracy: 0.5)
            XCTAssertEqual(usage.frame.maxX, margins.maxX, accuracy: 0.5)
        }
    }

    func testMacStorageCacheSurvivesReopenAndFailureButDoesNotCrossPeers() async throws {
        let volume = LunaMacStorageVolume(id: "disk", name: "Cached Disk", totalBytes: 1_000_000, freeBytes: 400_000, categories: [.music: 1_000])
        func settings(peer: String, fail: Bool) -> LunaMacConnectionViewController {
            LunaMacConnectionViewController(services: VaultPresentationServices(
                macStorage: { _ in
                    if fail { throw VaultMacBrowseError("Fixture offline") }
                    return LunaMacStorageSnapshot(volumes: [volume])
                }, connectionStatus: { .connected },
                pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: peer) }),
                client: .music, defaults: defaults, pairingHandler: { _, _ in })
        }
        func hasVolume(_ controller: LunaMacConnectionViewController) -> Bool {
            guard controller.tableView.numberOfSections > 1 else { return false }
            return controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
                .contentView.subviews.contains { $0.accessibilityIdentifier == "luna.mac.storage.volume" }
        }
        let first = settings(peer: "mac-a", fail: false)
        try await host(first); try await waitUntil { hasVolume(first) }
        let reopened = settings(peer: "mac-a", fail: true)
        try await host(reopened); try await waitUntil {
            reopened.tableView(reopened.tableView, titleForFooterInSection: 1)?.contains("Fixture offline") == true
        }
        XCTAssertTrue(hasVolume(reopened))
        let other = settings(peer: "mac-b", fail: true)
        try await host(other); try await waitUntil { other.tableView.numberOfSections == 3 }
        XCTAssertFalse(hasVolume(other))
    }

    func testOfflineMacStorageDoesNotInventZeroUsage() async throws {
        let controller = LunaMacConnectionViewController(services: VaultPresentationServices(
            macStorage: { _ in XCTFail("Offline settings must not start a storage request"); throw TestError.failed },
            connectionStatus: { .offline },
            pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: "remote") }),
            client: .vault, defaults: defaults, pairingHandler: { _, _ in })
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfSections == 6 }
        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
        XCTAssertEqual((cell.contentConfiguration as? UIListContentConfiguration)?.secondaryText, "Connect to your Mac to see disk usage.")
    }

    func testMacStorageFailureKeepsConnectionSettingsUsable() async throws {
        let controller = LunaMacConnectionViewController(services: VaultPresentationServices(
            macStorage: { _ in throw VaultMacBrowseError("Update Luna Mac to see disk usage.") },
            connectionStatus: { .connected },
            pairingSnapshot: { VaultPairingSnapshot(localDeviceID: "local", remoteDeviceID: "remote") }),
            client: .music, defaults: defaults, pairingHandler: { _, _ in })
        try await host(controller)
        try await waitUntil {
            guard controller.tableView.numberOfSections == 3 else { return false }
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
            return (cell.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "Update Luna Mac to see disk usage."
        }
        let reconnect = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(reconnect.accessibilityLabel, "Reconnect")
    }

    func testPairingUsesSelectedMethodAndOpensFilesOnSuccess() async throws {
        for method in [VaultNetworkSelection.irohOnly, .tailscaleOnly] {
            var submissions = 0
            var completions = 0
            let controller = LunaMacConnectionViewController(services: VaultPresentationServices(), prefilledCode: "mac-code") { code, selected in
                XCTAssertEqual(code, "mac-code")
                XCTAssertEqual(selected, method)
                submissions += 1
            }
            controller.onContinue = { completions += 1 }
            try await host(controller)
            try await waitUntil { controller.tableView.numberOfSections == 1 }
            let picker = try XCTUnwrap(views(in: controller.view).compactMap { $0 as? UISegmentedControl }.first)
            XCTAssertEqual(picker.titleForSegment(at: picker.selectedSegmentIndex), "Automatic")
            let index = try XCTUnwrap((0..<picker.numberOfSegments).first { picker.titleForSegment(at: $0) == method.title })
            picker.selectedSegmentIndex = index
            picker.sendActions(for: .valueChanged)
            controller.view.layoutIfNeeded()
            let button = try XCTUnwrap(views(in: controller.view).first { $0.accessibilityIdentifier == "vault.mac.pair" } as? UIButton)
            button.sendActions(for: .primaryActionTriggered)
            try await waitUntil { completions == 1 }
            XCTAssertEqual(submissions, 1)
        }
    }

    func testSetupAdaptsToLargeTextAndSmallScreen() async throws {
        let controller = VaultConnectedSettingsViewController(services: VaultPresentationServices(), pairingHandler: { _, _ in })
        try await host(controller)
        try await waitUntil { controller.tableView.numberOfSections == 1 }
        try await capture("11-setup-standard")
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        try await host(controller, size: CGSize(width: 320, height: 568))
        try await waitUntil { controller.tableView.numberOfSections == 1 }
        try await capture("11-setup-small-large-text")
        let button = try XCTUnwrap(views(in: controller.view).first { $0.accessibilityIdentifier == "vault.mac.pair" })
        controller.tableView.scrollRectToVisible(button.convert(button.bounds, to: controller.tableView), animated: false)
        try await capture("12-setup-small-large-text-action")
        XCTAssertGreaterThan(controller.tableView.contentSize.height, controller.tableView.bounds.height)
    }
}
private enum TestError: Error { case failed }
private actor SearchProbe {
    var count = 0
    func search(_ query: String) async -> [VaultPresentedFile] {
        count += 1
        if query == "slow" { try? await Task.sleep(for: .milliseconds(450)) }
        return [VaultPresentedFile(id: query, name: query + ".txt", path: query, modifiedAt: Date())]
    }
}
