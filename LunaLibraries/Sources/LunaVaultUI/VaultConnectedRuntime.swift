import Foundation
import LunaVaultBEP
import LunaVaultStore
import LunaVaultSync
import LunaVaultSearch

/// The home screen and Settings share this single durable peer and session.
public actor VaultConnectedRuntime: VaultPresentationProviding {
    public nonisolated let store: VaultFolderStore
    public nonisolated let localFiles: VaultLocalFiles
    private let demoFiles: Bool
    private var dialer: any VaultPeerDialing
    private var lookup: (any VaultPeerLookup)?
    private var localID: DeviceID
    private var session: VaultSyncSession
    private let cache: VaultCacheManager
    private let searchIndex: VaultSearchIndex
    private var busy = false
    private let client: LunaMacClient
    private let restoreShared: (@Sendable () throws -> VaultSharedConnection?)?
    private let persistShared: (@Sendable (VaultPeerRecord?, DeviceID) throws -> Void)?
    private var connectionPeerID: DeviceID?
    private var sharedRevision: String?
    private var restoreTask: Task<Void, Error>?

    public init(store: VaultFolderStore, dialer: any VaultPeerDialing,
                lookup: (any VaultPeerLookup)?, localID: DeviceID,
                client: LunaMacClient = .vault, demoFiles: Bool = false,
                restoreShared: (@Sendable () throws -> VaultSharedConnection?)? = nil,
                persistShared: (@Sendable (VaultPeerRecord?, DeviceID) throws -> Void)? = nil) throws {
        self.client = client; self.restoreShared = restoreShared; self.persistShared = persistShared
        self.demoFiles = demoFiles
        localFiles = try VaultLocalFiles(storeRoot: store.rootURL)
        self.store = store; self.dialer = dialer; self.lookup = lookup; self.localID = localID
        connectionPeerID = try store.peer()?.deviceID
        cache = VaultCacheManager(store: store)
        searchIndex = try VaultSearchIndex(databaseURL: store.searchIndexURL)
        session = VaultSyncSession(store: store, dialer: dialer, lookup: lookup, localDevice: localID, localName: client.title)
    }

    public func musicRequest(_ payload: Data) async throws -> Data {
        try await prepareConnection(); try await session.announce(client: client)
        return try await session.musicRequest(payload)
    }



    public func commandMac() async throws -> DeviceID {
        try await prepareConnection()
        guard client == .vault, !demoFiles, let peer = try store.peer(), peer.lastConnectedAt != nil else {
            throw VaultSyncSessionError.notPaired
        }
        return peer.deviceID
    }

    public func vaultCommand(_ request: VaultMacCommand.Request, mac: DeviceID,
                             input: @escaping VaultSyncSession.CommandInputProvider) async throws -> Data {
        guard try await commandMac() == mac else { throw VaultMacCommand.Failure("The paired Mac has changed.") }
        return try await session.vaultCommand(request, mac: mac, input: input)
    }

    /// Re-read synchronizable credentials on launch and foreground. A directory
    /// keyed by certificate avoids changing an identity cached by the Go bridge.
    public func prepareConnection() async throws {
        if let restoreTask { try await restoreTask.value; return }
        guard !busy, let shared = try restoreShared?(), shared.revision != sharedRevision else { return }
        let task = Task { try await self.applySharedConnection(shared) }
        restoreTask = task
        defer { restoreTask = nil }
        try await task.value
    }

    private func applySharedConnection(_ shared: VaultSharedConnection) async throws {
        let existing = try store.peer()
        let changesMac = existing?.deviceID != shared.peer?.deviceID
        let changesSessionPeer = connectionPeerID != shared.peer?.deviceID
        guard try !(changesMac || changesSessionPeer) || store.pendingLocalChanges().isEmpty else {
            throw VaultTransportError.internalError("Finish transfers to your current Mac before using the connection from iCloud.")
        }
        let changesIdentity = shared.localID != localID
        if changesIdentity || changesMac || changesSessionPeer || shared.peer == nil {
            await session.stop(reason: "Connection restored from iCloud")
        }
        if let peer = shared.peer {
            // Do not copy another device’s index sequence or replace our cursor.
            if changesMac { try store.savePeer(peer) }
            else if var local = existing {
                var known = Set<VaultPeerAddress>()
                local.manualAddresses = (local.manualAddresses + peer.manualAddresses)
                    .filter { known.insert($0).inserted }
                local.name = peer.name
                local.networkMode = peer.networkMode
                local.lastConnectedAt = local.lastConnectedAt ?? peer.lastConnectedAt
                try store.savePeer(local)
                if existing?.networkMode != peer.networkMode {
                    await session.applyNetworkMode(peer.networkMode)
                }
            }
        } else if existing != nil { try store.removePeer() }
        if changesIdentity {
            dialer = shared.dialer; lookup = shared.lookup; localID = shared.localID
            session = VaultSyncSession(store: store, dialer: dialer, lookup: lookup,
                localDevice: localID, localName: client.title)
        }
        connectionPeerID = shared.peer?.deviceID
        sharedRevision = shared.revision
    }

    public func pair(code: String, network: VaultNetworkSelection = .syncthingPublic) async throws {
        let value: VaultPairingCode
        do { value = try VaultPairingCode(string: code) }
        catch {
            throw VaultTransportError.internalError("Copy a new pairing code from Luna Mac and try again.")
        }
        if !value.addresses.contains(where: network.allows) {
            switch network {
            case .irohOnly:
                throw VaultTransportError.internalError("Open Luna Mac and copy a new code that includes Iroh.")
            case .tailscaleOnly:
                throw VaultTransportError.internalError("Connect your Mac to Tailscale, then copy a new code from Luna Mac.")
            default: break
            }
        }
        try await savePairing(VaultPairingDraft(remoteDeviceID: value.deviceID.description,
            remoteName: "Luna Mac", folderID: "vault", folderLabel: "Vault",
            network: network, manualAddresses: value.addresses.map(\.description)))
    }

    public func savePairing(_ draft: VaultPairingDraft) async throws {
        try await prepareConnection()
        guard !busy else { throw VaultTransportError.internalError("A connection is already in progress. Try again when it finishes.") }
        busy = true
        defer { busy = false }
        let id = try DeviceID(string: draft.remoteDeviceID)
        if let existing = try store.peer(), existing.deviceID != id, try !store.pendingLocalChanges().isEmpty {
            throw VaultTransportError.internalError("Some files haven’t reached your current Mac yet. Let transfers finish before connecting a different Mac.")
        }
        guard id != localID else { throw VaultTransportError.internalError("Enter the Mac's code, not this iPhone's code.") }
        let addresses = try draft.manualAddresses.map { value -> VaultPeerAddress in
            guard let address = VaultPeerAddress(syncthingURL: value) else {
                throw VaultTransportError.internalError("Invalid Mac address: \(value)")
            }
            return address
        }
        let peer = VaultPeerRecord(deviceID: id, name: draft.remoteName,
            networkMode: draft.network,
            manualAddresses: addresses, folderID: draft.folderID, folderLabel: draft.folderLabel)
        // Verify in an isolated mirror. Failed pairing must not replace the
        // previously working Mac or wipe its files and pending local changes.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("VaultPairing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let probeStore = try VaultFolderStore(rootURL: temporary)
        try probeStore.savePeer(peer)
        let probe = VaultSyncSession(store: probeStore, dialer: dialer,
            lookup: addresses.isEmpty ? lookup : nil, localDevice: localID)
        do {
            try await probe.start()
            try await probe.waitForInitialIndex(timeout: 60)
        } catch {
            await probe.stop(reason: "Pairing failed")
            throw error
        }
        await probe.stop(reason: "Pairing verified")
        await session.stop(reason: "Pairing changed")
        var verified = peer
        verified.manualAddresses = try probeStore.peer()?.manualAddresses ?? peer.manualAddresses
        verified.lastConnectedAt = Date()
        try persistShared?(verified, localID)
        try store.savePeer(verified)
        connectionPeerID = verified.deviceID
        // Reconnect the durable mirror before reporting success to the UI.
        try await session.start()
        try await session.waitForInitialIndex()
        try await session.announce(client: client)
    }

    public func removePairing() async throws {
        guard !busy else { throw VaultTransportError.internalError("Wait for pairing to finish before removing the Mac.") }
        guard try store.pendingLocalChanges().isEmpty else {
            throw VaultTransportError.internalError("Some files haven’t reached your Mac yet. Connect and let transfers finish before disconnecting.")
        }
        try persistShared?(nil, localID)
        await session.stop(reason: "Unpaired")
        try store.removePeer()
        connectionPeerID = nil
        try searchIndex.rebuild()
    }

    public func connectionStatus() async -> VaultConnectionStatus {
        guard let peer = try? store.peer() else { return .notPaired }
        switch await session.currentState {
        case .connected: return .connected
        case .syncing, .connecting, .resolving, .awaitingFolder: return .syncing
        default: return peer.lastConnectedAt == nil ? .notPaired : .offline
        }
    }

    public func pairingSnapshot() async throws -> VaultPairingSnapshot {
        try await prepareConnection()
        let peer = try store.peer()
        // Pre-repair code could create a row without ever contacting the Mac.
        let verified = peer?.lastConnectedAt != nil
        return VaultPairingSnapshot(localDeviceID: localID.description,
            remoteDeviceID: verified ? peer?.deviceID.description : nil,
            remoteName: verified ? peer?.name : nil,
            folderID: peer?.folderID, folderLabel: peer?.folderLabel,
            network: peer?.networkMode ?? .syncthingPublic,
            manualAddresses: peer?.manualAddresses.map(\.description) ?? [])
    }

    public func refresh() async { await reconnect(force: true) }

    public func reconnect(force: Bool = false) async {
        do { try await prepareConnection() } catch { return }
        guard !busy, (try? store.peer()?.lastConnectedAt) != nil else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.start(forceLookup: force)
            try await session.waitForInitialIndex()
            try await session.announce(client: client)
            _ = await session.refreshInvalidatedCache()
        } catch is CancellationError {
            // A stopped foreground attempt can finish after another caller has reconnected.
            return
        } catch {
            // In particular, an initial-index timeout must not leave a
            // half-open session in `syncing` that start() keeps reusing.
            await session.stop(reason: "Reconnect failed")
        }
    }

    public func stop() async { await session.stop() }

    public func usesLocalFiles() async throws -> Bool {
        if demoFiles { return true }
        try await prepareConnection()
        return try store.peer()?.lastConnectedAt == nil
    }

    public func recentFiles(limit: Int) async throws -> [VaultPresentedFile] {
        try store.liveFiles(limit: max(0, limit)).map(Self.present)
    }

    public func downloadedFiles() async throws -> [VaultPresentedFile] {
        if try await usesLocalFiles() { return try localFiles.children(of: "") }
        let cached = try store.cachedFiles().filter { $0.isCachedCurrent && !$0.deleted && !$0.invalid }
            .filter { FileManager.default.fileExists(atPath: store.cacheFileURL(for: $0.name).path) }
            .map(Self.present)
        return try localFiles.children(of: "").isEmpty ? cached : [localFiles.location()] + cached
    }

    public func macStorage(refresh: Bool = false) async throws -> LunaMacStorageSnapshot {
        try await prepareConnection(); try await session.announce(client: client)
        return try await session.macStorage(refresh: refresh)
    }

    public func macDirectory(path: String?, offset: Int64, showHidden: Bool) async throws -> VaultMacBrowseResponse {
        try await prepareConnection(); try await session.announce(client: client)
        return try await session.browseMac(VaultMacBrowseRequest(path == nil ? .locations : .list,
            path: path ?? "", offset: offset, showHidden: showHidden))
    }

    public func videoSource(named name: String, macFile: Bool) async throws -> VaultMediaSource {
        try await prepareConnection()
        if macFile { return try await session.macMediaSource(path: name) }
        if let url = try cache.cachedURL(for: name), let file = try store.file(named: name), let peer = try store.peer() {
            return VaultMediaSource(identity: "\(peer.deviceID)/\(peer.folderID)/\(name)", name: name,
                size: file.size, localURL: url) { _, _ in throw VaultBlockFetchError.unavailable }
        }
        return try await session.mediaSource(named: name)
    }

    public func videoSiblings(named name: String, macFile: Bool) async throws -> [String] {
        let parent = (name as NSString).deletingLastPathComponent
        if !macFile { return try store.children(of: parent).filter { $0.type == .file }.map(\.name) }
        var paths: [String] = []
        var offset: Int64 = 0
        repeat {
            try Task.checkCancellation()
            let page = try await macDirectory(path: parent, offset: offset, showHidden: false)
            paths += page.entries.filter { !$0.isDirectory }.map(\.path)
            guard let next = page.nextOffset, next > offset else { return paths }
            offset = next
        } while true
    }

    public func macFileURL(path: String, progress: VaultTransferProgressHandler? = nil) async throws -> URL {
        try await prepareConnection(); try await session.announce(client: client)
        return try await session.downloadMacFile(path: path, progress: progress)
    }

    public func children(of path: String) async throws -> [VaultPresentedFile] {
        if let local = VaultLocalFiles.name(for: path) { return try localFiles.children(of: local) }
        if try await usesLocalFiles() { return try localFiles.children(of: path) }
        return try store.children(of: path).map(Self.present)
    }

    public func search(_ query: String, limit: Int) async throws -> [VaultPresentedFile] {
        guard limit > 0 else { return [] }
        if try await usesLocalFiles() { return try localFiles.search(query, limit: limit) }
        let names = Set(try searchIndex.search(query, limit: limit).map(\.filename))
        var matches: [VaultPresentedFile] = []
        var offset = 0
        let pageSize = 256
        repeat {
            try Task.checkCancellation()
            let page = try store.liveFiles(limit: pageSize, offset: offset)
            for file in page where file.name.localizedCaseInsensitiveContains(query) || names.contains(file.name) {
                matches.append(Self.present(file))
                if matches.count == limit { return matches }
            }
            if page.count < pageSize { return matches }
            offset += pageSize
        } while true
    }

    public nonisolated func localFileURL(named name: String) throws -> URL? {
        try VaultLocalFiles.name(for: name).map { try localFiles.url(for: $0) }
    }

    public func fileURL(named name: String, progress: VaultTransferProgressHandler? = nil) async throws -> URL {
        if let local = VaultLocalFiles.name(for: name) { return try localFiles.url(for: local) }
        if let url = try cache.cachedURL(for: name) { return url }
        if !(await session.isConnected) { try await session.start() }
        // A socket is usable before the Mac's first index has arrived. A tap
        // during that gap must wait for current block metadata and permission.
        try await session.waitForInitialIndex()
        do { return try await session.fetchFile(named: name, progress: progress) }
        catch {
            guard !Task.isCancelled, error is BEPRequestError || error is BEPStreamError else { throw error }
            // The Mac can replace a file between index and block request, or
            // a half-open socket can fail its first transfer. One fresh index
            // and connection gives the tap a useful retry without a loop.
            await session.stop(reason: "Retrying file transfer")
            try await session.start(forceLookup: true)
            try await session.waitForInitialIndex()
            return try await session.fetchFile(named: name, progress: progress)
        }
    }

    public func photoExportFormats() async throws -> (VaultPhotoImageFormat, VaultPhotoVideoFormat) {
        let settings = try store.settings()
        return (settings.photoImageFormat, settings.photoVideoFormat)
    }

    public func setPhotoImageFormat(_ format: VaultPhotoImageFormat) async throws {
        var settings = try store.settings()
        settings.photoImageFormat = format
        try store.saveSettings(settings)
    }

    public func setPhotoVideoFormat(_ format: VaultPhotoVideoFormat) async throws {
        var settings = try store.settings()
        settings.photoVideoFormat = format
        try store.saveSettings(settings)
    }

    public func importFile(at url: URL) async throws {
        try await importFile(at: url, named: url.lastPathComponent.precomposedStringWithCanonicalMapping)
    }

    public func importFile(at url: URL, named name: String) async throws {
        guard try store.peer()?.lastConnectedAt != nil else { throw VaultSyncSessionError.notPaired }
        try await ensureParentDirectories(of: name)
        _ = try await session.addFile(at: url, named: name)
    }

    public func importDirectory(named name: String) async throws {
        guard try store.peer()?.lastConnectedAt != nil else { throw VaultSyncSessionError.notPaired }
        try await ensureParentDirectories(of: name)
        if let existing = try store.file(named: name), !existing.deleted {
            guard existing.type == .directory else { throw VaultLocalWriteError.fileAlreadyExists(name) }
            return
        }
        _ = try await session.addDirectory(named: name)
    }

    public func importFolder(at url: URL) async throws -> [String] {
        guard try store.peer()?.lastConnectedAt != nil else { throw VaultSyncSessionError.notPaired }
        return try await session.addFolder(at: url)
    }

    private func ensureParentDirectories(of name: String) async throws {
        let components = name.split(separator: "/").dropLast()
        var path = ""
        for component in components {
            path = path.isEmpty ? String(component) : path + "/" + component
            if let existing = try store.file(named: path), !existing.deleted {
                guard existing.type == .directory else { throw VaultLocalWriteError.fileAlreadyExists(path) }
            } else { _ = try await session.addDirectory(named: path) }
        }
    }

    public func pendingUploadCount() async throws -> Int { try store.pendingLocalChanges().count }

    public func queuedImportCount() async throws -> Int {
        let inbox = store.rootURL.appendingPathComponent("Incoming", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        return files.filter {
            !$0.lastPathComponent.hasPrefix(".") &&
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("item.json").path)
        }.count
    }

    public func pendingUploads() async throws -> [VaultPendingUpload] {
        let sent = await session.sentBytesByFile
        return try store.pendingLocalChanges().compactMap { change in
            guard let record = try store.file(named: change.name) else { return nil }
            return VaultPendingUpload(name: change.name,
                totalBytes: change.kind == .add ? record.size : 0,
                sentBytes: change.kind == .add ? min(record.size, sent[change.name] ?? 0) : 0,
                isDeleting: change.kind == .delete, isDirectory: record.type == .directory)
        }
    }

    public func cancelPendingUpload(named name: String) async throws {
        try await session.cancelPendingUpload(named: name)
    }

    public func deleteItem(named name: String) async throws {
        if let local = VaultLocalFiles.name(for: name), !local.isEmpty {
            try FileManager.default.removeItem(at: localFiles.url(for: local))
            return
        }
        guard try store.peer()?.lastConnectedAt != nil else { throw VaultSyncSessionError.notPaired }
        try await session.deleteItem(named: name)
    }

    /// Mac confirmation arrives only after it has written and indexed the bytes.
    public func waitForUpload(names: [String], timeout: TimeInterval? = nil) async throws {
        let wanted = Set(names)
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while true {
            try Task.checkCancellation()
            let pending = try store.pendingLocalChanges()
            if pending.contains(where: { wanted.contains($0.name) && $0.kind == .delete }) {
                throw CancellationError()
            }
            if Set(pending.map(\.name)).isDisjoint(with: wanted) { return }
            guard await session.isConnected else {
                if case .offline(let reason) = await session.currentState {
                    throw VaultSyncSessionError.uploadInterrupted(reason)
                }
                throw VaultSyncSessionError.uploadPending
            }
            if let deadline, Date() >= deadline { throw VaultSyncSessionError.uploadPending }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    public func cachePresentation() async throws -> VaultCachePresentation {
        let totals = try store.cacheTotals()
        return VaultCachePresentation(usedBytes: totals.bytes, quotaBytes: try store.settings().cacheQuotaBytes,
            fileCount: totals.count, pinnedBytes: totals.pinnedBytes)
    }
    public func setCacheQuota(bytes: Int64) async throws {
        var settings = try store.settings(); settings.cacheQuotaBytes = max(0, bytes); try store.saveSettings(settings)
    }
    public func clearCache() async throws { _ = try cache.clearUnpinned() }
    public func indexPresentation() async throws -> VaultIndexPresentation {
        VaultIndexPresentation(filesRemaining: try store.indexBacklogCount(), scratchQuotaBytes: try store.settings().scratchQuotaBytes)
    }
    public func setScratchQuota(bytes: Int64) async throws {
        var settings = try store.settings(); settings.scratchQuotaBytes = max(0, bytes); try store.saveSettings(settings)
    }
    public func rebuildIndex() async throws {
        try searchIndex.rebuild(); try store.markAllNeedingIndex()
        _ = await VaultNightlyIndexer(store: store, search: searchIndex).run()
    }
    private static func present(_ file: VaultFileRecord) -> VaultPresentedFile {
        VaultPresentedFile(id: file.name, name: file.displayName, path: file.name,
            modifiedAt: file.modified, byteCount: file.size, isDirectory: file.type == .directory, isDownloaded: file.isCachedCurrent)
    }
}
