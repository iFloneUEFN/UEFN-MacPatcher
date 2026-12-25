#!/usr/bin/env bash
set -euo pipefail
ACTION="${1:?install or uninstall}"
BOTTLE="${2:?absolute bottle path}"
FINDER="${3:-1}"; PICKER="${4:-1}"; STARTUP="${5:-1}"
[[ "$BOTTLE" == /* && -d "$BOTTLE/drive_c" ]] || { echo "Invalid bottle"; exit 2; }
for flag in "$FINDER" "$PICKER" "$STARTUP"; do [[ "$flag" == 0 || "$flag" == 1 ]] || exit 2; done
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAYLOAD="$ROOT/Payload"
DRIVE="$BOTTLE/drive_c"
TARGET="$DRIVE/editorbridge"
BACKUP="$TARGET/installer-backup"
CROSSOVER="${CROSSOVER_APP:-/Applications/CrossOver Preview.app}"
if [[ ! -x "$CROSSOVER/Contents/SharedSupport/CrossOver/bin/wine" ]]; then
  CROSSOVER="/Applications/CrossOver.app"
fi
WINE="$CROSSOVER/Contents/SharedSupport/CrossOver/bin/wine"
[[ -x "$WINE" ]] || { echo "CrossOver wine executable not found"; exit 2; }
BOTTLE_NAME="$(basename "$BOTTLE")"
REG() { "$WINE" --bottle "$BOTTLE_NAME" reg "$@"; }
TASK='HKCR\CLSID\{56FDF344-FD6D-11D0-958A-006097C9A090}\InprocServer32'
PICK='HKCR\CLSID\{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}\InprocServer32'
# Do not mutate the registry while UEFN is running.
if pgrep -f '[U]nrealEditorFortnite-Win64-Shipping.exe' >/dev/null; then
  echo "UEFN appears to be running. Quit UEFN and retry."; exit 3
fi
mkdir -p "$TARGET" "$BACKUP" "$TARGET/ipc"
if [[ "$ACTION" == install ]]; then
  [[ -f "$PAYLOAD/EditorBridge.dll" && -d "$PAYLOAD/EditorBridgeHelper.app" ]] || { echo "Build payload first"; exit 2; }
  # First installation only: never replace the original rollback state on reapply.
  if [[ ! -f "$BACKUP/created" ]]; then
    REG export 'HKCR\CLSID\{56FDF344-FD6D-11D0-958A-006097C9A090}' "$BACKUP/taskbar.reg" /y
    REG export 'HKCR\CLSID\{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}' "$BACKUP/picker.reg" /y
    [[ ! -f "$TARGET/EditorBridge.dll" ]] || cp -p "$TARGET/EditorBridge.dll" "$BACKUP/previous.dll"
    touch "$BACKUP/created"
  fi
  # Each bottle has its own helper app, avoiding a shared hardcoded username/path.
  HELPER="$HOME/Library/Application Support/EditorBridge/Helpers/$(printf '%s' "$BOTTLE" | shasum -a 256 | cut -c1-16)/EditorBridgeHelper.app"
  mkdir -p "$(dirname "$HELPER")"
  rm -rf "$HELPER.tmp"
  ditto "$PAYLOAD/EditorBridgeHelper.app" "$HELPER.tmp"
  printf '%s\n' "$TARGET/ipc" > "$HELPER.tmp/Contents/Resources/ipc-path.txt"
  rm -rf "$HELPER"
  mv "$HELPER.tmp" "$HELPER"
  printf '%s\n' "$HELPER" > "$TARGET/helper.txt"
  cp "$PAYLOAD/EditorBridge.dll" "$TARGET/EditorBridge.dll"
  if [[ "$FINDER" == 1 ]]; then touch "$TARGET/finder-enable"; else rm -f "$TARGET/finder-enable"; fi
  if [[ "$STARTUP" == 1 ]]; then rm -f "$TARGET/startup-disable"; else touch "$TARGET/startup-disable"; fi
  if [[ "$PICKER" == 1 ]]; then
    REG add "$PICK" /ve /t REG_SZ /d 'C:\editorbridge\EditorBridge.dll' /f
  else
    # Restore the original picker registration when picker is disabled.
    REG import "$BACKUP/picker.reg"
  fi
  REG add "$TASK" /ve /t REG_SZ /d 'C:\editorbridge\EditorBridge.dll' /f
  echo "Installed in bottle: $BOTTLE_NAME"
  echo "Helper: $HELPER"
elif [[ "$ACTION" == uninstall ]]; then
  [[ -f "$BACKUP/created" && -f "$BACKUP/taskbar.reg" && -f "$BACKUP/picker.reg" ]] || { echo "No valid installer backup. Refusing unsafe rollback."; exit 4; }
  REG import "$BACKUP/taskbar.reg"
  REG import "$BACKUP/picker.reg"
  if [[ -f "$BACKUP/previous.dll" ]]; then
    cp "$BACKUP/previous.dll" "$TARGET/EditorBridge.dll"
  else
    rm -f "$TARGET/EditorBridge.dll"
  fi
  rm -f "$TARGET/finder-enable" "$TARGET/helper.txt"
  touch "$TARGET/startup-disable"
  echo "Restored original COM registry values. Backup retained at $BACKUP"
else
  echo "Unknown action: $ACTION"; exit 2
fi
