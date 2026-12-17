//
//  PluginBluetoothCenter.swift
//  LunaPluginTransport
//

import Foundation
import LunaAppConfig
import LunaPluginKit
import LunaPluginRuntime
import LunaStorage
import os

/// One `onBluetooth` event, as the hook's argument (§10.1).
struct PluginBluetoothEvent: Encodable {
    let type: String
    let device: PluginBluetoothDevice?
    let restored: Bool?
    let error: String?
    let state: String?

    static func connected(_ device: PluginBluetoothDevice, restored: Bool) -> Self {
        Self(type: "connected", device: device, restored: restored, error: nil, state: nil)
    }
    static func disconnected(_ device: PluginBluetoothDevice, error: String?) -> Self {
        Self(type: "disconnected", device: device, restored: nil, error: error, state: nil)
    }
    static func paired(_ device: PluginBluetoothDevice) -> Self {
        Self(type: "paired", device: device, restored: nil, error: nil, state: nil)
    }
    static func unpaired(_ device: PluginBluetoothDevice) -> Self {
        Self(type: "unpaired", device: device, restored: nil, error: nil, state: nil)
    }
    static func stateChanged(_ state: PluginBluetoothState) -> Self {
        Self(type: "stateChanged", device: nil, restored: nil, error: nil, state: state.rawValue)
    }
}

/// What a hook that returns nothing answers with.
struct PluginBluetoothHookAnswer: Decodable {}

/// The radio for one declaring plugin (§10.1–10.2).
///
/// It owns one transport, scoped to the manifest's `services`; keeps a standing
/// connect to paired peripherals when the manifest asks for one; and turns
/// every link event into an `onBluetooth` invocation.
///
/// A `connected` invocation is the one that matters for correctness. It runs
/// under `BluetoothServiceLock` for the service, so the sibling Luna app's own
/// central cannot sweep the same window (§10.4), and inside a background lease,
/// so a hook woken by the radio finishes. A process that loses the lock stays
/// completely silent: the owner concludes the window.
public final class PluginBluetoothCenter: PluginBluetoothTransportDelegate {

    /// How long an `onBluetooth` invocation may take (§7.5).
    public static let hookTimeout: TimeInterval = 25
    /// A connected hook owns a complete serial batch, including EPUB preparation
    /// and nested exports. Match the reader's ten-minute window cap.
    public static let rendezvousTimeout: TimeInterval = 600

    private let logger = Logger(subsystem: LunaLogging.subsystem, category: "pluginBluetooth")
    public let pluginID: String

    private let declaration: PluginBluetoothDeclaration
    private let makers: any PluginTransportMaking
    private let pairing: (any PluginAccessoryPairing)?
    private let serviceLock: BluetoothServiceLock
    private let lease: (any PluginBackgroundLeasing)?
    private let pairedDevices: PluginPairedDeviceStore
    /// The `pairedDevice` field the manifest declares, so a pairing shows up in
    /// Settings without the plugin writing anything.
    private let pairedDeviceSettingKey: String?
    /// The manifest's settings schema, for the radio gate below.
    private let settingFields: [PluginSettingField]
    /// Set only by a test; production reads `PluginPlatformServices.invoker`.
    private let injectedInvoker: (any PluginHookInvoking)?

    private let queue = DispatchQueue(label: "com.hsanabria.luna.pluginBluetooth")
    private let lock = NSLock()
    /// Built on the first call that needs the radio, never at load.
    /// Instantiating a `CBCentralManager` is what raises the system Bluetooth
    /// prompt, and a plugin nobody set up must not raise one. State
    /// restoration still works: `startAll()` runs during launch, so a plugin
    /// that IS set up has its manager before iOS would restore it (TN3115).
    private var transport: (any PluginBluetoothTransporting)?
    private var session: PluginBluetoothSession?
    private var isStarted = false
    /// A foreground `connect(deviceId)` waiting for its link.
    private var connectWaiters: [String: (Result<PluginBluetoothSession, PluginTransportError>) -> Void] = [:]
    /// The tail of the event chain. Every `onBluetooth` invocation waits for
    /// the previous one to settle (§9): a `disconnected` running in JavaScript
    /// beside a `connected` sweep clobbers the module-level link a destination
    /// plugin keeps for its nested `export`.
    private var eventTail: Task<Void, Never>?

    public init(
        pluginID: String,
        declaration: PluginBluetoothDeclaration,
        makers: any PluginTransportMaking,
        pairedDevices: PluginPairedDeviceStore = PluginPairedDeviceStore(),
        pairedDeviceSettingKey: String? = nil,
        settingFields: [PluginSettingField] = [],
        invoker: (any PluginHookInvoking)? = nil
    ) {
        self.pluginID = pluginID
        self.declaration = declaration
        self.makers = makers
        pairing = declaration.pairing == .accessorySetupKit
            ? makers.makePairing(pluginID: pluginID) : nil
        // The first declared service is the one the lock arbitrates: a plugin
        // talks to one device over one link, whatever else it advertises.
        serviceLock = makers.makeServiceLock(
            serviceUUID: declaration.services.first ?? pluginID)
        lease = makers.makeLease()
        self.pairedDevices = pairedDevices
        self.pairedDeviceSettingKey = pairedDeviceSettingKey
        self.settingFields = settingFields
        injectedInvoker = invoker
    }

    /// The radio, built on first use and kept.
    private func radio() -> any PluginBluetoothTransporting {
        lock.lock()
        if let transport {
            lock.unlock()
            return transport
        }
        let transport = makers.makeTransport(pluginID: pluginID)
        self.transport = transport
        transport.transportDelegate = self
        lock.unlock()
        // Restoration can deliver an already-connected peripheral immediately.
        // Its sweep must have a delegate before the manager starts callbacks.
        transport.activate()
        return transport
    }

    /// The radio only if one was already built, so reading state raises no
    /// permission prompt of its own.
    private var existingRadio: (any PluginBluetoothTransporting)? {
        lock.lock()
        defer { lock.unlock() }
        return transport
    }

    private var invoker: (any PluginHookInvoking)? {
        injectedInvoker ?? PluginPlatformServices.invoker
    }

    /// The live session, for `luna.bluetooth.session()`. A hook the radio woke
    /// reads it, and so does an `export` call nested inside that hook.
    public var liveSession: PluginBluetoothSession? {
        lock.lock()
        defer { lock.unlock() }
        return session
    }

    public var state: PluginBluetoothState { existingRadio?.state ?? .unknown }

    // MARK: - Lifecycle

    /// Whether the radio may open at all.
    ///
    /// Two settings answers stand it down, and both matter on a fresh install:
    /// a plugin whose REQUIRED settings are unfilled has nothing to talk to,
    /// and an `enabled` toggle the user turned off is the user saying so. A
    /// scan is what triggers the system Bluetooth permission prompt, so a
    /// plugin nobody set up must never open one.
    public var isPermittedToStart: Bool {
        guard let settings = PluginPlatformServices.settings else { return false }
        for field in settingFields where field.isRequired {
            guard let json = settings.valueJSON(pluginID: pluginID, key: field.key),
                  json != "null", json != "\"\"", json != "false"
            else { return false }
        }
        guard settingFields.contains(where: { $0.key == "enabled" && $0.type == .toggle })
        else { return true }
        return settings.valueJSON(pluginID: pluginID, key: "enabled") == "true"
    }

    /// Opens the standing connect and the scan. Called at launch and at every
    /// foreground: a restored central becomes ready long after launch, and a
    /// reader's wake window is short.
    public func start() {
        lock.lock()
        isStarted = true
        lock.unlock()
        let radio = radio()
        guard radio.state == .poweredOn, liveSession?.isLive != true else { return }
        if declaration.standingConnect {
            for device in pairedDevices.devices(pluginID: pluginID) {
                radio.connect(deviceID: device.id)
            }
        }
        radio.startScan(services: declaration.services)
    }

    func refreshConfiguration() {
        if isPermittedToStart {
            start()
            return
        }
        lock.lock()
        let wasStarted = isStarted
        isStarted = false
        lock.unlock()
        guard wasStarted, let radio = existingRadio else { return }

        radio.stopScan()
        var deviceIDs = Set(pairedDevices.devices(pluginID: pluginID).map(\.id))
        if let liveSession { deviceIDs.insert(liveSession.device.id) }
        for id in deviceIDs { radio.cancelConnection(deviceID: id) }
        closeSession(reason: .disconnected)
    }

    // MARK: - Pairing

    public func knownDevices() -> [PluginBluetoothDevice] {
        let stored = pairedDevices.devices(pluginID: pluginID)
        let resolved = existingRadio?.knownDevices(ids: stored.map(\.id)) ?? []
        // The system's own name wins when it has one; the stored row is what
        // survives a reinstall of the plugin's context.
        return stored.map { device in
            guard let match = resolved.first(where: { $0.id == device.id }),
                  let name = match.name
            else { return device }
            return PluginBluetoothDevice(
                id: device.id, name: name, serviceUUIDs: device.serviceUUIDs)
        }
    }

    /// AccessorySetupKit can forget an authorization while the app still has
    /// the device and its credential. CoreBluetooth then looks powered off.
    /// Never infer lost access from power state or an unactivated session.
    @MainActor
    public func needsAccessoryAccess() async -> Bool {
        guard isPermittedToStart, let pairing, liveSession == nil,
              !pairedDevices.devices(pluginID: pluginID).isEmpty,
              let authorized = await pairing.authorizedBluetoothIDs()
        else { return false }
        return authorized.isEmpty && isPermittedToStart && liveSession == nil
    }

    @MainActor private var restoringAccess = false

    /// Restore only iOS access. The next connection must run the normal
    /// authenticated sweep, not a first-use hello that replaces the secret.
    @MainActor
    public func restoreAccessoryAccess(displayName: String) async throws {
        guard !restoringAccess, let pairing else { return }
        restoringAccess = true
        defer { restoringAccess = false }
        guard await needsAccessoryAccess() else { return }
        let radio = radio()
        await withCheckedContinuation { continuation in
            radio.releaseForAccessoryPicker { continuation.resume() }
        }
        let result = await withCheckedContinuation { continuation in
            pairing.showPicker(serviceUUIDs: declaration.services, displayName: displayName) {
                continuation.resume(returning: $0)
            }
        }
        radio.rebuildAfterAccessoryPicker()
        guard let device = try result.get(), isPermittedToStart else { return }
        // A newly authorized peripheral can have a new system identifier.
        // Retain the old row until selection succeeds, including on cancel.
        logger.notice("Bluetooth accessory access restored")
        pairedDevices.replace(device, pluginID: pluginID, settingKey: pairedDeviceSettingKey)
        start()
    }

    /// Runs the system pairing picker, tearing the transport down around it.
    ///
    /// `ASAccessorySession.showPicker` fails with ASErrorDomain 550 while the
    /// process holds any live `CBManager`, so the order is fixed: stand down
    /// prior authorizations, release the manager, show the picker, rebuild the
    /// manager on every exit path.
    public func pair(
        displayName: String,
        completion: @escaping (Result<PluginBluetoothDevice?, PluginTransportError>) -> Void
    ) {
        guard let pairing else {
            return completion(.failure(.unavailable("this plugin declares no pairing step")))
        }
        let radio = radio()
        pairing.removeSetUpAccessories { [self] in
            radio.releaseForAccessoryPicker { [self] in
                pairing.showPicker(
                    serviceUUIDs: declaration.services, displayName: displayName
                ) { [self] result in
                    radio.rebuildAfterAccessoryPicker()
                    guard case .success(let device) = result, let device else {
                        return completion(result)
                    }
                    pairedDevices.add(
                        device, pluginID: pluginID, settingKey: pairedDeviceSettingKey)
                    dispatch(.paired(device))
                    // The plugin's explicit connect installs its waiter before
                    // the reader can connect and start an authenticated sweep.
                    completion(.success(device))
                }
            }
        }
    }

    public func unpair(deviceID: String, completion: @escaping () -> Void) {
        let device = pairedDevices.devices(pluginID: pluginID).first { $0.id == deviceID }
        pairedDevices.remove(
            deviceID: deviceID, pluginID: pluginID, settingKey: pairedDeviceSettingKey)
        existingRadio?.cancelConnection(deviceID: deviceID)
        closeSession(reason: .disconnected)
        if let device { dispatch(.unpaired(device)) }
        guard let pairing else { return completion() }
        pairing.removeAccessory(deviceID: deviceID) { completion() }
    }

    /// A foreground connect. It does NOT take the service lock: the caller is a
    /// user action in this app, not a sweep racing the sibling app.
    public func connect(
        deviceID: String, timeout: TimeInterval,
        completion: @escaping (Result<PluginBluetoothSession, PluginTransportError>) -> Void
    ) {
        if let live = liveSession, live.device.id == deviceID {
            return completion(.success(live))
        }
        let latch = OperationLatch()
        lock.lock()
        guard connectWaiters[deviceID] == nil else {
            lock.unlock()
            return completion(.failure(.alreadyConnecting))
        }
        connectWaiters[deviceID] = { result in
            guard latch.take() else { return }
            completion(result)
        }
        lock.unlock()
        radio().connect(deviceID: deviceID)
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            lock.lock()
            let waiter = connectWaiters.removeValue(forKey: deviceID)
            lock.unlock()
            waiter?(.failure(.timedOut("the peripheral did not connect within \(Int(timeout))s")))
        }
    }

    // MARK: - PluginBluetoothTransportDelegate

    public func bluetoothTransportDidChangeState(_ state: PluginBluetoothState) {
        logger.notice("Bluetooth state \(state.rawValue, privacy: .public)")
        PluginDiagnostics.shared.record("Bluetooth state: " + state.rawValue, pluginID: pluginID)
        dispatch(.stateChanged(state))
        lock.lock()
        let started = isStarted
        lock.unlock()
        if state == .poweredOn, started { refreshConfiguration() }
    }

    public func bluetoothTransportDidConnect(
        _ device: PluginBluetoothDevice, restored: Bool
    ) {
        let radio = radio()
        logger.notice("Bluetooth connected, restored=\(restored)")
        radio.stopScan()
        let session = PluginBluetoothSession(
            device: device, transport: radio, queue: queue)
        lock.lock()
        self.session = session
        let waiter = connectWaiters.removeValue(forKey: device.id)
        lock.unlock()
        // A peripheral that answered a connect is one worth keeping: the
        // standing connect completes the instant it advertises again.
        pairedDevices.add(device, pluginID: pluginID, settingKey: pairedDeviceSettingKey)
        if let waiter {
            // A foreground caller owns this link; it did not ask for a sweep.
            waiter(.success(session))
            return
        }
        dispatch(.connected(device, restored: restored), sweeping: session)
    }

    public func bluetoothTransportDidDisconnect(
        _ device: PluginBluetoothDevice, error: String?
    ) {
        closeSession(reason: .disconnected)
        lock.lock()
        let waiter = connectWaiters.removeValue(forKey: device.id)
        let started = isStarted
        lock.unlock()
        waiter?(.failure(.disconnected))
        dispatch(.disconnected(device, error: error))
        if started { refreshConfiguration() }
    }

    public func bluetoothTransport(
        didReceive base64: String, characteristicUUID: String, deviceID: String
    ) {
        liveSession?.deliver(notification: base64, characteristicUUID: characteristicUUID)
    }

    public func bluetoothTransportIsReadyToWrite(deviceID: String) {
        liveSession?.deliverReadyToWrite()
    }

    // MARK: - Dispatch

    /// Ends a session. `expected` scopes the close to the one session a sweep
    /// owns: the link can drop and come back while the hook runs, and the
    /// session the reconnect built belongs to the sweep that follows.
    private func closeSession(
        reason: PluginTransportError, matching expected: PluginBluetoothSession? = nil
    ) {
        lock.lock()
        let live = session
        if expected == nil || live === expected { session = nil }
        lock.unlock()
        (expected ?? live)?.close(reason: reason)
    }

    /// Queues one `onBluetooth` invocation behind the events already running.
    ///
    /// `sweeping` is the `connected` case: the whole invocation — including the
    /// `luna.exports.deliverQueued()` a destination plugin awaits inside it —
    /// runs under the service lock, and a process that cannot take the lock
    /// invokes nothing at all.
    private func dispatch(
        _ event: PluginBluetoothEvent, sweeping session: PluginBluetoothSession? = nil
    ) {
        guard let invoker else { return }
        lock.lock()
        let previous = eventTail
        eventTail = Task { [self] in
            await previous?.value
            await run(event, sweeping: session, invoker: invoker)
        }
        lock.unlock()
    }

    /// One event's hook, start to settle.
    ///
    /// The service lock is taken when the event's turn comes and released when
    /// the hook settles, and no two events of this center overlap — so a failed
    /// acquire names another process rather than this center's own sweep.
    private func run(
        _ event: PluginBluetoothEvent, sweeping session: PluginBluetoothSession?,
        invoker: any PluginHookInvoking
    ) async {
        if session != nil, !serviceLock.acquire() {
            PluginDiagnostics.shared.record(
                "another Luna app owns this rendezvous; staying silent", pluginID: pluginID)
            closeSession(
                reason: .unavailable("another process owns this link"), matching: session)
            return
        }
        let token = lease?.beginLease(name: "plugin.\(pluginID).bluetooth")
        _ = await invoker.invoke(
            .onBluetooth, pluginID: pluginID, argument: event,
            timeout: session == nil ? Self.hookTimeout : Self.rendezvousTimeout,
            decode: PluginBluetoothHookAnswer?.self)
        if session != nil {
            closeSession(reason: .unavailable("the hook finished"), matching: session)
            serviceLock.release()
        }
        if let token { lease?.endLease(token) }
    }
}
