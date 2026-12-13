# Personal Luna Mac

The standard Xcode project and SwiftPM targets build independently of this
directory. Keep the entire directory out of a standard source export. For
example, from the repository root, run
`git archive --format=zip -o /tmp/Luna-standard.zip HEAD -- . ':(exclude)MacExtensions'`.

## Build and check

Use the same Xcode and signing identity as the installed Luna Mac. The personal
project also needs XcodeGen. Run these from the repository root with the default
DerivedData paths.

```sh
export LUNA_MAC_SIGNING_IDENTITY="$(script/install_vault_mac.py '/Applications/Luna Vault.app' --identity)"
script/build_and_run.sh --stage-only
MacExtensions/build_and_run.sh --stage-only
python3 MacExtensions/verify.py
```

The first command script stages the standard Release app under
`.build-vault-mac/DerivedData`. The second generates a separate Xcode project
and stages the personal Release app under `.build-vault-mac/Personal`.
The check scans tracked client sources and signed bundles for known markers.
Neither staging command installs or launches an app. To install and run a Debug
build, omit `--stage-only`. Both use the same installed location, bundle ID,
certificate, pairing and files. Install one at a time.

## Commands

Install `yt-dlp` and `ffmpeg` through Homebrew on the Mac. In Shortcuts,
**Run Command** checks these names before using Bash. For example,
`podcast https://youtu.be/dQw4w9WgXcQ` saves the audio to Podcasts.
**Send Mac Command** in Vault or Shortcuts accepts registered commands only.

- `podcast <YouTube URL>` saves an MP3 in **Podcasts**. Music can read
  available bytes while it grows. The job result points to that same file.
  If metadata lookup fails, this handler can run `brew update` and
  `brew upgrade yt-dlp` before retrying.
- `download <URL>` accepts supported video pages and direct media links.
  It publishes the completed file in **Downloads** and returns its relative path.

`PersonalApp.swift` registers the two packages. Each depends on the shared
`MediaTools` package and can be used on its own. To omit one, remove its
package and dependency from `project.yml` and its import and registration
from the entry point. Omit the settings argument if removing PodcastCommand.
See [the registry guide](../claudedocs/vault-mac-companion.md#mac-commands)
to add another command.

Run the offline tests with a full Xcode toolchain selected.

```sh
swift test --package-path LunaVaultTailscale
swift test --package-path tools/music-tests
swift test --package-path MacExtensions/PodcastCommand
swift test --package-path MacExtensions/VideoCommand
```
