#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/EditorBridgeHelper.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Resources/Helper-Info.plist" "$APP/Contents/Info.plist"
xcrun swiftc -O -target arm64-apple-macos12.0 "$ROOT/Sources/Helper/EditorBridgeHelper.swift" -o "$APP/Contents/MacOS/EditorBridgeHelper"
chmod +x "$APP/Contents/MacOS/EditorBridgeHelper"
echo "Built $APP"
