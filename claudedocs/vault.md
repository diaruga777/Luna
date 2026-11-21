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
Foreground sync, transfers and Mac Files share an in-progress connection attempt.
The iPhone keeps a learned Iroh address across LAN-only greetings and includes it
when saving a verified pairing to the shared Keychain. Public Iroh infrastructure handles discovery
and QUIC setup. Iroh application frames require a direct path, including during
migration. The Iroh tunnel carries the existing certificate-pinned Vault
protocol. Install the separate Tailscale app on both devices to use fallback.
Open Vault on the same Wi-Fi after updating to learn the Mac’s current routes.
See [the pairing repair](vault-pairing-repair.md) for test commands.

## Terminal and Mac commands

Open **Terminal** in Vault to use a live Mac shell, run a Bash script, or reopen
a recent command from Vault or Shortcuts. The Mac must be awake, reachable, and
running Luna Mac. A shell uses the same login and filesystem permissions as
the Mac user who launched the companion. Existing pairings pick up Terminal
on update. New pairing prompts describe the combined file and command access.
Forgetting the connection on the Mac disconnects all holders of the shared
identity, terminates their active jobs and terminals, and changes the persistent
pairing generation. A new generation cannot fetch the previous generation's
jobs or files.

- **Open Mac Terminal** starts the Mac user's interactive login shell at home.
  Use the keyboard's terminal keys, Tab completion and scrollback. The shell
  survives backgrounding and network changes. One connection at a time can type.
  **Take Control** reattaches input. A terminal ends on explicit close, Mac quit,
  revocation, 8 hours total, 2 hours without attaching or using it, or 8 MiB of
  output. The Mac retains a bounded stream for replay and keeps up to two
  previous ended sessions in memory. After restarting Luna Mac, reopen or start
  another shell. Terminal sessions never enter file or automation history.
- **Run Command** and **Run Mac Command** take the same job inputs. Pass text as
  ordered arguments and use quoted positional parameters such as `"$1"`. For file
  attachments, optionally choose a relative input path per slot. The default
  is the file's basename in its numbered directory. Use `"$LUNA_INPUT_1"` for
  the first staged file and `"$LUNA_OUTPUT_1"` for the first declared relative
  output. Use **Insert Mac Path** to look up Mac paths and insert a Bash-quoted
  copy. For a Mac file already in place, use its path directly.
- The Mac launches Bash with closed stdin in its private job directory. It uses
  `/bin/bash` without profiles and checks common Homebrew and user bin directories.
  Set `LUNA_COMMAND_PATH` in Luna Mac's launch environment or the
  `LunaVaultCommandPath` macOS preference to override PATH. Tool login and macOS
  Files and Folders grants belong to the Mac process. Check stderr and exit
  status if a command cannot find a tool or open a protected directory.
- A job can continue on the Mac once all inputs have been verified and the job
  is accepted. The job ID and manifest make submission retry-safe. Luna Mac marks
  unfinished launch claims interrupted after a restart and keeps their available
  console data. Vault can continue preparing an unaccepted local job or ask the
  user to reselect its missing iPhone inputs.
- Results include exit status, readable **Console Output**, **Final Line**, and
  the optional UTF-8 text written to `"$LUNA_RESULT_TEXT"`. For a running command,
  the final line is the latest completed nonblank line. Console output is capped
  inline at 48 KiB, with a truncation flag. Result text can be up to 32 KiB.
  The Mac retains raw stdout and stderr and a stream-labeled binary transcript.
  `Transcript.bin` has a `LUNA-TRANSCRIPT-1` header followed by frames containing
  one stream byte (0 stdout or 1 stderr), a big-endian 32-bit size and raw bytes.
- Declared regular files come first, followed by unique regular files found in
  the final line. The line accepts paths with spaces, quoted tokens and local
  `file://` URLs. Network URLs stay in text. Relative paths resolve from the job's
  starting directory. Tap a file to download and preview it. The **Logs** section
  can also export readable console text, the transcript and raw streams.
- **Get Mac Command Result** checks the same job, waits if requested, and collects
  verified files. **Open Mac Command** opens the job from either a cold launch or
  an active scene. **Get Mac Command Files** passes the collected files to a
  subsequent action, including Music's **Add Audio to Podcasts**. Run and Get
  Result both collect output files automatically. The **Wait Timed Out** property
  belongs to that invocation. Work in progress and files still on the Mac can
  be collected later. The phone wait defaults to 30 seconds and supports 1–120
  seconds, including transfer time. iOS can suspend or end the Shortcut earlier.

The Mac stages and collects verified 256 KiB blocks and keeps job files in
private Application Support outside the Vault folder. Vault keeps staged and
verified files in its private, backup-excluded Application Support. Command
data bypasses Vault sync, search and shared activity history. The Mac retains
results for seven days. Vault retains its copy for up to seven days between
launches. Delete a finished command to remove its files from both sides.

The Mac runs up to four concurrent uploads or commands and two live terminals.
A command has one hour to run and 32 MiB of raw console capture. It accepts
up to 24 input slots and 24 declared output slots with up to 16 GiB of input
and 16 GiB of retained output per job. Managed staging and collection leave
512 MiB free on the Mac and 256 MiB on the phone. Bash itself runs with the
Mac user's usual filesystem access. Cancel sends a signal to the owned process
group. Other devices using the shared certificate have the same Mac authority
even though command controls appear in Vault.

## Module boundaries

- `LunaVaultBEP`: Foundation/CryptoKit protocol codec, framing, IDs, vectors,
  blocks, and connection actor.
- `LunaVaultStore`: iPhone SQLite mirror and cache-state transitions.
- `LunaVaultSync`: sessions, reconnection, block transfer, and local changes.
- `LunaVaultSearch` and `LunaVaultIndexExtraction`: on-device index and search.
- `LunaVaultMacPeer`: folder scanner, companion index, and BEP peer behavior.
- `LunaVaultTailscale`: Go transport archive and Swift transport shim.
- `LunaVaultUI`: iPhone browse, search, pairing, cache, and index surfaces.

The older root-key crypto, iCloud/device backends, and custom Mac frame
protocol are not part of this design.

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
`YouTubePodcastTests` checks capability restoration, explicit false results,
backgrounding, refresh failure and peer changes without a live Mac.

Cache validation (2026-11-02): all 17 `VaultVisualFlowTests` passed on the final
committed detached revision, including saved measurements surviving controller
recreation and failed reads, and isolation from a different Mac. Vault and Music
Simulator clients built successfully; the disk-usage screenshot was inspected.
No physical phone access, Apple sign-in, live Mac pairing, physical acceptance,
public distribution or marketplace readiness was established by these fixtures.
