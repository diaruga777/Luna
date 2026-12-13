# Luna Vault Mac companion

The companion is the Mac-side BEP peer and a small menu-bar accessory built
from the shared companion sources. `Luna.xcodeproj` has a native macOS app target
and shared scheme named `LunaVaultMac`; the SwiftPM executable remains available
for focused package tests.

The companion chooses one shared folder and stores its index in
`companion.sqlite`. On an authenticated reconnect it sends the saved snapshot
before rescanning the folder. Rescans run every five seconds on a dedicated
filesystem queue. Syncthing metadata folders, temporary files, and ignored
folders are skipped. The scanner reuses block hashes when mtime and size are
unchanged.

The server accepts authenticated BEP streams on the configured TCP listener,
relay listener, or tailnet listener. Each accepted peer must be paired before
its index is applied. The server sends `ClusterConfig` and a full or resumable
index, serves requested blocks directly from disk with hash verification, and
pulls iPhone-created blocks into a temporary file before atomic installation.
It enables serving before advertising the saved index, so Code, Music, and
Mac browsing can start even while a Vault folder scan or macOS permission probe
is pending. Fresh scan results follow as a full index. Folder access errors
appear in the companion and are retried without closing the shared connection.
Block serving still checks the indexed hash against current disk content.
Changing the selected folder clears its previous snapshot before advertising it.
Deletes become tombstones in the index and remove the local file only after
the protocol has accepted the change.

Upload staging has a stable name for each file version. On reconnect the Mac
hashes completed blocks in that staging file, reports them to the phone, and
requests only the remainder. New blocks use a rolling window of up to eight
requests, capped at 32 MiB of payload. Out-of-order responses are written at
their verified offsets; staging is synchronized every 32 MiB and before atomic
installation. Reconnect verifies the contiguous completed prefix and safely
truncates any incomplete or out-of-order tail before resuming. Individual
block requests time out even if
connection pings continue. The folder scan preserves confirmed iPhone versions
and tombstones across reconnects. It reuses block hashes for files whose size
and modification time are unchanged, avoiding repeated reads of large files.
Deletion checks the indexed version and on-disk content before removing a file;
it leaves a newer or locally changed Mac file alone.

An unpaired Mac displays a QR code for five minutes after launch. Scan it in
Vault or choose Copy Pairing Code to paste the same link. Show Pairing Code
reopens an expired window. The code includes the Mac certificate ID, its current
LAN and Tailscale addresses, and its Iroh endpoint when available. New devices
require approval on the Mac before they can access files or run commands.

## Read-only browsing beyond Vault

The paired iPhone can request live locations, directory pages, and regular-file
reads from anywhere the companion is allowed to read. `CompanionMacBrowser`
serves these through the versioned Luna browser namespace after the same pairing
gate as Vault sync. No browser path is scanned recursively or stored in
`companion.sqlite`; only the selected Vault folder is indexed and writable.

Home/Desktop/Documents/Downloads, `/`, and `/Volumes` are offered as locations.
Symbolic links can be followed for reads. Writes still use the original
folder-relative, link-rejecting sync path. The pairing dialog states both scopes.
Both the iPhone app and companion need this version for Mac Files browsing.

## Prepare folder access

On the Mac, open **Remote Commands → Check Folder Access** before or after
pairing. Check individual folders or use **Check All** for Documents, Desktop,
Downloads and the paired shared folder. **Add Folder** includes another location
in this check, such as a mounted drive. It leaves the sync folder unchanged.
Approve the macOS prompts for the locations you need. To change a denial, open
**Files and Folders** in Privacy & Security and check the folder again.

Each check lists one directory without descending into it or modifying files.
**Readable** describes that check only. An app, a nested location, a write or a
different volume can still require separate approval. The app cannot grant
itself macOS permissions. Optional checks have separate status so a denied
folder outside Vault does not mark the connection as broken.

## Music library

Luna Music uses the same pairing through the `luna-music-v1` service.
The companion creates `Music` inside the selected Vault root; use artist/album
subfolders. `CompanionMusicLibrary` indexes native AVFoundation audio metadata,
keeps a version-keyed metadata cache, and serves paginated catalogs plus bounded,
version-checked byte ranges. Evicting a song from the phone does not change the
Mac music library.

The companion also creates a `Podcasts` folder inside the selected Vault root.
Drop audio files directly in it. Paired Music phones discover them, copy them
locally, and request deletion of that version on the Mac after natural playback
completion. For a large manual copy, move the completed file into the folder.
See [music.md](music.md) for the phone's transfer behavior.

## Mac commands

In Shortcuts, **Run Command** asks Luna Mac to check its registry before
launching Bash. Only an unknown name selects Bash. A registered command’s
validation or execution error stays with that command. **Send Mac Command**
in Vault and Shortcuts rejects unknown names. **Run Bash Script** in Vault
always uses Bash.

Before launching Bash in the shared folder, the service uses the same bounded
read as Mac Files. A denied or stalled read fails that job before any script
runs. An approval after the eight-second deadline cannot launch the expired
job. Start a new command once access is available. Private workspaces and
interactive shells do not require access to unrelated folders.

After launch, macOS does not identify permission dialogs to the command service.
Eight seconds of silence can trigger a temporary suggestion to check the Mac.
The terminal only shows it when a foreground process group other than the
shell owns the terminal. The hint travels in job status or an optional terminal
message and stays out of console output and exit status. Quiet jobs continue
under the normal runtime limits.

The standard app starts with an empty `CompanionCommandRegistry`. Only
handlers registered in the app entry point can run. There is no runtime
plugin search. The Mac advertises automatic routing in the command probe.
It records the selected handler type at reservation, so reconnecting and
submitting the same job cannot switch it between Bash and a Mac command.

To add a handler, link a Swift package in your own app target, register it
before calling `LunaVaultCompanionApp.run(commands:settings:)`, and pass
the registry by value. Define `LUNA_CUSTOM_ENTRY` in that target to provide
your own `@main`. A package can supply a SwiftUI settings section.

```swift
var commands = CompanionCommandRegistry()
commands.register("count", parse: { $0 }) { words, context in
    await context.report("Counting…")
    return .init(text: String(words.count))
}
```

The registry splits the string at whitespace. The first token is the
case-sensitive name. The parser receives the remaining tokens followed by
each Shortcuts argument as a separate value. It should validate them without
side effects. Both reservation and submission parse
the input so a pending job cannot bypass validation after a restart.
A handler receives a job ID, the shared folder and a progress callback.
It should check task cancellation before publishing files. Each result file
includes an artifact with a SHA-256 digest, a path relative to the shared
folder and a `CompanionCommandFiles.stamp` for the opened file. Status and
range requests check this stamp and reject symlinks or replacements.

## Recovery after network changes

Every protocol write has a 30-second deadline that closes a stalled stream;
the 20-second Hello deadline covers both writing and reading the greeting.
A blocked keepalive write therefore cannot disable dead-peer cleanup. The Mac
keeps up to eight authenticated sessions; when full, a newer approved connection
retires the oldest session instead of rejecting reconnects until a restart.
Retired delegates are revoked and their streams closed before the new exchange.

Run the focused macOS regressions with:

```sh
swift test --package-path LunaVaultTailscale --filter ReconnectTests
```

They cover blocked Hello/index/ping writes, repeated connection replacement,
folder-specific snapshot reuse, and Code requests before the Vault rescan.

## Local signing and folder permissions

Select **LunaVaultMac → My Mac** in Xcode. Run and Profile install the successfully
built app at `/Applications/Luna Vault.app`, then launch that exact bundle. The
bundle ID derives from `Config/Luna.xcconfig` as
`$(PRODUCT_BUNDLE_PREFIX).vault.mac` (currently `com.hsanabria.luna.vault.mac`).
Ordinary Build produces a signed app in DerivedData without installing it, so
Orbit can build in isolation and own its installation transaction.

`script/build_and_run.sh` uses the same native target and installer. Its default
is the canonical installed path; `LUNA_MAC_APP_BUNDLE` can select another existing
installation. It resolves the installed app's exact valid Apple Development
certificate, or accepts `LUNA_MAC_SIGNING_IDENTITY`. Ad-hoc signing is rejected.
Keep this Mac's team in ignored `Config/Local.xcconfig`; select the existing
certificate through `LUNA_MAC_SIGNING_IDENTITY` in that ignored file if multiple
certificates are available.
`LUNA_MAC_DERIVED_DATA` optionally selects a build-cache location.
Use `script/build_and_run.sh --stage-only` to build a signed Apple silicon
Release product in DerivedData and verify it without installing or launching.
`--build-only` still installs the Debug product without launching it.

`script/install_vault_mac.py` validates the new bundle's signature, bundle ID,
exact leaf certificate and existing designated requirement before stopping the
installed copy. It stages the replacement beside the destination and restores
the old bundle if replacement validation fails. Run/Profile call this installer
as a launch pre-action; their executable path is the canonical installed app.
Permissions remain managed by macOS; pairing and folder-access identity stay
with that same bundle and certificate.

The Mac icon comes from `Design/IconComposer/Luna Vault.icon`, rendered for macOS
with transparent corners into `LunaVaultMac/Assets.xcassets/AppIconVaultMac.appiconset`.
Regenerate with `DEVELOPER_DIR=<Xcode>/Contents/Developer
scripts/export_vault_mac_icon.sh`. Xcode compiles the asset catalog and declares
`CFBundleIconFile = AppIconVaultMac`, with a matching ICNS in Resources. Orbit
reads the installed bundle icon into its shared Mac/iOS catalog thumbnail.

## Transfer priority and App Nap

An approved peer session holds a
`ProcessInfo.userInitiatedAllowingIdleSystemSleep` activity until that session
closes or is replaced. The menu-bar companion usually has no visible window;
without an activity, macOS can demote its sockets to background traffic and
LEDBAT while the phone is actively downloading. A live inspection on 2 November
2026 showed `BG+R` traffic management and `ledbat` on the LAN peer socket.
The activity spans disk reads, asynchronous response writes, and the Go TLS
bridge drain. It is released on every session exit, and permits idle system
sleep. It does not change pairing, encryption, or the transfer window.

The build script and Xcode Run use the same installed path on this Mac, including
when invoked from a worktree. They do not create a second persistent client.

Validation: the native Debug app builds with Xcode 27.1 beta, installs and launches
from `/Applications/Luna Vault.app`, and passes strict signature verification
with the existing certificate. The three installer regressions cover bundle-ID
and certificate changes plus rollback after failed replacement validation.

## Menu bar icon

The menu bar uses a monochrome template drawing of the app icon’s moon, curved
foreground and lock, without the tile, glass or color. It replaces the Luna Mac
text label and follows the system menu bar appearance. The tooltip and
accessibility label retain the app name; menu actions are unchanged.

## Keep Luna Mac available

The companion retries the file listener and the Iroh direct listener after a
failed start or an interrupted accept loop. Each retry uses the saved identity.
To keep the installed companion running through login and app exits, run once:

```sh
mkdir -p ~/Library/LaunchAgents
cp script/org.luna.vault.listener.plist ~/Library/LaunchAgents/
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/org.luna.vault.listener.plist
```

The agent reopens the installed app within about 30 seconds and holds a power
assertion while plugged in. The display can sleep. Logging out, closing the lid
or putting the Mac to sleep can interrupt access. To turn supervision off, run:

```sh
launchctl bootout "gui/$(id -u)/org.luna.vault.listener"
rm ~/Library/LaunchAgents/org.luna.vault.listener.plist
```
