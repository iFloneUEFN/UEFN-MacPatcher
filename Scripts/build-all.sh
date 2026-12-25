#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/Scripts/build-windows.sh"
"$ROOT/Scripts/build-helper.sh"
APP="$ROOT/build/UEFN Mac Patcher.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Scripts" "$APP/Contents/Resources/Payload"
cp "$ROOT/Resources/Manager-Info.plist" "$APP/Contents/Info.plist"
xcrun swiftc -O -target arm64-apple-macos13.0 \
  "$ROOT/Sources/Manager/EditorBridgeApp.swift" \
  "$ROOT/Sources/Manager/BridgeManager.swift" \
  "$ROOT/Sources/Manager/ContentView.swift" \
  -o "$APP/Contents/MacOS/UEFN Mac Patcher" \
  -framework SwiftUI -framework AppKit
cp "$ROOT/build/windows/EditorBridge.dll" "$APP/Contents/Resources/Payload/"
ditto "$ROOT/build/EditorBridgeHelper.app" "$APP/Contents/Resources/Payload/EditorBridgeHelper.app"
cp "$ROOT/Scripts/bridge-install.sh" "$APP/Contents/Resources/Scripts/bridge-install.sh"
chmod +x "$APP/Contents/Resources/Scripts/bridge-install.sh" "$APP/Contents/MacOS/UEFN Mac Patcher"
echo "Built $APP"
