# Luna Mac connection audit

Reviewed `efcd8ae9f` on 13 December 2026. Vault and Music both use `LunaMacConnection.makeRuntime`, the shared credential format and the same session and transport. These are audit findings. No shipping behavior changed.

## Follow-up

The fixes below are in place. The pinned Swift bridge now cancels native
UniFFI futures during connection and first-stream waits. The existing
direct-only native archive is unchanged. Run
`scripts/iroh/build_iroh_direct.sh LunaVaultTailscale/Vendor/IrohDirect`
to refresh an existing package before building directly in Xcode.

Shared credentials preserve typed tailnet names alongside the legacy TCP
list. Automatic routing remembers a working route briefly, defers extra LAN
probes and reserves space for Iroh and tailnet routes. A changed shared mode
retires a conflicting connection or pending dial.

The macOS deadline tests and iOS connection suite passed. The host-only
`scripts/iroh/test_relay_policy.sh` exercised a private relay with IP disabled
and again after a direct exchange with queued data. Both passed. The latter
test drops IP packets only in its temporary Iroh dependency.

## Original findings

1. **Iroh deadlines can overrun.** The shared helper in `scripts/iroh/IrohDirectConnection.swift:52–63` cancels a Swift task group. It must wait for its children. The generated UniFFI bridge in `IrohLib.swift` polls a Rust future with an unsafe continuation and no cancellation handler. A stale 700 ms cached dial can hold up discovery and Tailscale. The Mac's ten-second first-stream timeout also wraps a native wait. Apply a timeout inside Rust or cancel and release the actual future. Close late results. Check the elapsed time against an unresponsive loopback address and a peer that never opens a stream.
2. **A Tailscale-only hostname can be lost on restore.** In `LunaVaultTailscale/Sources/LunaVaultTailscale/LunaMacCredentials.swift:30–50`, Tailscale becomes ordinary TCP for backwards compatibility. On restore, `VaultStoreModels.swift:13–16` and `VaultPeerTransport.swift:83–89` can recognize numeric tailnet ranges but cannot recover the type of a MagicDNS name. A fresh Vault or Music store with only that hostname has no eligible route. Preserve typed Tailscale addresses in an optional field like the Iroh field. Test cross-app restore with a hostname, numeric IP and mixed legacy records.
3. **Stale LAN routes delay remote Wi-Fi.** `VaultSyncSession.swift:159–183` dials sequentially and retains up to 24 routes from greetings and previous records. `VaultAddressResolver.swift:46–58` demotes private addresses only on cellular. On unrelated Wi-Fi each stale TCP address can cost a two-second probe before Iroh starts. Bound the total LAN probe budget, track freshness by network, and preserve manually selected routes. Reserve space for the last authenticated Iroh endpoint when truncating LAN-only greetings.
4. **A changed network preference can leave an old session active.** `VaultConnectedRuntime.swift:74–103` applies a new shared mode for the same Mac and identity without checking the current route. `VaultSyncSession.start` reuses a connected session. On a change to Iroh-only or Tailscale-only, check the active route and reconnect if excluded. Test a preference change from the other app during an active session.

## Iroh boundary

The Mac starts the N0 listener whenever its file listener runs, even when the phone prefers Tailscale. N0 permits public discovery, handshake and path control. The native patch in `scripts/iroh/iroh-direct.patch` gates STREAM and DATAGRAM frames including retransmissions on synthetic paths. The Swift layer requires a selected IP path and closes the connection after detecting its loss. The inner Vault connection still verifies the Mac certificate. I found no intentional Iroh application relay fallback. This design still contacts Iroh servers. Tailscale and Syncthing relay behavior is independent.

The native guard depends on the pinned Iroh synthetic IPv6 prefix. Keep the private relay-only fixture and add a direct-to-relay migration test with pending data and retransmissions in both directions. Check the actual linked archive on every upgrade. If all Iroh relay contact must cease, disable relay mode and arrange independent direct address discovery. Endpoint IDs alone do not provide direct socket coordinates.

## Original audit verification

Nine existing Swift tests passed, including the pinned direct tunnel, wrong certificate rejection, listener restart and reconnect cases. Two temporary probes reproduced both top findings. A minimal endpoint dialing a non-listening loopback UDP port with a 700 ms deadline returned after 3.002 seconds, when the probe explicitly closed the endpoint at three seconds. A JSON round trip through `LunaMacCredentials.Pairing` with one Tailscale-only hostname reduced eligible routes from one to zero. No live public relay test, Rust rebuild or physical cross-network test was performed.
