#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/Scripts/build-windows.sh"
"$ROOT/Scripts/build-EditorUIFixes.sh"
"$ROOT/Scripts/build-helper.sh"
APP="$ROOT/build/UEFN Mac Patcher.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Scripts" "$APP/Contents/Resources/Payload"
cp "$ROOT/Resources/Manager-Info.plist" "$APP/Contents/Info.plist"
cp -X "$ROOT/Resources/Logo.png" "$APP/Contents/Resources/"
xcrun actool --compile "$APP/Contents/Resources" --app-icon AppIcon \
    --platform macosx --minimum-deployment-target 13.0 --target-device mac \
    --output-partial-info-plist "$ROOT/build/AppIcon-Info.plist" \
    --output-format human-readable-text "$ROOT/Resources/AppIcon.icon"
for arch in arm64 x86_64; do
    xcrun swiftc -O -target "$arch"-apple-macos13.0 \
  "$ROOT/Sources/Manager/EditorBridgeApp.swift" \
  "$ROOT/Sources/Manager/BridgeManager.swift" \
  "$ROOT/Sources/Manager/ContentView.swift" \
  -o "$ROOT/build/UEFN Mac Patcher-$arch" \
  -framework SwiftUI -framework AppKit
done
xcrun lipo -create "$ROOT/build/UEFN Mac Patcher"-{arm64,x86_64} -output "$APP/Contents/MacOS/UEFN Mac Patcher"
cp "$ROOT/build/windows/editorurcfix.dll" "$ROOT/build/windows/EditorUIFixes.dll" "$ROOT/build/windows/EditorPerformance.dll" "$ROOT/build/windows/EditorLoader.dll" "$APP/Contents/Resources/Payload/"
cp "$ROOT/build/windows/EditorBridge.dll" "$APP/Contents/Resources/Payload/"
cp "$ROOT/build/windows/Code.exe" "$APP/Contents/Resources/Payload/"
mkdir -p "$APP/Contents/Resources/Payload/x86_64"
cp "$ROOT/build/windows/x86_64/"{editorurcfix.dll,EditorUIFixes.dll,EditorPerformance.dll,EditorLoader.dll,EditorBridge.dll,Code.exe} "$APP/Contents/Resources/Payload/x86_64/"
ditto "$ROOT/build/EditorBridgeHelper.app" "$APP/Contents/Resources/Payload/EditorBridgeHelper.app"
cp "$ROOT/Scripts/bridge-install.sh" "$APP/Contents/Resources/Scripts/bridge-install.sh"
chmod +x "$APP/Contents/Resources/Scripts/bridge-install.sh" "$APP/Contents/MacOS/UEFN Mac Patcher"
echo "Built $APP"

# Sign completed bundles after all resources have been copied.
APP_TO_SIGN="$ROOT/build/UEFN Mac Patcher.app"
HELPER_TO_SIGN="$APP_TO_SIGN/Contents/Resources/Payload/EditorBridgeHelper.app"

echo "Signing embedded helper..."
codesign --force --sign - "$HELPER_TO_SIGN"

echo "Signing main application..."
codesign --force --sign - "$APP_TO_SIGN"

codesign --verify --deep --strict --verbose=2 "$APP_TO_SIGN"

# Refresh the Dock icon when rebuilding at the same path.
touch "$APP_TO_SIGN"

echo "Application signatures verified."
