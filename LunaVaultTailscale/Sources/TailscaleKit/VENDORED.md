# Vendored TailscaleKit

These sources come from `swift/TailscaleKit` in
https://github.com/tailscale/libtailscale at commit
`80771313ac4127973677c993889fe215abcf1fbd` (BSD-3-Clause, see LICENSE).
The C library they wrap is the committed `Vendor/LibTailscale.xcframework`,
built from the same commit by `scripts/build_libtailscale.sh`.

The archives also compile Luna's `GoSources/lunabep` transport. The iOS
slices embed gbash for Vault's local terminal in the same archive, sharing the
Go runtime. Its version is pinned in `GoSources/lunabep/go.mod`. Vault
bundles its license and the notice for the upstream mvdan/sh parser.
The macOS slice was rebuilt on 2026-10-21 with Go 1.26.4 / Xcode 27.1 beta for the bounded private-relay
session-join pacing used by the Apple-flow integration. The upstream Tailscale
revision and Swift wrapper sources are unchanged. The receiving side waits a
cancellable 10 ms before joining a relay session to avoid v1.29.7's unbuffered
session mailbox race; no identity, TLS or stream authorization is relaxed.
The macOS archive was rebuilt on 2026-12-15 for arm64 and x86_64 using
Go 1.26.4 and Xcode 27.2. The iOS archives remain unchanged.

Why vendored instead of the upstream framework build:

- Upstream ships an Xcode-project framework, not a Swift package. Its build
  needs a Go toolchain, so Luna commits the built C archives and compiles the
  small Swift wrapper from source.
- Upstream's `OutgoingConnection` exposes only `send`, and
  `IncomingConnection` only `receive`; both keep the socket private. Vault's
  Mac protocol needs one bidirectional stream, so Luna does not vendor those
  two files and adds `TailscaleSocket.swift` (fd-level dial/listen/accept)
  instead. `Listener.swift` is also not vendored for the same reason.

Luna changes inside vendored files are marked with a
"Luna vendoring change" comment and limited to:

- `import LibTailscale` where C symbols are used (the upstream framework used
  a bridging header).
- `TailscaleNode.swift` also declares the `TailscaleHandle` /
  `TailscaleConnection` / `TailscaleListener` typealiases and `NetProtocol`,
  which upstream declares in the un-vendored `OutgoingConnection.swift`.
- `TailscaleNode.swift` makes `up()`, `close()`, and `statusJSON()`
  `nonisolated` and adds a `nonisolated interrupt()`, so a caller can
  interrupt a blocked `tailscale_up` from another thread instead of the
  close queuing behind it on the actor. A `closeOnce` guard keeps
  `tailscale_close` to exactly one call across `interrupt()`, `close()`,
  and `deinit`.

Known upstream quirk kept as-is: `TailscaleNode.down()` calls `tailscale_up`.
Luna never calls `down()`.

To update: re-run `scripts/build_libtailscale.sh`, diff upstream
`swift/TailscaleKit` against this directory, and re-apply the marked changes.
