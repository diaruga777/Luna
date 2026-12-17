//
//  SystemPluginTransportMaker.swift
//  LunaPluginTransport
//

import CoreBluetooth
import Foundation
import LunaStorage
#if os(iOS)
import AccessorySetupKit
import UIKit
#endif

/// The shipped witnesses: a CoreBluetooth transport, an AccessorySetupKit
/// pairing step, the service's App-Group lock, and a UIKit background lease.
public final class SystemPluginTransportMaker: PluginTransportMaking {

    public init() {}

    public func makeTransport(pluginID: String) -> any PluginBluetoothTransporting {
        CoreBluetoothPluginTransport(pluginID: pluginID)
    }

    public func makePairing(pluginID: String) -> (any PluginAccessoryPairing)? {
        #if os(iOS)
        return AccessorySetupKitPairing()
        #else
        return nil
        #endif
    }

    public func makeServiceLock(serviceUUID: String) -> BluetoothServiceLock {
        BluetoothServiceLock.shared(serviceUUID: serviceUUID)
    }

    public func makeLease() -> (any PluginBackgroundLeasing)? {
        #if os(iOS)
        return UIApplicationBackgroundLease()
        #else
        return nil
        #endif
    }
}

#if os(iOS)

/// AccessorySetupKit's picker, scoped to a plugin's declared services.
///
/// The order the pair flow keeps is fixed by two traps. `showPicker` fails
/// while the process holds any live `CBManager` (ASErrorDomain 550), and it
/// never lists an accessory it considers already set up — a stale
/// authorization reads to the user as "iPhone can't find the accessory", and
/// the bond iOS kept alongside it no longer matches the device's cleared keys.
/// So every prior authorization is removed first, which deletes that bond too.
public final class AccessorySetupKitPairing: PluginAccessoryPairing {

    private var session: ASAccessorySession?
    private var isActivated = false
    private var pickerCompletion: ((Result<PluginBluetoothDevice?, PluginTransportError>) -> Void)?
    private let latchLock = NSLock()

    public init() {}

    private func activatedSession() -> ASAccessorySession {
        if let session { return session }
        let session = ASAccessorySession()
        self.session = session
        session.activate(on: .main) { [weak self] event in self?.handle(event) }
        return session
    }

    /// `ASAccessorySession.accessories` is EMPTY until the session's
    /// `.activated` event lands, so anything enumerating it must wait.
    private func awaitActivation(_ completion: @escaping () -> Void) {
        _ = activatedSession()
        poll(remaining: 50, completion)
    }

    private func poll(remaining: Int, _ completion: @escaping () -> Void) {
        guard !isActivated, remaining > 0 else { return completion() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.poll(remaining: remaining - 1, completion)
        }
    }

    @MainActor
    public func authorizedBluetoothIDs() async -> Set<String>? {
        await withCheckedContinuation { continuation in
            awaitActivation { [self] in
                guard isActivated else { return continuation.resume(returning: nil) }
                let ids = activatedSession().accessories.compactMap { accessory in
                    accessory.state == .authorized ? accessory.bluetoothIdentifier?.uuidString : nil
                }
                continuation.resume(returning: Set(ids))
            }
        }
    }

    public func showPicker(
        serviceUUIDs: [String], displayName: String,
        completion: @escaping (Result<PluginBluetoothDevice?, PluginTransportError>) -> Void
    ) {
        let descriptors = serviceUUIDs.compactMap(CoreBluetoothPluginTransport.uuid(from:))
        guard let first = descriptors.first else {
            return completion(.failure(.unavailable("no valid service UUID to look for")))
        }
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothServiceUUID = first
        // Reader declares one service and one over-the-air name. Use the
        // advertised name, not the localized picker or plugin display name.
        if let services = Bundle.main.object(forInfoDictionaryKey: "NSAccessorySetupBluetoothServices") as? [String],
           services.count == 1, CoreBluetoothPluginTransport.uuid(from: services[0]) == first,
           let names = Bundle.main.object(forInfoDictionaryKey: "NSAccessorySetupBluetoothNames") as? [String],
           names.count == 1 {
            descriptor.bluetoothNameSubstring = names[0]
        }
        let item = ASPickerDisplayItem(
            name: displayName,
            productImage: UIImage(systemName: "dot.radiowaves.left.and.right") ?? UIImage(),
            descriptor: descriptor)
        latchLock.lock()
        pickerCompletion = completion
        latchLock.unlock()
        Task { @MainActor [self] in
            do {
                let session = activatedSession()
                if #available(iOS 26.0, *) {
                    // Leave time to wake the reader and start a second sync
                    // window without having to restart discovery on the phone.
                    let settings = ASPickerDisplaySettings()
                    settings.discoveryTimeout = .medium
                    session.pickerDisplaySettings = settings
                }
                try await session.showPicker(for: [item])
                // The user may still be choosing. Only an accessory event
                // or actual dismissal should end the picker operation.
            } catch {
                settle(.failure(.unavailable("\(error)")))
            }
        }
    }

    public func removeSetUpAccessories(completion: @escaping () -> Void) {
        awaitActivation { [self] in
            let accessories = activatedSession().accessories
            guard !accessories.isEmpty else { return completion() }
            Task { @MainActor [self] in
                for accessory in accessories {
                    try? await self.activatedSession().removeAccessory(accessory)
                }
                completion()
            }
        }
    }

    public func removeAccessory(deviceID: String, completion: @escaping () -> Void) {
        awaitActivation { [self] in
            let match = activatedSession().accessories.first {
                $0.bluetoothIdentifier?.uuidString == deviceID
            }
            guard let match else { return completion() }
            Task { @MainActor [self] in
                try? await self.activatedSession().removeAccessory(match)
                completion()
            }
        }
    }

    private func handle(_ event: ASAccessoryEvent) {
        if event.eventType == .activated { isActivated = true }
        if event.eventType == .pickerDidDismiss { settle(.success(nil)) }
        if event.eventType == .invalidated {
            isActivated = false
            session = nil
            settle(.failure(.unavailable("the accessory session ended")))
        }
        guard event.eventType == .accessoryAdded,
              let accessory = event.accessory,
              let identifier = accessory.bluetoothIdentifier
        else { return }
        settle(.success(PluginBluetoothDevice(
            id: identifier.uuidString, name: accessory.displayName, serviceUUIDs: [])))
    }

    private func settle(_ result: Result<PluginBluetoothDevice?, PluginTransportError>) {
        latchLock.lock()
        let completion = pickerCompletion
        pickerCompletion = nil
        latchLock.unlock()
        completion?(result)
    }
}

/// `UIApplication.beginBackgroundTask`, so a hook the radio woke finishes
/// rather than being suspended halfway through a transfer.
public final class UIApplicationBackgroundLease: PluginBackgroundLeasing {

    private let lock = NSLock()
    private var identifiers: [Int: UIBackgroundTaskIdentifier] = [:]
    private var nextToken = 0

    public init() {}

    public func beginLease(name: String) -> Int? {
        let identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.endExpired(name: name)
        }
        guard identifier != .invalid else { return nil }
        lock.lock()
        defer { lock.unlock() }
        nextToken += 1
        identifiers[nextToken] = identifier
        return nextToken
    }

    public func endLease(_ token: Int) {
        lock.lock()
        let identifier = identifiers.removeValue(forKey: token)
        lock.unlock()
        guard let identifier else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    /// iOS is reclaiming the lease. Ending every one this lease holds is the
    /// only answer available: the hook cannot be interrupted.
    private func endExpired(name: String) {
        lock.lock()
        let all = identifiers
        identifiers = [:]
        lock.unlock()
        for identifier in all.values { UIApplication.shared.endBackgroundTask(identifier) }
    }
}

#endif
