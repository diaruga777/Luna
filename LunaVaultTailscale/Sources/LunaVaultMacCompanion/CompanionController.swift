import AppKit
import Foundation
import LunaVaultBEP
import LunaVaultMacPeer
import LunaVaultTailscale

final class CompanionController: @unchecked Sendable {
    private let lock = NSLock()
    private let scanQueue = DispatchQueue(label: "LunaMac.folderScan", qos: .utility)
    private let stateURL: URL
    private let transport: LunaVaultGoTransport
    private var folderURL: URL
    private var status = "Starting…"
    private var listenerIdentity: DeviceID?
    private var pairingUntil = Date.distantPast
    private var irohAddress: VaultPeerAddress?
    private var listener: LunaVaultGoListener?
    private var active = CompanionSessions()
    private let account: CompanionAccountGate
    private let commands: CompanionCommandService
    private var commandGeneration: UUID
    private static let commandPairingKey = "LunaVaultCompanion.commandPairing"
    private var configuredClients: Set<LunaMacClient>
    private var selectedGeneration = 0

    var isPaired: Bool { account.trustedDevice != nil }
    var clients: [LunaMacClient] { lock.withLock { LunaMacClient.allCases.filter { configuredClients.contains($0) } } }
    var sharedFolderPath: String { lock.withLock { folderURL.path } }
    var pairingWindowOpen: Bool { lock.withLock { Date() < pairingUntil } }

    func pairingCode() async -> String? {
        let (listener, identity, remote) = lock.withLock { (self.listener, listenerIdentity, irohAddress) }
        guard let listener, let identity else { return nil }
        // Re-read interfaces so turning on Tailscale updates the visible code.
        let tcp = await listener.announcedAddresses.compactMap(VaultPeerAddress.init(syncthingURL:))
        let code = VaultPairingCode(deviceID: identity, addresses: tcp.map(\.classifyingTailscaleIP) + [remote].compactMap { $0 })
        return code.addresses.isEmpty ? nil : code.text
    }
    var statusText: String { CompanionFileAccess.shared.statusMessage ?? lock.withLock { status } }
    init(registry: CompanionCommandRegistry) {
        stateURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Luna Vault", isDirectory: true)
        folderURL = UserDefaults.standard.url(forKey: "LunaVaultCompanion.folder")
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Luna Vault")
        let trusted = UserDefaults.standard.string(forKey: "LunaVaultCompanion.trustedDevice").flatMap { try? DeviceID(string: $0) }
        account = CompanionAccountGate(trustedDevice: trusted)
        commands = CompanionCommandService(root: stateURL.appendingPathComponent("Command Jobs", isDirectory: true),
            registry: registry)
        let saved = UserDefaults.standard.dictionary(forKey: Self.commandPairingKey)
        let generation = saved?["device"] as? String == trusted?.description
            ? (saved?["generation"] as? String).flatMap(UUID.init(uuidString:)) : nil
        commandGeneration = generation ?? UUID()
        // Version 1 extends existing approved identities without another prompt.
        configuredClients = trusted == nil ? [] : Set((UserDefaults.standard.stringArray(forKey: "LunaMac.configuredClients") ?? []).compactMap(LunaMacClient.init(rawValue:)))
        transport = LunaVaultGoTransport(configuration: .init(stateDirectory: stateURL.appendingPathComponent("Identity")))
        if let trusted { persistCommandPairing(trusted) }
    }
    private func persistCommandPairing(_ device: DeviceID) {
        UserDefaults.standard.set(["device": device.description, "generation": commandGeneration.uuidString,
            "version": 1], forKey: Self.commandPairingKey)
    }
    private func authorizesCommands(from device: DeviceID, generation: UUID) -> Bool {
        lock.withLock { commandGeneration == generation && account.trustedDevice == device }
    }
    func shutdown() async { await commands.shutdown() }
    func openPairingWindow() { lock.withLock { pairingUntil = Date().addingTimeInterval(300) } }
    func forgetConnection() {
        let (old, revoked) = lock.withLock { () -> ([(BEPConnection, CompanionBEPDelegate)], UUID) in
            let revoked = commandGeneration
            commandGeneration = UUID()
            account.reset(); configuredClients.removeAll(); selectedGeneration += 1
            pairingUntil = Date().addingTimeInterval(300)
            UserDefaults.standard.removeObject(forKey: "LunaVaultCompanion.trustedDevice")
            UserDefaults.standard.removeObject(forKey: Self.commandPairingKey)
            UserDefaults.standard.removeObject(forKey: "LunaMac.configuredClients")
            let old = Array(active.values); active.removeAll(); status = "Ready to Connect"
            return (old, revoked)
        }
        for connection in old { connection.1.revoke(); connection.0.stream.close() }
        Task {
            await commands.revoke(generation: revoked)
            for connection in old { await connection.0.close(reason: "Connection forgotten on Mac") }
        }
    }
    private func clientStarted(_ client: LunaMacClient, device: DeviceID, generation: Int) {
        lock.withLock {
            guard account.trustedDevice == device, selectedGeneration == generation else { return }
            configuredClients.insert(client)
            UserDefaults.standard.set(configuredClients.map(\.rawValue).sorted(), forKey: "LunaMac.configuredClients")
        }
    }
    func selectFolder(_ url: URL) {
        lock.withLock { folderURL = url; selectedGeneration += 1; status = "Folder selected: \(url.lastPathComponent). Reconnect the iPhone to refresh." }
        UserDefaults.standard.set(url, forKey: "LunaVaultCompanion.folder")
        Task {
            let old = lock.withLock { let old = Array(active.values); active.removeAll(); return old }
            for connection in old { await connection.0.close(reason: "Shared folder changed") }
        }
    }
    func start() {
        openPairingWindow()
        Task {
            while !Task.isCancelled {
                do { try await serve() }
                catch { lock.withLock { status = "Reconnecting…" } }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func serve() async throws {
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        let localID = try transport.identity()
        let listener: LunaVaultGoListener
        do { listener = try await transport.listen(bindAddress: "0.0.0.0:49200") }
        catch { listener = try await transport.listen(bindAddress: "0.0.0.0:0") }
        defer { listener.close() }
        let direct = VaultIrohTransport(directory: stateURL.appendingPathComponent("Identity"))
        lock.withLock {
            self.listener = listener
            listenerIdentity = localID
            status = account.trustedDevice == nil ? "Ready to Connect" : "Waiting for Apps"
        }
        let boundAddresses = await listener.announcedAddresses.compactMap(VaultPeerAddress.init(syncthingURL:))
        guard case .tcp(_, let port) = boundAddresses.first else {
            throw VaultTransportError.internalError("The listener did not report its bound port.")
        }
        let advertisement = await VaultNearbyMac.advertise(device: localID, port: port)
        let remote = Task { await maintainRemoteListener(direct, port: port) }
        do {
            while true {
                let accepted = try await listener.accept()
                Task { await self.handle(accepted, localID: localID) }
            }
        } catch {
            await advertisement.stop()
            remote.cancel()
            try? await direct.stop()
            await remote.value
            lock.withLock { self.listener = nil; irohAddress = nil; listenerIdentity = nil }
            throw error
        }
    }

    private func maintainRemoteListener(_ direct: VaultIrohTransport, port: UInt16) async {
        while !Task.isCancelled {
            lock.withLock { irohAddress = nil }
            if let route = try? await direct.listen(port: port) {
                if !Task.isCancelled {
                    lock.withLock { irohAddress = route }
                    await direct.waitForListenerToClose()
                }
                try? await direct.stop()
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    private func handle(_ accepted: VaultAcceptedPeer, localID: DeviceID) async {
        let allowed = lock.withLock { account.allows(accepted.device, pairingOpen: Date() < pairingUntil) }
        guard allowed else { accepted.stream.close(); return }
        var openedConnection: BEPConnection?
        do {
            let (folder, generation, commandEpoch) = lock.withLock { (folderURL, selectedGeneration, commandGeneration) }
            // Reuse the durable snapshot for the handshake; refresh it after services are ready.
            let index = try CompanionIndex(databaseURL: stateURL.appendingPathComponent("companion.sqlite"))
            let device = accepted.device
            let paired: @Sendable () -> Bool = { [weak self] in
                self?.authorizesCommands(from: device, generation: commandEpoch) == true
            }
            let delegate = CompanionBEPDelegate(rootURL: folder, index: index, localDevice: localID,
                folderID: "vault", stateURL: stateURL, commandRequest: { [commands] request, connection, serving in
                    await commands.respond(to: request, on: connection, generation: commandEpoch,
                        authorized: { serving() && paired() }, paired: paired, vaultRoot: folder)
                }, clientStarted: { [weak self] client in
                    self?.clientStarted(client, device: device, generation: generation)
                })
            let advertised: [String]
            if account.trustedDevice == accepted.device {
                let (activeListener, directAddress) = lock.withLock { (listener, irohAddress) }
                let tcp = await activeListener?.announcedAddresses.compactMap(VaultPeerAddress.init(syncthingURL:)) ?? []
                let routes = tcp.map(\.classifyingTailscaleIP) + [directAddress].compactMap { $0 }
                advertised = VaultPairingCode(deviceID: localID, addresses: routes).addresses.map(\.description)
            } else { advertised = [] }
            let connection = BEPConnection(stream: accepted.stream, peerDevice: accepted.device,
                localHello: BEPHello(deviceName: Host.current().localizedName ?? "Luna Mac", clientName: "Luna Mac", clientVersion: "1.0", connectionAddresses: advertised),
                delegate: delegate)
            openedConnection = connection
            let hello = try await connection.start()
            let accountGeneration = account.generation
            if account.trustedDevice != accepted.device {
                let approved = await MainActor.run {
                    NSApp.activate(ignoringOtherApps: true)
                    let alert = NSAlert()
                    alert.messageText = "Allow this device to connect?"
                    alert.informativeText = "\(hello.deviceName) can browse your files, sync \(folder.path), and run commands as you. Devices sharing your iCloud Keychain also get access.\n\nDevice ID: \(accepted.device.description)"
                    alert.addButton(withTitle: "Allow"); alert.addButton(withTitle: "Don’t Allow")
                    return alert.runModal() == .alertFirstButtonReturn
                }
                guard approved else { await connection.close(reason: "Pairing rejected on Mac"); return }
                let saved = lock.withLock { () -> Bool in
                    guard generation == selectedGeneration, account.approve(accepted.device, generation: accountGeneration) else { return false }
                    pairingUntil = .distantPast
                    UserDefaults.standard.set(accepted.device.description, forKey: "LunaVaultCompanion.trustedDevice")
                    persistCommandPairing(accepted.device)
                    return true
                }
                guard saved else { await connection.close(reason: "Another Luna account is already connected"); return }
            }
            guard lock.withLock({ generation == selectedGeneration && account.trustedDevice == accepted.device }) else {
                await connection.close(reason: "Shared folder changed"); return
            }
            let connectionID = UUID()
            let registration = lock.withLock { () -> (Bool, (BEPConnection, CompanionBEPDelegate)?) in
                guard generation == selectedGeneration, account.trustedDevice == accepted.device else { return (false, nil) }
                return (true, active.insert((connection, delegate), for: connectionID))
            }
            guard registration.0 else { await connection.close(reason: "Connection changed"); return }
            // A menu-bar app has no visible window during phone transfers.
            // Without this activity macOS can nap the process and demote its
            // TCP sockets to background/LEDBAT, even while serving file bytes.
            // Keep the assertion through the async writes and Go TLS drain,
            // rather than ending it as soon as a disk read finishes. Idle
            // system sleep remains allowed, and closed/replaced peers release it.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Serving a paired Luna app")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            if let retired = registration.1 {
                // A trusted reconnect must make progress even if half-open
                // sessions from the previous network have filled the limit.
                retired.1.revoke()
                retired.0.stream.close()
                await retired.0.close(reason: "Replaced by a newer connection")
            }
            defer {
                delegate.revoke()
                connection.stream.close()
                lock.withLock {
                    active.removeValue(forKey: connectionID)
                    status = active.isEmpty ? "Apps Offline" : "Connected"
                }
            }
            try index.prepareSnapshot(root: folder)
            try await CompanionInitialExchange.send(connection: connection, delegate: delegate, index: index,
                config: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: folder.lastPathComponent,
                    devices: [BEPDevice(id: localID, name: "Luna Mac"), BEPDevice(id: accepted.device, name: hello.deviceName)])]))
            lock.withLock { status = "Connected" }
            let scanner = CompanionFolderScanner(rootURL: folder, deviceShortID: localID.shortID)
            var lastScan: [CompanionFileRecord]?
            while !(await connection.isClosed) {
                guard lock.withLock({ active[connectionID]?.0 === connection && generation == selectedGeneration }) else { return }
                do {
                    try await CompanionFileAccess.shared.checkDirectory(folder.deletingLastPathComponent())
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try await CompanionFileAccess.shared.checkDirectory(folder)
                    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Music"), withIntermediateDirectories: true)
                    try await CompanionFileAccess.shared.checkTree(folder)
                    let indexed = try index.all()
                    // Filesystem enumeration/hashing may stall on a mounted or
                    // protected folder. Never occupy the Swift executor needed
                    // by connection timers and Music requests.
                    let scan: [CompanionFileRecord] = try await withCheckedThrowingContinuation { continuation in
                        scanQueue.async { [self] in
                            guard lock.withLock({ active[connectionID]?.0 === connection && generation == selectedGeneration }) else {
                                continuation.resume(throwing: BEPStreamError.closed); return
                            }
                            continuation.resume(with: Result {
                                try scanner.scan(previous: Dictionary(uniqueKeysWithValues: indexed.map { ($0.name, $0) }))
                            })
                        }
                    }
                    guard lock.withLock({ active[connectionID]?.0 === connection && generation == selectedGeneration }),
                          !(await connection.isClosed) else { return }
                    if scan != lastScan {
                        try index.reconcileScan(scan, deviceShortID: localID.shortID)
                        let updated = try index.all()
                        try await connection.send(index: BEPIndex(folder: "vault", files: updated,
                            lastSequence: updated.map(\.sequence).max() ?? 0, isUpdate: false))
                        lastScan = scan
                    }
                } catch {
                    if await connection.isClosed { return }
                    // A Vault folder problem must not take down the shared
                    // authenticated channel used by Music.
                    lock.withLock { status = "Connected. Folder sync: \(error.localizedDescription)" }
                }
                try await Task.sleep(for: .seconds(5))
            }
        } catch {
            if let openedConnection { await openedConnection.close(reason: error.localizedDescription) }
            else { accepted.stream.close() }
            lock.withLock { status = "Connection failed: \(error)" }
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T { lock(); defer { unlock() }; return body() }
}
