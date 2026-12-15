#!/usr/bin/env bash
set -euo pipefail

# Build and notarize a public download without changing the installed Luna Mac.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${1:-universal}"
TAG="${2:-}"
if (( $# > 2 )); then echo "Usage: $0 [universal|arm64|x86_64] [release-tag]" >&2; exit 2; fi
case "$ARCH" in
  universal) ARCHS="arm64 x86_64" ;;
  arm64|x86_64) ARCHS="$ARCH" ;;
  *) echo "Usage: $0 [universal|arm64|x86_64]" >&2; exit 2 ;;
esac
IDENTITY="${LUNA_DEVELOPER_ID_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] || ! security find-identity -v -p codesigning | grep -F "$IDENTITY" | grep -q 'Developer ID Application:'; then
  echo "Set LUNA_DEVELOPER_ID_IDENTITY to a valid Developer ID Application identity." >&2
  exit 1
fi
command -v asc >/dev/null || { echo "Install or add asc to PATH." >&2; exit 1; }
if [[ -n "$TAG" ]]; then
  command -v gh >/dev/null || { echo "Install gh to publish." >&2; exit 1; }
  if [[ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no)" ]]; then
    echo "Commit tracked changes before publishing a release." >&2; exit 1
  fi
  if ! gh api "repos/diaruga777/Luna/commits/$(git -C "$ROOT" rev-parse HEAD)" --silent; then
    echo "Push the release commit to GitHub before publishing." >&2; exit 1
  fi
fi

cd "$ROOT"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/luna-mac-release.XXXXXX")"
echo "Release workspace: $WORK"
ARCHIVE="${LUNA_MAC_ARCHIVE:-}"
if [[ -z "$ARCHIVE" ]]; then
  : "${LUNA_MAC_SIGNING_IDENTITY:?Set this to the installed Luna Mac Apple Development certificate SHA-1}"
  if ! security find-identity -v -p codesigning | grep -F "$LUNA_MAC_SIGNING_IDENTITY" | grep -q 'Apple Development:'; then
    echo "LUNA_MAC_SIGNING_IDENTITY must be the installed app's development identity." >&2
    exit 1
  fi
  TAILSCALE="$ROOT/LunaVaultTailscale/Vendor/LibTailscale.xcframework"
  IROH="$ROOT/LunaVaultTailscale/Vendor/IrohDirect/Iroh.xcframework"
  if [[ "$ARCH" != arm64 ]]; then
    for arch in $ARCHS; do
      if ! find "$TAILSCALE" -name libtailscale_macos.a -type f -exec lipo -verify_arch "$arch" '{}' \; -print | grep -q .; then
        echo "Rebuild LibTailscale with scripts/build_libtailscale.sh first." >&2; exit 1
      fi
    done
    LUNA_MAC_UNIVERSAL=1 scripts/iroh/build_iroh_direct.sh "$ROOT/LunaVaultTailscale/Vendor/IrohDirect"
  else
    scripts/iroh/build_iroh_direct.sh "$ROOT/LunaVaultTailscale/Vendor/IrohDirect"
  fi
  for framework in "$TAILSCALE" "$IROH"; do
    for arch in $ARCHS; do
      if ! find "$framework" -type f \( -name 'libtailscale_macos.a' -o -name Iroh \) -exec lipo -verify_arch "$arch" '{}' \; -print | grep -q .; then
        echo "Missing $arch in $framework. Rebuild the native dependencies first." >&2
        exit 1
      fi
    done
  done
  ARCHIVE="$WORK/LunaMac.xcarchive"
  xcodebuild -project Luna.xcodeproj -scheme LunaVaultMac -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$WORK/DerivedData" \
    -archivePath "$ARCHIVE" "ARCHS=$ARCHS" ONLY_ACTIVE_ARCH=NO \
    "CODE_SIGN_IDENTITY=$LUNA_MAC_SIGNING_IDENTITY" ENABLE_HARDENED_RUNTIME=YES archive
fi
APP="$WORK/stage/Luna Vault.app"
mkdir -p "$WORK/stage"
ditto "$ARCHIVE/Products/Applications/Luna Vault.app" "$APP"
# Iroh is embedded as a framework. Sign it before sealing the app, and
# refuse unfamiliar nested code until its signing order has been reviewed.
if [[ -d "$APP/Contents/PlugIns" || -d "$APP/Contents/Helpers" ]]; then
  echo "Review and sign nested code before distributing this bundle." >&2; exit 1
fi
FRAMEWORKS="$APP/Contents/Frameworks"
if [[ -d "$FRAMEWORKS" ]]; then
  for framework in "$FRAMEWORKS"/*; do
    if [[ "$(basename "$framework")" != Iroh.framework ]]; then
      echo "Review unexpected framework $framework before distributing." >&2; exit 1
    fi
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$framework"
  done
fi
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
for arch in $ARCHS; do lipo -verify_arch "$arch" "$APP/Contents/MacOS/LunaVaultMacCompanion"; done
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/app.zip"
asc notarization submit --file "$WORK/app.zip" --wait --timeout 1h --pretty > "$WORK/app-notary.json"
python3 - "$WORK/app-notary.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
def accepted(value):
    if isinstance(value, dict):
        return any((k.lower() == "status" and str(v).lower() == "accepted") or accepted(v) for k, v in value.items())
    return isinstance(value, list) and any(map(accepted, value))
if not accepted(data):
    sys.exit("Apple did not report Accepted. Inspect the notarization result.")
PY
xcrun stapler staple "$APP"
ln -s /Applications "$WORK/stage/Applications"
DMG="$WORK/Luna-Mac.dmg"
if ! hdiutil create -volname "Luna Mac" -srcfolder "$WORK/stage" -format UDZO -ov "$DMG"; then
  # Some macOS versions report Resource busy when copying a signed app
  # directly into a compressed image. Build a writable image first.
  SIZE_MB=$(( $(du -sk "$WORK/stage" | cut -f1) / 1024 + 128 ))
  IMAGE="$WORK/writable.dmg"
  MOUNT="$WORK/mount"
  mkdir -p "$MOUNT"
  hdiutil create -size "${SIZE_MB}m" -fs HFS+ -volname "Luna Mac" "$IMAGE"
  hdiutil attach -nobrowse -noautoopen -mountpoint "$MOUNT" "$IMAGE"
  trap 'hdiutil detach "$MOUNT" || hdiutil detach -force "$MOUNT"' EXIT
  ditto "$APP" "$MOUNT/Luna Vault.app"
  ln -s /Applications "$MOUNT/Applications"
  hdiutil detach "$MOUNT" || hdiutil detach -force "$MOUNT"
  trap - EXIT
  hdiutil convert "$IMAGE" -format UDZO -ov -o "$DMG"
fi
codesign --timestamp --sign "$IDENTITY" "$DMG"
asc notarization submit --file "$DMG" --wait --timeout 1h --pretty > "$WORK/dmg-notary.json"
python3 - "$WORK/dmg-notary.json" <<'PY'
import json, sys
def accepted(value):
    if isinstance(value, dict):
        return any((k.lower() == "status" and str(v).lower() == "accepted") or accepted(v) for k, v in value.items())
    return isinstance(value, list) and any(map(accepted, value))
if not accepted(json.load(open(sys.argv[1]))):
    sys.exit("Apple did not report Accepted. Inspect the notarization result.")
PY
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type execute --verbose=2 "$APP"
echo "Notarized download: $DMG"
if [[ -n "$TAG" ]]; then
  gh release create "$TAG" "$DMG" --repo diaruga777/Luna --target "$(git rev-parse HEAD)" \
    --title "Luna Mac $TAG" --notes "Luna Mac for $ARCH."
  RELEASE_ID="$(gh api "repos/diaruga777/Luna/releases/tags/$TAG" --jq .id)"
  gh api --method PATCH "repos/diaruga777/Luna/releases/$RELEASE_ID" -f make_latest=true --silent
fi
