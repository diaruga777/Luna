#!/usr/bin/env python3
"""Check the standard sources and both staged app bundles from the repo root."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
build = root / ".build-vault-mac"
product = Path("Build/Products/Release/Luna Vault.app")
required = {"PodcastCommand", "VideoCommand", "yt-dlp", "ffmpeg", "Saved to Podcasts."}
markers = required | {"MacExtensions", "MediaTools", "youtube.com", "youtu.be",
                      "CompanionYouTubeAudio", "CompanionVideoDownload", "--no-playlist",
                      "Check for YouTube Audio", "podcast https://", "download https://"}


def matches(path):
    data = path.read_bytes().lower()
    return {word for word in markers if word.lower().encode() in data
            or word.lower().encode("utf-16le") in data}


def scan(files, clean):
    found = set()
    for path in files:
        hits = matches(path)
        if hits and clean:
            raise SystemExit(f"Unexpected {sorted(hits)} in {path}")
        found.update(hits)
    if not clean and required - found:
        raise SystemExit(f"Personal app missing {sorted(required - found)}")


sources = subprocess.check_output([
    "git", "ls-files", "-z", "--", "Luna.xcodeproj", "LunaVaultMac", "LunaVault", "LunaMusic",
    "LunaVaultShare", "LunaMusicShare", "LunaMusicShared", "LunaVaultTailscale/Sources",
    "LunaVaultTailscale/Tests", "LunaVaultTailscale/Package.swift", "LunaLibraries/Package.swift",
    "LunaLibraries/Sources/LunaVault*", "LunaLibraries/Sources/LunaMusic*",
    "LunaLibraries/Sources/LunaPodcastCore", "tools/music-tests/Tests",
], cwd=root).decode().split("\0")
scan((root / name for name in sources if Path(name).suffix in
      {".swift", ".plist", ".strings", ".xcstrings", ".pbxproj", ".xcscheme"}), clean=True)
for directory in ("DerivedData", "Personal"):
    app = build / directory / product
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    scan((path for path in app.rglob("*") if path.is_file() and not path.is_symlink()),
         clean=directory == "DerivedData")
    print(f"Verified {app}")
