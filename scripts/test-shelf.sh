#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
app=BoringNotch/boringNotch
shelf=$app/components/Shelf
xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
    "$app"/extensions/{URL+SecurityScoped,NSItemProvider+LoadHelpers}.swift \
    "$app"/models/SharingStateManager.swift "$shelf"/Models/*.swift \
    "$shelf"/Services/{ShelfDropService,ShelfPersistenceService,TemporaryFileStorageService}.swift \
    "$shelf"/ViewModels/{ShelfSelectionModel,ShelfStateViewModel}.swift \
    "$shelf"/Views/ShelfRenderer.swift scripts/ShelfTests.swift -o .build/shelf-tests
.build/shelf-tests
