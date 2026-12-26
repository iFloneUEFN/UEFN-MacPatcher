#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/EditorBridgeHelper.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Resources/Helper-Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Sources/Helper/EditorBridgeHelper.swift" "$ROOT/build/main.swift"
for arch in arm64 x86_64; do
    xcrun swiftc -O -target "$arch"-apple-macos12.0 "$ROOT/build/main.swift" "$ROOT/Sources/Helper/VerseWorkspace.swift" "$ROOT/Sources/Helper/VerseLauncher.swift" -o "$ROOT/build/EditorBridgeHelper-$arch"
done
xcrun lipo -create "$ROOT/build/EditorBridgeHelper"-{arm64,x86_64} -output "$APP/Contents/MacOS/EditorBridgeHelper"
chmod +x "$APP/Contents/MacOS/EditorBridgeHelper"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
