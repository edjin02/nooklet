#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
d="$PWD/.build/BoringDerived/Build/Products/Debug"
f="$d/Nooklet.app/Contents/Frameworks"
m="$d/Nooklet.app/Contents/MacOS"
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -parse-as-library -I "$d" -F "$d" -F "$f" -Xlinker -rpath -Xlinker "$m" -Xlinker -rpath -Xlinker "$f" "$m/Nooklet.debug.dylib" scripts/ShelfVisual.swift -o .build/shelf-visual
.build/shelf-visual
