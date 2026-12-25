# UEFN Mac Patcher

SwiftUI CrossOver patch manager by iFlone · Version 1.0.0.

The manager has one **Enable EditorBridge** switch, which enables native Finder, native Import picker, and automatic helper startup together. The main window uses macOS translucent material and is fixed at 720 × 610 points. The internal bridge DLL and helper retain their names.

Build with `./Scripts/build-all.sh`, then `open "build/UEFN Mac Patcher.app"`. Requires Apple build tools and LLVM-MinGW. Test in an isolated bottle before modifying an existing installation.

# EditorBridge

Native SwiftUI patch manager for UEFN running in CrossOver on Apple Silicon. Source includes the Windows ARM64X COM bridge and the macOS AppKit Finder/file-picker helper.

## Status

**Development preview — not validated on a clean Mac or a fresh bottle.** The bridge source is based on the provided `EditorBridge-startup-source.zip`, with an added helper startup call. The user's later locally compiled working DLL was not provided; exact binary equivalence is **not guaranteed**. Review and test in a disposable bottle before distribution. No compiled DLL is committed.

## Requirements

- macOS 13+, Apple Silicon, Xcode Command Line Tools (`xcrun swiftc`)
- CrossOver Preview or CrossOver installed under `/Applications`
- LLVM-MinGW with ARM64 and ARM64EC compilers and ARM64X linking (set `LLVM_MINGW_BIN` if not in `~/Developer/llvm-mingw/bin`)
- UEFN installed in a CrossOver ARM64 bottle

## Build

```bash
./Scripts/build-all.sh
open build/EditorBridge.app
```

The Xcode project builds the SwiftUI **manager UI**; `build-all.sh` packages the Windows DLL and native helper into a distributable manager app. The Xcode target alone does not include the installer payload.

## Installation

1. Quit UEFN.
2. Launch `build/EditorBridge.app`.
3. Choose the bottle (defaults to **Epic Games Store** if present).
4. Check Finder, native file picker, and automatic startup.
5. Click **Apply Patches**.

The installer backs up the original TaskbarList and FileOpenDialog COM registry keys per bottle, copies the DLL to `C:\editorbridge`, creates a separate helper app per bottle under the current user's Application Support directory, and writes the actual IPC path at install time. No username or bottle name is embedded in the binary.

## Rollback

Quit UEFN and select **Uninstall / Roll Back**. The installer restores the saved COM registrations. Backups remain in the bottle at `C:\editorbridge\installer-backup` for audit. This does not undo unrelated manual patches made before installation.

## Known limitations / security

- Current DLL uses COM registration interception; only use in a dedicated UEFN bottle and keep backups.
- Installer uses `wine reg` with a bottle name, and assumes a conventional CrossOver bottle location. It rejects missing wine executables.
- The current DLL's native-helper launcher uses Wine `CreateProcessW` with `/usr/bin/open`; this needs verification on other CrossOver versions.
- Finder and picker toggles are not completely independent at the DLL level; startup is recommended when Finder is enabled.
- The helper stores IPC messages in the bottle. Keep the bottle private to your macOS user.
- The app is unsigned and unnotarized. Do not distribute as a production installer before code signing, testing, and review.
- The installer does not detect every possible UEFN process name; close UEFN manually before applying patches.

## Repository

`Sources/Manager` SwiftUI app; `Sources/Helper` native AppKit helper; `Sources/Windows` Windows DLL; `Scripts` builds and reversible installation; `Resources` app bundle plists; `EditorBridge.xcodeproj` native Xcode project.

## License

No license has been assigned to the imported bridge code. Confirm ownership and choose a license before publishing.

## UI update
The manager uses one EditorBridge toggle, a separate console window, and a GitHub placeholder until the repository URL is published. Installation status distinguishes an existing manual installation from a manager-backed installation. Uninstall remains disabled for installations without a valid manager backup. The status is not a runtime verification of UEFN behavior.
