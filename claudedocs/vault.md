# Luna Vault

Mac setup, restored connections, account credentials, and adaptive companion UI are
shared across Vault, Music, and Code. See [One Luna Mac connection](mac-connection.md).

Luna Vault is a file browser for one paired Mac, with one indexed, writable Vault folder. The
Mac keeps the plaintext folder; iPhone keeps the mirrored index, a bounded
plaintext cache, thumbnails, and on-device search data protected by iOS Data
Protection.

The peer wire is Syncthing BEP v1. TLS 1.3, certificate identity, discovery,
relay, and optional tsnet dialing live below Swift in `lunabep`. Swift owns the
authenticated BEP session and all Vault policy. The iPhone never accepts an
unauthenticated stream.

## v1 policy

- One paired Mac and one indexed, writable folder. **Mac Files** browses the
  rest of the Mac on demand, read only, subject to the companion’s macOS permissions.
- Browse opens with Mac Files, Vault Folder, Downloads, a separate Transfers
  screen, and the Vault root’s files/folders. Search covers only Vault contents.
- Videos stream from Vault Folder and Mac Files without installing a full phone
  copy; existing Downloads play locally. Playback history stays on iPhone. See
  [Video playback](vault-ui.md#video-playback) for Up Next and player behavior.
- Other external Mac files download to temporary previews. Quick Look’s Share action
  can save a copy; closing the preview removes the temporary download. They never
  enter the mirror, offline cache, content search, or sync announcements.
- The active iOS UI imports files and folders, previews files, and confirms deletion
  from Vault root/search/folder rows. Downloads lists current local copies for offline
  use. Rename, move, and edit are not exposed.
- Folder import stages its visible regular files and directories (including
  empty directories) under the selected folder name. It is a one-time import;
  later source-folder edits are not watched on iOS. Hidden entries and links
  are excluded because the Mac scanner does not index them. Existing Mac
  directories can be reused; conflicting file names are rejected.
- The iPhone announces only local files that it created and still retains.
- File dates are the BEP modification time. Creation or embedded content dates
  are intentionally ignored.
- The foreground app keeps one session alive. A 60-second check reconnects a
  dropped session; pull-to-refresh forces fresh address discovery.
- Background processing syncs the index, confirms local changes, refreshes the
  cache, reindexes dirty files, and regenerates thumbnails in resumable steps.
- The default cache quota is 500 MB and the reindex scratch quota is 2 GB;
  both are capped at free space minus 200 MB.
- Search stores at most eight Float16 embedding chunks per file.

## Storage

`vault.sqlite` is the source of truth for the iPhone mirror. Its `files` table
contains the Mac index plus dirty/indexed/cache/thumbnail state. `peer` stores
the single pairing and index resume cursors; `local_changes` makes iOS writes
durable across relaunch; `settings` stores quotas and network mode.

Cached content, scratch files, thumbnails, staging imports, and the identity
certificate live below the Vault App Group directory and use
`completeUntilFirstUserAuthentication` on iOS.
The import sheet stays open through the Mac's index acknowledgement, which
arrives after the companion has written the bytes. Hiding the sheet lets the
import continue while the app is open; Browse shows the pending item count; Transfers shows per-file progress and cancellation
until a later connection confirms it. A transport failure is shown as pending
rather than a false successful import.

## Pairing and networking

The companion is a SwiftPM app with a window and menu-bar item. Copy its
pairing code into iPhone Settings, then Accept on the Mac. The code includes
the Mac's certificate identity and direct addresses. The iPhone reports
success only after authentication and a real initial-index exchange. Both
home and Settings use the same durable peer. On Wi-Fi the iPhone resolves the verified
Mac’s current port and hostname via its certificate-named Bonjour service
(`_luna-vault._tcp`). The normal pinned TLS exchange authenticates the result
and teaches the phone the current remote routes, including after a LAN IP change.
On cellular it tries direct Iroh and Tailscale before private LAN addresses.
Automatic mode defers additional TCP probes until after those remote routes.
A successful route can lead for two minutes on the same network. A failed
dial, network change or forced refresh invalidates or bypasses the preference.
Shared pairings retain the type of MagicDNS names. A newly restored network
restriction drops an excluded session before the next request.
Foreground sync, transfers and Mac Files share an in-progress connection attempt.
The iPhone keeps a learned Iroh address across LAN-only greetings and includes it
when saving a verified pairing to the shared Keychain. Public Iroh infrastructure handles discovery
and QUIC setup. Iroh application frames require a direct path, including during
migration. The Iroh tunnel carries the existing certificate-pinned Vault
protocol. Install the separate Tailscale app on both devices to use fallback.
Open Vault on the same Wi-Fi after updating to learn the Mac’s current routes.
See [the pairing repair](vault-pairing-repair.md) for test commands.

## Terminal and commands

Before working remotely, open **Check Folder Access** in Luna Mac and check
the folders you plan to use. Approve any prompts on the Mac. See
[Prepare folder access](vault-mac-companion.md#prepare-folder-access).
If Run Command fails its initial folder check, run it again after approval.
If a running command suggests checking the Mac, it can still finish. Wait for
the result or cancel it before trying again.

Open the **Terminal** tab to start an interactive shell, run a Bash script,
or reopen a command from Vault or Shortcuts. Tap **Open Terminal** to type
commands. Tap **Run Bash Script** to add arguments, attach files, and keep the
result in your command history.

In demo mode or without a pairing, Vault includes a Bash-compatible shell
with common file and text commands. The interactive shell starts in
`/vault`. The same folder is available to scripts in `"$LUNA_VAULT"`.
Files made or renamed there appear in Vault. Use the Files tab to import
documents into that folder. Files saved there are also accessible under
**On This iPhone** when the Vault folder is synced. Demo files are separate
from your own files.

```bash
ls
mv "Welcome.txt" "My Notes.txt"
cat "My Notes.txt"
```

Use **Insert Example** in the script editor for commands such as `pwd` and
`ls -la`. Pass ordered arguments and quote positional parameters such as
`"$1"`. Use `"$LUNA_INPUT_1"` for the first attachment and
`"$LUNA_OUTPUT_1"` for the first declared output. Write a short text result
to `"$LUNA_RESULT_TEXT"`. Output paths are relative, and can include folders.

In Shortcuts, **Run Command** checks the first word against the paired Mac’s
registered commands. Names are case-sensitive. A match runs that command, even
if Bash has a command with the same name. Invalid arguments return an error.
You can put arguments after the name or add them in **Arguments**. File inputs
and declared output paths are for Bash.

If no name matches, Luna Mac runs the original text in Bash. With no file
inputs or declared outputs, relative paths start in Luna Mac’s shared folder
when one is selected. For example, `mv some/path/file other/path/filename`
moves a file between existing folders there. Jobs with file slots start in
their private workspace. Use absolute paths to address other Mac files.
Update both Vault and Luna Mac for this behavior. Unpaired and demo runs
continue to use the local shell.

**Run Command** returns the exit status, console, and any output files.
**Get Command Result** can collect files after a run finishes.
**Open Command** opens the job in Vault. **Get Command Files** passes the
collected files to a later action. The wait defaults to 30 seconds and can
be set from 1 to 120 seconds. Commands can keep running after the action
returns.

### Luna Mac named commands

**Send Mac Command** in Vault and Shortcuts sends up to 4 KB of text to
the paired Mac. Its command registry determines which names and arguments it
accepts. An unknown name returns an error. Vault can display progress, collect
result text and retrieve available output files. See [the Mac companion
guide](vault-mac-companion.md#mac-commands) for registration and file handling.

### Command implementation

A verified pairing selects the existing authenticated command service,
including when the paired device is offline. Opening a terminal or creating a
job is bound to its destination. Retry, reconnection, and output collection
keep the original job identity. The local shell uses a sandboxed interpreter
with a writable documents mount and an isolated workspace for each job.
Local scripts have a 30-second execution budget. Declared output files and
console data are preserved in history.

The paired command protocol stages and verifies 256 KiB blocks, scopes jobs
and terminal tickets to the pairing generation, and retains results for up to
seven days. The companion allows four concurrent jobs and two interactive
terminals. A job has up to one hour of execution, up to 24 attachment and
output slots each, and up to 16 GiB of managed input and output each. Existing
macOS permissions apply to the companion. Pairing revocation terminates
active work and rotates the generation. See the [protocol design](plans/vault-mac-commands.md)
for transport and storage details.

## Module boundaries

- `LunaVaultBEP`: Foundation/CryptoKit protocol codec, framing, IDs, vectors,
  blocks, and connection actor.
- `LunaVaultStore`: iPhone SQLite mirror and cache-state transitions.
- `LunaVaultSync`: sessions, reconnection, block transfer, and local changes.
- `LunaVaultSearch` and `LunaVaultIndexExtraction`: on-device index and search.
- `LunaVaultMacPeer`: folder scanner, companion index, and BEP peer behavior.
- `LunaVaultTailscale`: Go transport archive and Swift transport shim.
- `LunaVaultUI`: iPhone browse, search, pairing, cache, and index surfaces.

The earlier root-key crypto and custom Mac frame protocol are not part of this
design.

## Read-only Mac browser

`VaultMacBrowseProtocol` is a Luna-specific extension on the authenticated BEP
connection. It uses Request/Response in the reserved `luna-mac-browser-v1`
namespace for locations, paged directory listings, file stat, and bounded reads.
It is never advertised as a sync folder, and incoming indexes in this namespace
are ignored. Older companions return a clear update message.

The Mac delegate checks pairing authorization before routing browser requests.
`CompanionMacBrowser` opens files with read-only descriptors, rejects special
files, follows links for browsing, and reads at most 1 MiB per request. Each
read checks device/inode, size, mtime, and ctime before and after the read;
the phone checks again at completion. Changed files fail instead of producing a
mixed preview. Downloads check available disk space, support cancellation, and
remove partial files on failure. TLS authenticates live browser replies;
ordinary indexed BEP blocks retain their SHA-256 checks.

Directory listings are 256 entries per page, hide dotfiles by default, and never
recurse or persist in an index. The UI offers Show Hidden Files and Go to Folder.
macOS Files and Folders / Full Disk Access can restrict access; the phone shows
an actionable error. `/` and `/Volumes` expose the filesystem and mounted disks.
Only the existing `vault` sync namespace can create, replace, or delete files;
its folder-relative path and symlink restrictions remain in force.

### Mac disk usage in connection settings

Vault, Music, and Code use `LunaMacConnectionViewController`. Once paired, its
**Mac Disk Usage** section reports total capacity, Luna Mac usage, other disk
usage, and free space. A second bar breaks Luna usage into Music, Photos, Videos,
Files, Code & Builds, and App Data. Each volume containing Luna data gets its own
card, so an external shared folder is compared with that disk’s capacity.

`luna-storage-v1` is a bounded, read-only RPC over the existing approved BEP
connection. `CompanionStorageScanner` measures allocated bytes in the selected
shared folder and the companion’s Application Support/Luna Vault folder. Code job
artifacts and DerivedData inside its Code directory belong to Code & Builds;
indexes, identity state, hidden staging files, and directory overhead belong to
App Data. User files are classified by extension. Browsing or editing a file
elsewhere on the Mac does not make it Luna-managed storage.

The scanner uses metadata only, skips symbolic links, and counts hard links and
overlapping roots once. It obtains capacity/free space from each containing
volume; other usage is used capacity minus Luna’s allocated bytes. APFS clones
and snapshots can affect allocation estimates. If allocations exceed used
capacity, or a folder cannot be measured, the UI reports unavailable rather than
presenting invented totals. Older companions display an update instruction;
offline settings do not show stale numbers as current.

Settings refreshes while visible every 30 seconds, with a matching companion
cache and one in-flight scan per connection. **Refresh Disk Usage** bypasses that
cache. Storage work is independent of the connection status poll, with explicit
loading/error states and accessible text values alongside the charts.

## Last-known connection page data

Vault and Music connection settings restore the last successful Mac disk
measurement after resolving the locally verified pairing, then refresh on every
page appearance. Offline/failed refreshes keep the measurement and its date;
errors remain visible beside cached measurements. A different or removed peer
cannot reuse it. File browsing already starts from the durable local mirror.

`VaultVisualFlowTests.testMacStorageCacheSurvivesReopenAndFailureButDoesNotCrossPeers`
checks reopening, refresh failure and peer isolation using private fixture defaults.

Cache validation (2026-11-02): all 17 `VaultVisualFlowTests` passed on the final
committed detached revision, including saved measurements surviving controller
recreation and failed reads, and isolation from a different Mac. Vault and Music
Simulator clients built successfully; the disk-usage screenshot was inspected.
No physical phone access, Apple sign-in, live Mac pairing, physical acceptance,
public distribution or marketplace readiness was established by these fixtures.
