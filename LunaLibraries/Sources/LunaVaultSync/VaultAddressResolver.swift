import Foundation
import Network
import LunaVaultBEP
import LunaVaultStore

public enum VaultAddressResolutionError: Error, Equatable, Sendable {
    case noAddresses
}

/// Resolves and orders addresses for the single paired Mac. Manual addresses
/// always lead; discovery results are cached for ten minutes, or for a
/// server-provided Retry-After after a negative lookup.
public actor VaultAddressResolver {
    private struct CacheEntry: Sendable {
        var addresses: [VaultPeerAddress]
        var expiresAt: Date
    }

    private let lookup: (any VaultPeerLookup)?
    private let isOnCellular: @Sendable () async -> Bool
    private let cacheLifetime: TimeInterval
    private let clock: @Sendable () -> Date
    private var lastRoute: (device: DeviceID, address: VaultPeerAddress, expires: Date)?
    private let monitor = NWPathMonitor()
    private var monitoring = false
    private var cache: [DeviceID: CacheEntry] = [:]

    public init(lookup: (any VaultPeerLookup)?, cacheLifetime: TimeInterval = 600,
                clock: @escaping @Sendable () -> Date = { Date() },
                isOnCellular: @escaping @Sendable () async -> Bool = {
                    let monitor = NWPathMonitor()
                    defer { monitor.cancel() }
                    for await path in monitor {
                        return path.status == .satisfied && path.usesInterfaceType(.cellular)
                    }
                    return false
                }) {
        self.isOnCellular = isOnCellular
        self.lookup = lookup
        self.cacheLifetime = max(0, cacheLifetime)
        self.clock = clock
    }

    deinit { monitor.cancel() }

    func succeeded(_ address: VaultPeerAddress, for device: DeviceID) {
        lastRoute = (device, address, clock().addingTimeInterval(120))
    }

    func failed(_ address: VaultPeerAddress, for device: DeviceID) {
        if lastRoute?.device == device, lastRoute?.address == address { lastRoute = nil }
    }

    public func invalidate(_ device: DeviceID? = nil) {
        if device == nil || lastRoute?.device == device { lastRoute = nil }
        if let device { cache.removeValue(forKey: device) }
        else { cache.removeAll() }
    }

    public func addresses(for peer: VaultPeerRecord, forceRefresh: Bool = false) async throws -> [VaultPeerAddress] {
        if !monitoring {
            monitoring = true
            monitor.pathUpdateHandler = { [weak self] _ in Task { await self?.resetRoute() } }
            monitor.start(queue: DispatchQueue(label: "luna.mac.route"))
        }
        let cellular = await isOnCellular()
        func ordered(_ addresses: [VaultPeerAddress]) -> [VaultPeerAddress] {
            Self.unique(addresses.map(\.classifyingTailscaleIP))
                .sorted { $0.dialPriority(onCellular: cellular) < $1.dialPriority(onCellular: cellular) }
        }
        var routes = ordered(peer.manualAddresses.filter(peer.networkMode.allows))
        if !cellular, peer.networkMode == .syncthingPublic, peer.lastConnectedAt != nil,
           let nearby = lookup as? any VaultNearbyPeerLookup,
           let address = await nearby.nearbyAddress(for: peer.deviceID) {
            routes = Self.unique([address] + routes)
        }
        if !routes.isEmpty {
            guard peer.networkMode == .syncthingPublic else { return routes }
            if !forceRefresh, let lastRoute, lastRoute.device == peer.deviceID,
               lastRoute.expires > clock(), let index = routes.firstIndex(of: lastRoute.address),
               lastRoute.address.dialPriority(onCellular: cellular) == lastRoute.address.dialPriority {
                routes.insert(routes.remove(at: index), at: 0)
            }
            // Pay for at most one LAN probe before trying direct Iroh and
            // Tailscale. Keep every remaining TCP address for fallback.
            guard routes.contains(where: { route in
                if case .tailscale = route { return true }
                return route.isIroh
            }) else { return routes }
            var triedTCP = false
            var deferred: [VaultPeerAddress] = []
            var first: [VaultPeerAddress] = []
            for route in routes {
                if case .tcp = route {
                    if triedTCP { deferred.append(route); continue }
                    triedTCP = true
                }
                if case .relay = route { deferred.append(route) }
                else { first.append(route) }
            }
            return first + deferred
        }
        guard peer.networkMode == .syncthingPublic else { throw VaultAddressResolutionError.noAddresses }

        let now = clock()
        if !forceRefresh, let cached = cache[peer.deviceID], cached.expiresAt > now {
            guard !cached.addresses.isEmpty else { throw VaultAddressResolutionError.noAddresses }
            return ordered(cached.addresses)
        }

        guard let lookup else { throw VaultAddressResolutionError.noAddresses }
        do {
            let discovered = try await lookup.lookup(peer.deviceID).addresses
            cache[peer.deviceID] = CacheEntry(addresses: discovered, expiresAt: now.addingTimeInterval(cacheLifetime))
            guard !discovered.isEmpty else { throw VaultAddressResolutionError.noAddresses }
            return ordered(discovered)
        } catch let error as VaultTransportError {
            let retryAfter: TimeInterval?
            switch error {
            case .notFound(let delay), .lookupFailed(_, let delay): retryAfter = delay
            default: retryAfter = nil
            }
            if let retryAfter {
                cache[peer.deviceID] = CacheEntry(addresses: [], expiresAt: now.addingTimeInterval(max(0, retryAfter)))
            }
            throw error
        }
    }

    private func resetRoute() { lastRoute = nil }

    private static func unique(_ addresses: [VaultPeerAddress]) -> [VaultPeerAddress] {
        var seen = Set<VaultPeerAddress>()
        return addresses.filter { seen.insert($0).inserted }
    }
}

