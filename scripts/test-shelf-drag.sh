#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
d="$PWD/.build/BoringDerived/Build/Products/Debug"
f="$d/Nooklet.app/Contents/Frameworks"
m="$d/Nooklet.app/Contents/MacOS"
mkdir -p .build/DragCheck.app/Contents/MacOS
ln -sfn "$d/Nooklet.app/Contents/Resources" .build/DragCheck.app/Contents/Resources
ln -sfn "$f" .build/DragCheck.app/Contents/Frameworks
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -parse-as-library -I "$d" -F "$d" -F "$f" -Xlinker -rpath -Xlinker "$m" -Xlinker -rpath -Xlinker "$f" "$m/Nooklet.debug.dylib" scripts/ShelfDrag.swift -o .build/DragCheck.app/Contents/MacOS/shelf-drag
.build/DragCheck.app/Contents/MacOS/shelf-drag
