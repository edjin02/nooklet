#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
derived="$PWD/.build/BoringDerived"
xcodebuild -project BoringNotch/boringNotch.xcodeproj -scheme boringNotch \
    -configuration Debug -destination 'platform=macOS' -derivedDataPath "$derived" \
    -onlyUsePackageVersionsFromResolvedFile CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
bundle="$PWD/.build/Nooklet.app"
mkdir -p "$bundle"
rsync -a --delete "$derived/Build/Products/Debug/Nooklet.app/" "$bundle/"
printf '%s\n' "$bundle"
