import Foundation
import OSLog
import LunaVaultBEP
import LunaVaultStore

public enum VaultSyncSessionState: Equatable, Sendable {
    case idle
    case resolving
    case connecting(VaultPeerAddress)
    case awaitingFolder
    case syncing
    case connected
    case offline(String)
}

public enum VaultSyncSessionError: Error, Equatable, Sendable, LocalizedError {
    case notPaired
    case folderNotAccepted
    case folderNotOffered(String)
    case noConnection
    case allAddressesFailed([String])
    case initialIndexTimedOut
    case uploadPending
    case uploadInterrupted(String)
    case uploadCancelled

    public var errorDescription: String? {
        switch self {
        case .notPaired: return "Pair your Mac first."
        case .folderNotAccepted, .folderNotOffered: return "The Mac has not shared this folder with your iPhone. Accept the request in Luna Mac on the Mac."
        case .noConnection: return "The Mac closed the connection. Keep Luna Mac open on the Mac and accept the pairing request."
        case .allAddressesFailed: return "Couldn’t reach your Mac. Keep Luna Mac open and check the connection on both devices."
        case .initialIndexTimedOut: return "The Mac did not send its file list. Accept the pairing request on the Mac, then try again."
        case .uploadPending: return "This import is saved on your iPhone but has not reached your Mac. Keep both apps open and reconnect; Vault will retry the pending transfer."
        case .uploadInterrupted(let reason): return "This import is saved on your iPhone but has not reached your Mac. Transfer stopped: \(reason). Reconnect to retry."
        case .uploadCancelled: return "This transfer was cancelled."
        }
    }
}

public struct VaultRemoteFolder: Equatable, Sendable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public struct VaultSyncSessionCallbacks: Sendable {
    public var stateChanged: @Sendable (VaultSyncSessionState) async -> Void
    public var foldersChanged: @Sendable ([VaultRemoteFolder]) async -> Void
    public var indexApplied: @Sendable (VaultIndexApplyResult) async -> Void

    public init(stateChanged: @escaping @Sendable (VaultSyncSessionState) async -> Void = { _ in },
                foldersChanged: @escaping @Sendable ([VaultRemoteFolder]) async -> Void = { _ in },
                indexApplied: @escaping @Sendable (VaultIndexApplyResult) async -> Void = { _ in }) {
        self.stateChanged = stateChanged
        self.foldersChanged = foldersChanged
        self.indexApplied = indexApplied
    }
}

/// One authenticated BEP connection to the paired Mac. It owns index exchange,
/// request serving, file pulls, and durable local-change announcements.
public actor VaultSyncSession: BEPConnectionDelegate {
    private let store: any VaultSyncStoring
    private let dialer: any VaultPeerDialing
    private let resolver: VaultAddressResolver
    private let localDevice: DeviceID
    private let localName: String
    private let hello: BEPHello
    private let cache: VaultCacheManager
    private let fetcher: VaultBlockFetcher
    private let writer: VaultLocalChangeWriter
    private let callbacks: VaultSyncSessionCallbacks
    private let clock: @Sendable () -> Date

    public typealias CommandInputProvider = @Sendable (VaultMacCommand.InputRange, DeviceID) async throws -> Data
    private var commandInput: CommandInputProvider?
    private var announcedClients = Set<LunaMacClient>()
    private static let log = Logger(subsystem: "LunaVault", category: "MacConnection")
    private var startTask: Task<Void, Error>?
    private var startGeneration: UInt64 = 0
    private var connection: BEPConnection?
    private var activeAddress: VaultPeerAddress?
    private var state: VaultSyncSessionState = .idle
    private var receivedInitialIndex = false
    private var offeredFolders: [VaultRemoteFolder] = []
    private var invalidatedCacheNames = Set<String>()
    private var servedBlockOffsets: [String: Set<Int64>] = [:]
    private var sentBytes: [String: Int64] = [:]

    public init(store: any VaultSyncStoring, dialer: any VaultPeerDialing,
                lookup: (any VaultPeerLookup)?, localDevice: DeviceID,
                localName: String = "Luna Vault", clientVersion: String = "1.0",
                cache: VaultCacheManager? = nil,
                projections: VaultDeletionProjectionHandler = VaultDeletionProjectionHandler(),
                callbacks: VaultSyncSessionCallbacks = VaultSyncSessionCallbacks(),
                clock: @escaping @Sendable () -> Date = { Date() }) {
        let cache = cache ?? VaultCacheManager(store: store)
        self.store = store
        self.dialer = dialer
        resolver = VaultAddressResolver(lookup: lookup, clock: clock)
        self.localDevice = localDevice
        self.localName = localName
        hello = BEPHello(deviceName: localName, clientName: "Luna Vault", clientVersion: clientVersion)
        self.cache = cache
        fetcher = VaultBlockFetcher(store: store, cache: cache)
        writer = VaultLocalChangeWriter(store: store, cache: cache, localDevice: localDevice,
                                        projections: projections)
        self.callbacks = callbacks
        self.clock = clock
    }

    public var currentState: VaultSyncSessionState { state }
    public var isConnected: Bool {
        switch state {
        case .connected, .syncing, .awaitingFolder: return connection != nil
        default: return false
        }
    }
    public var availableFolders: [VaultRemoteFolder] { offeredFolders }
    public var sentBytesByFile: [String: Int64] { sentBytes }

    public func start(forceLookup: Bool = false) async throws {
        // Foreground sync, transfers and the Mac browser can arrive during the same dial.
        if let startTask { return try await startTask.value }
        if isConnected, !forceLookup { return }
        let generation = startGeneration
        let task = Task {
            defer { if startGeneration == generation { startTask = nil } }
            try await openConnection(forceLookup: forceLookup)
        }
        startTask = task
        try await task.value
    }

    /// A dial in progress may still have candidates from the previous mode.
    public func applyNetworkMode(_ mode: VaultNetworkMode) async {
        guard startTask != nil || activeAddress.map({ !mode.allows($0) }) == true else { return }
        await stop(reason: "Mac connection preference changed")
    }

    private func openConnection(forceLookup: Bool) async throws {
        try Task.checkCancellation()
        await closeConnection(reason: "Reconnect")
        try Task.checkCancellation()
        guard let peer = try store.peer() else {
            await setState(.offline("Not paired"))
            throw VaultSyncSessionError.notPaired
        }
        _ = try store.purgeStaleGenerations()
        await setState(.resolving)
        let addresses: [VaultPeerAddress]
        do { addresses = try await resolver.addresses(for: peer, forceRefresh: forceLookup) }
        catch {
            try Task.checkCancellation()
            await setState(.offline(String(describing: error)))
            throw error
        }
        let routeTypes = addresses.map(\.transportName).joined(separator: ", ")
        Self.log.notice("Mac connection routes: \(routeTypes, privacy: .public)")
        var failures: [String] = []
        for address in addresses {
            try Task.checkCancellation()
            await setState(.connecting(address))
            let route = address.transportName
            Self.log.notice("Trying Mac connection over \(route, privacy: .public)")
            do {
                let stream = try await dialer.dial(address, expecting: peer.deviceID)
                if Task.isCancelled { stream.close(); throw CancellationError() }
                let candidate = BEPConnection(stream: stream, peerDevice: peer.deviceID,
                                              localHello: hello, delegate: self)
                announcedClients.removeAll()
                activeAddress = address
                connection = candidate
                await setState(peer.isFolderAccepted ? .syncing : .awaitingFolder)
                let hello = try await candidate.start()
                try Task.checkCancellation()
                // This hello arrives after the normal BEP certificate pin check.
                // Keep user-entered routes and learn current routes for that Mac.
                let routes = hello.connectionAddresses.compactMap(VaultPeerAddress.init(syncthingURL:))
                if !routes.isEmpty, var current = try store.peer(), current.deviceID == peer.deviceID {
                    var seen = Set<VaultPeerAddress>()
                    // The Mac may send a LAN-only hello while its Iroh listener restarts.
                    let replacesIroh = routes.contains(where: \.isIroh)
                    let manual = current.manualAddresses.filter { !replacesIroh || !$0.isIroh }
                    let combined = (routes + manual).filter { seen.insert($0).inserted }
                    // Reserve space for remote routes before truncating old LAN hints.
                    let remote = combined.filter {
                        if case .tailscale = $0.classifyingTailscaleIP { return true }
                        return $0.isIroh
                    }
                    let reserved = Set(remote.sorted { $0.isIroh && !$1.isIroh }.prefix(24))
                    var remaining = 24 - reserved.count
                    current.manualAddresses = combined.filter {
                        if reserved.contains($0) { return true }
                        guard remaining > 0 else { return false }
                        remaining -= 1
                        return true
                    }
                    try store.savePeer(current)
                    let hasIroh = current.manualAddresses.contains(where: \.isIroh)
                    Self.log.notice("Saved Mac routes with direct Iroh available: \(hasIroh, privacy: .public)")
                }
                let entries = try store.announcedIndexEntries()
                try await candidate.send(clusterConfig: clusterConfig(peer: peer, entries: entries))
                if peer.isFolderAccepted {
                    try await candidate.send(index: BEPIndex(
                        folder: peer.folderID, files: entries,
                        lastSequence: entries.map(\.sequence).max() ?? 0, isUpdate: false))
                }
                // A successful write is not an acknowledgement from the Mac.
                // The first accepted index below establishes connection readiness.
                await resolver.succeeded(address, for: peer.deviceID)
                try Task.checkCancellation()
                Self.log.notice("Mac handshake completed over \(route, privacy: .public)")
                return
            } catch {
                try Task.checkCancellation()
                await resolver.failed(address, for: peer.deviceID)
                try Task.checkCancellation()
                Self.log.notice("Mac connection failed over \(route, privacy: .public): \(String(describing: error), privacy: .private)")
                if let transportError = error as? VaultTransportError, transportError == .localNetworkDenied, addresses.count == 1 {
                    await setState(.offline(transportError.localizedDescription))
                    throw transportError
                }
                failures.append("\(address): \(String(describing: error))")
                await closeConnection(reason: "Dial failed")
            }
        }
        try Task.checkCancellation()
        let error = VaultSyncSessionError.allAddressesFailed(failures)
        await setState(.offline("Connection failed"))
        throw error
    }

    public func announce(client: LunaMacClient) async throws {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection else { throw VaultSyncSessionError.noConnection }
        guard !announcedClients.contains(client) else { return }
        try await connection.announce(client: client)
        announcedClients.insert(client)
    }

    public func musicRequest(_ payload: Data) async throws -> Data {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection else { throw VaultSyncSessionError.noConnection }
        return try await connection.musicRequest(payload)
    }



    public func vaultCommand(_ request: VaultMacCommand.Request, mac: DeviceID,
                             input: @escaping CommandInputProvider) async throws -> Data {
        try Task.checkCancellation()
        guard try store.peer()?.deviceID == mac else { throw VaultMacCommand.Failure("The paired Mac has changed.") }
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        try Task.checkCancellation()
        guard try store.peer()?.deviceID == mac, let connection else { throw VaultSyncSessionError.noConnection }
        commandInput = input
        let response = try await connection.vaultCommand(request)
        guard self.connection === connection, try store.peer()?.deviceID == mac else {
            throw VaultSyncSessionError.noConnection
        }
        return response
    }

    public func macStorage(refresh: Bool = false) async throws -> LunaMacStorageSnapshot {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection else { throw VaultSyncSessionError.noConnection }
        return try await connection.macStorage(refresh: refresh)
    }

    public func browseMac(_ request: VaultMacBrowseRequest) async throws -> VaultMacBrowseResponse {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection else { throw VaultSyncSessionError.noConnection }
        return try await connection.browseMac(request)
    }

    /// Capture the accepted file version and authenticated connection for a player.
    public func mediaSource(named name: String) async throws -> VaultMediaSource {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection, let peer = try store.peer(), peer.isFolderAccepted,
              let file = try store.file(named: name), file.type == .file,
              !file.deleted, !file.invalid else { throw VaultBlockFetchError.unavailable }
        let reader = try VaultMediaBlockReader(blocks: file.blocks, size: file.size) { index, block in
            try await connection.request(folder: peer.folderID, name: name, block: block, blockNo: Int32(index))
        }
        return VaultMediaSource(identity: "\(peer.deviceID)/\(peer.folderID)/\(name)", name: name, size: file.size) {
            try await reader.read(offset: $0, length: $1)
        }
    }

    public func macMediaSource(path: String) async throws -> VaultMediaSource {
        let response = try await browseMac(VaultMacBrowseRequest(.stat, path: path))
        guard let file = response.entries.first, !file.isDirectory, file.size > 0,
              !file.version.isEmpty, file.path == URL(fileURLWithPath: path).standardizedFileURL.path,
              let peer = try store.peer() else { throw VaultBlockFetchError.invalidFile }
        return VaultMediaSource(identity: "\(peer.deviceID)/mac/\(path)", name: path, size: file.size) { [self] offset, length in
            guard offset >= 0, length > 0, length <= VaultMacBrowseProtocol.chunkSize,
                  offset < file.size, Int64(length) <= file.size - offset else { throw VaultBlockFetchError.invalidFile }
            guard try store.peer()?.deviceID == peer.deviceID else { throw VaultBlockFetchError.unavailable }
            let response = try await browseMac(VaultMacBrowseRequest(.read, path: path, offset: offset,
                length: length, version: file.version))
            guard let data = response.data, data.count == length else { throw VaultBlockFetchError.unavailable }
            return data
        }
    }

    /// Temporary, unindexed download. Ownership of the returned directory passes
    /// to the preview presenter, which removes it when Quick Look closes.
    public func downloadMacFile(path: String, progress: VaultTransferProgressHandler? = nil) async throws -> URL {
        if !isConnected { try await start() }
        try await waitForInitialIndex()
        guard let connection else { throw VaultSyncSessionError.noConnection }
        // Keep every range on the same authenticated session. A reconnect must
        // fail this transfer, rather than silently switching peers mid-file.
        return try await VaultMacFileTransfer.receive(path: path, progress: progress) {
            try await connection.browseMac($0)
        }
    }

    public func stop(reason: String = "Background") async {
        startGeneration &+= 1
        let generation = startGeneration
        startTask?.cancel()
        startTask = nil
        await closeConnection(reason: reason)
        if generation == startGeneration, startTask == nil, connection == nil { await setState(.idle) }
    }

    public func acceptFolder(id: String, label: String? = nil) async throws {
        guard var peer = try store.peer() else { throw VaultSyncSessionError.notPaired }
        guard let offered = offeredFolders.first(where: { $0.id == id }) else {
            throw VaultSyncSessionError.folderNotOffered(id)
        }
        peer.folderID = id
        peer.folderLabel = label ?? offered.label
        try store.savePeer(peer)
        try await start(forceLookup: true)
    }

    @discardableResult
    public func waitForInitialIndex(timeout: TimeInterval = 20) async throws -> Bool {
        if let startTask { try await startTask.value }
        let deadline = clock().addingTimeInterval(max(0, timeout))
        while !receivedInitialIndex {
            guard isConnected else { throw VaultSyncSessionError.noConnection }
            guard clock() < deadline else {
                await closeConnection(reason: "Initial index timed out")
                await setState(.offline("Initial index timed out"))
                throw VaultSyncSessionError.initialIndexTimedOut
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        return true
    }

    public func announcePendingChanges() async throws {
        guard let connection, let peer = try store.peer() else { throw VaultSyncSessionError.noConnection }
        guard peer.isFolderAccepted else { throw VaultSyncSessionError.folderNotAccepted }
        // Cached files were already announced at connect time. Re-announcing
        // them makes the Mac re-hash every previous upload before the next one.
        let pending = Set(try store.pendingLocalChanges().map(\.name))
        let entries = try store.announcedIndexEntries().filter { pending.contains($0.name) }
        guard !entries.isEmpty else { return }
        try await connection.send(index: BEPIndex(
            folder: peer.folderID, files: entries,
            lastSequence: entries.map(\.sequence).max() ?? 0,
            prevSequence: 0, isUpdate: true))
    }

    @discardableResult
    public func addFile(at sourceURL: URL, named name: String, now: Date = Date()) async throws -> VaultFileRecord {
        let record = try writer.addFile(at: sourceURL, named: name, now: now)
        if isConnected { try? await announcePendingChanges() }
        return record
    }

    @discardableResult
    public func addDirectory(named name: String, now: Date = Date()) async throws -> VaultFileRecord {
        let record = try writer.addDirectory(named: name, now: now)
        if isConnected { try? await announcePendingChanges() }
        return record
    }

    /// Stage every entry before announcing the folder. Paths stay relative to
    /// the selected folder's parent so the same hierarchy appears on the Mac.
    public func addFolder(at sourceURL: URL, now: Date = Date()) async throws -> [String] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                         .contentModificationDateKey]
        let root = sourceURL.standardizedFileURL
        var entries: [(URL, String, Bool, Date)] = []
        func collect(_ url: URL, name: String) throws {
            try BEPFileInfo.validateName(name)
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { throw VaultLocalWriteError.unsupportedEntry(name) }
            let directory = values.isDirectory == true
            guard directory || values.isRegularFile == true else { throw VaultLocalWriteError.unsupportedEntry(name) }
            entries.append((url, name, directory, values.contentModificationDate ?? now))
            if directory {
                for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys)).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    // The Mac scanner also excludes hidden entries. Do not
                    // leave an invisible upload pending forever for .DS_Store.
                    if child.lastPathComponent.hasPrefix(".") { continue }
                    try collect(child, name: name + "/" + child.lastPathComponent.precomposedStringWithCanonicalMapping)
                }
            }
        }
        try collect(root, name: root.lastPathComponent.precomposedStringWithCanonicalMapping)
        let deleting = Set(try store.pendingLocalChanges().filter { $0.kind == .delete }.map(\.name))
        for (_, name, directory, _) in entries {
            if deleting.contains(name) { throw VaultLocalWriteError.deletionPending(name) }
            if let existing = try store.file(named: name), !existing.deleted,
               !(directory && existing.type == .directory) {
                throw VaultLocalWriteError.fileAlreadyExists(name)
            }
        }
        var names: [String] = []
        for (url, name, directory, modified) in entries {
            try Task.checkCancellation()
            if directory {
                if let existing = try store.file(named: name), !existing.deleted { continue }
                _ = try writer.addDirectory(named: name, modified: modified, now: now)
            }
            else { _ = try writer.addFile(at: url, named: name, now: now) }
            names.append(name)
        }
        if isConnected { try? await announcePendingChanges() }
        return names
    }

    @discardableResult
    public func deleteFile(named name: String, now: Date = Date()) async throws -> VaultFileRecord? {
        let record = try await writer.deleteFile(named: name, now: now)
        if record != nil, isConnected { try? await announcePendingChanges() }
        return record
    }

    public func deleteItem(named name: String, now: Date = Date()) async throws {
        try BEPFileInfo.validateName(name)
        guard let record = try store.file(named: name), !record.deleted else { return }
        var names: [String] = []
        func collect(_ current: VaultFileRecord) throws {
            if current.type == .directory {
                for child in try store.children(of: current.name) { try collect(child) }
            }
            names.append(current.name)
        }
        try collect(record)
        let pendingAdds = Set(try store.pendingLocalChanges().filter { $0.kind == .add }.map(\.name))
        let interruptsUpload = names.contains(where: { pendingAdds.contains($0) })
        if interruptsUpload { await closeConnection(reason: "File deleted") }
        for entry in names { _ = try await writer.deleteFile(named: entry, now: now) }
        if interruptsUpload {
            await setState(.offline("File deleted"))
            try? await start()
        } else if isConnected { try? await announcePendingChanges() }
    }

    /// Aborts the current transfer before replacing a pending add with a
    /// durable deletion. The Mac confirms the tombstone even if its final
    /// block raced with cancellation and was already installed.
    public func cancelPendingUpload(named name: String) async throws {
        let changes = try store.pendingLocalChanges()
        let affected = changes.filter {
            $0.kind == .add && ($0.name == name || $0.name.hasPrefix(name + "/"))
        }.map(\.name).sorted { $0.count > $1.count }
        guard !affected.isEmpty else { throw VaultSyncSessionError.uploadCancelled }
        await closeConnection(reason: "Upload cancelled")
        for entry in affected { _ = try await writer.deleteFile(named: entry) }
        await setState(.offline("Upload cancelled"))
        try? await start()
    }

    @discardableResult
    public func fetchFile(named name: String, to destination: VaultBlockDestination = .cache(pinned: false),
                          now: Date = Date(), progress: VaultTransferProgressHandler? = nil) async throws -> URL {
        guard let connection, let peer = try store.peer(), peer.isFolderAccepted else {
            throw VaultSyncSessionError.noConnection
        }
        guard let file = try store.file(named: name) else { throw VaultBlockFetchError.unavailable }
        return try await fetcher.fetch(file, folderID: peer.folderID, from: connection,
                                       to: destination, now: now, progress: progress)
    }

    @discardableResult
    public func refreshInvalidatedCache(now: Date = Date()) async -> [String] {
        let names = invalidatedCacheNames.sorted()
        var refreshed: [String] = []
        for name in names {
            if Task.isCancelled { break }
            do {
                _ = try await fetchFile(named: name, now: now)
                invalidatedCacheNames.remove(name)
                refreshed.append(name)
            } catch {
                continue
            }
        }
        return refreshed
    }

    @discardableResult
    public func evictExpiredCache(now: Date = Date()) throws -> [String] {
        try cache.evictExpired(now: now)
    }

    // MARK: BEPConnectionDelegate

    public func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {
        guard self.connection === connection, let peer = try? store.peer() else { return }
        let folders = clusterConfig.folders
            .filter { folder in folder.devices.contains(where: { $0.id == localDevice }) }
            .map { VaultRemoteFolder(id: $0.id, label: $0.label) }
        offeredFolders = folders
        await callbacks.foldersChanged(folders)
        guard peer.isFolderAccepted else { return }
        guard folders.contains(where: { $0.id == peer.folderID }) else {
            await connection.close(reason: "The Mac has not shared this folder with this iPhone")
            return
        }
        guard let folder = clusterConfig.folders.first(where: { $0.id == peer.folderID }),
              let peerState = folder.devices.first(where: { $0.id == peer.deviceID }) else { return }
        if peerState.indexID != 0, peerState.indexID != peer.theirIndexID {
            try? store.forgetTheirIndex()
            try? store.updateTheirIndexState(indexID: peerState.indexID, maxSequence: 0)
        }
    }

    public func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {
        guard self.connection === connection, let peer = try? store.peer(),
              peer.isFolderAccepted, index.folder == peer.folderID else { return }
        do {
            let result = try store.applyIndex(index, ourShortID: localDevice.shortID, now: clock())
            for name in result.cacheInvalidated {
                try? cache.removeMaterial(name)
                invalidatedCacheNames.insert(name)
            }
            for name in result.confirmed { try? cache.setPinned(false, name: name) }
            for name in result.confirmed {
                servedBlockOffsets.removeValue(forKey: name)
                sentBytes.removeValue(forKey: name)
            }
            if !index.isUpdate {
                if !receivedInitialIndex { Self.log.notice("Received Mac file index") }
                receivedInitialIndex = true
                try store.recordConnected(at: clock())
                await setState(.connected)
            }
            await callbacks.indexApplied(result)
        } catch {
            await connection.close(reason: "Invalid index")
        }
    }

    public func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
        if request.folder == VaultMacCommand.inputFolder {
            guard self.connection === connection, let mac = try? store.peer()?.deviceID, let commandInput,
                  let range = try? VaultMacCommand.InputRange(wire: request) else { return .failure(.noSuchFile) }
            do {
                let data = try await commandInput(range, mac)
                guard self.connection === connection, try store.peer()?.deviceID == mac else { return .failure(.noSuchFile) }
                return .success(VaultMacCommand.block(data))
            } catch { return .failure(.invalidFile) }
        }
        guard self.connection === connection, let peer = try? store.peer(),
              request.folder == peer.folderID,
              let record = try? store.file(named: request.name),
              record.isCachedCurrent,
              let block = record.block(atOffset: request.offset),
              block.size == request.size, block.hash == request.hash,
              let url = try? cache.cachedURL(for: record) else {
            return .failure(.noSuchFile)
        }
        do {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            try input.seek(toOffset: UInt64(request.offset))
            let data = try input.read(upToCount: Int(request.size)) ?? Data()
            guard data.count == Int(request.size), SHA256Digest.hash(data) == request.hash else {
                return .failure(.invalidFile)
            }
            return .success(data)
        } catch {
            return .failure(.generic)
        }
    }

    public func connection(_ connection: BEPConnection, didSend request: BEPRequest,
                           byteCount: Int) async {
        guard self.connection === connection,
              let record = try? store.file(named: request.name),
              record.origin == .localPending, !record.deleted,
              let block = record.block(atOffset: request.offset),
              block.size == request.size, block.hash == request.hash
        else { return }
        if servedBlockOffsets[request.name, default: []].insert(request.offset).inserted {
            sentBytes[request.name, default: 0] = min(record.size, sentBytes[request.name, default: 0] + Int64(byteCount))
        }
    }

    public func connection(_ connection: BEPConnection, didReceive downloadProgress: BEPDownloadProgress) async {
        guard self.connection === connection, let peer = try? store.peer(),
              downloadProgress.folder == peer.folderID else { return }
        for update in downloadProgress.updates where !update.isForget {
            guard let record = try? store.file(named: update.name),
                  record.origin == .localPending, !record.deleted, record.version == update.version else { continue }
            let blocks = record.blocks
            for index in update.blockIndexes where blocks.indices.contains(index) {
                let block = blocks[index]
                if servedBlockOffsets[update.name, default: []].insert(block.offset).inserted {
                    sentBytes[update.name, default: 0] = min(record.size,
                        sentBytes[update.name, default: 0] + Int64(block.size))
                }
            }
        }
    }

    public func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {
        guard self.connection === connection else { return }
        self.connection = nil
        activeAddress = nil
        receivedInitialIndex = false
        servedBlockOffsets.removeAll()
        sentBytes.removeAll()
        if state != .idle { await setState(.offline(error.map { String(describing: $0) } ?? "Disconnected")) }
    }

    private func clusterConfig(peer: VaultPeerRecord, entries: [BEPFileInfo]) -> BEPClusterConfig {
        guard peer.isFolderAccepted else { return BEPClusterConfig(folders: []) }
        let local = BEPDevice(id: localDevice, name: localName, compression: .never,
                              maxSequence: entries.map(\.sequence).max() ?? 0, indexID: peer.ourIndexID)
        let remote = BEPDevice(id: peer.deviceID, name: peer.name, compression: .metadata,
                               maxSequence: peer.theirMaxSequence, indexID: peer.theirIndexID)
        return BEPClusterConfig(folders: [
            BEPFolder(id: peer.folderID, label: peer.folderLabel, devices: [local, remote])
        ])
    }

    private func closeConnection(reason: String) async {
        let old = connection
        connection = nil
        activeAddress = nil
        receivedInitialIndex = false
        servedBlockOffsets.removeAll()
        sentBytes.removeAll()
        if let old { await old.close(reason: reason) }
    }

    private func setState(_ newState: VaultSyncSessionState) async {
        guard state != newState else { return }
        state = newState
        await callbacks.stateChanged(newState)
    }
}
