#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
xcodegen generate --spec project.yml
export LUNA_MAC_PROJECT="$PWD/PersonalMac.xcodeproj"
export LUNA_MAC_DERIVED_DATA="${LUNA_MAC_DERIVED_DATA:-$PWD/../.build-vault-mac/Personal}"
exec ../script/build_and_run.sh "$@"
