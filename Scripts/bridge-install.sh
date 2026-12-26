#!/usr/bin/env bash
set -euo pipefail

ACTION="${1:?install or uninstall}"
BOTTLE="${2:?absolute bottle path}"
taa=0
if [[ "$ACTION" == perf-taa-on ]]; then
    ACTION=perf-on
    taa=1
fi
FINDER="${3:-1}"
PICKER="${4:-1}"
STARTUP="${5:-1}"

[[ "$ACTION" == install || "$ACTION" == uninstall || "$ACTION" == ui-on || "$ACTION" == ui-off || "$ACTION" == urc-on || "$ACTION" == urc-off || "$ACTION" == urc-status || "$ACTION" == urc-force-on || "$ACTION" == perf-on || "$ACTION" == perf-off ]] || exit 2
[[ "$BOTTLE" == /* && -d "$BOTTLE/drive_c" ]] || {
    echo "Invalid CrossOver bottle"
    exit 2
}

for flag in "$FINDER" "$PICKER" "$STARTUP"; do
    [[ "$flag" == 0 || "$flag" == 1 ]] || exit 2
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAYLOAD="$ROOT/Payload"
if [[ ! -d "$PAYLOAD" ]]; then
    PAYLOAD="$ROOT/build/UEFN Mac Patcher.app/Contents/Resources/Payload"
fi
TARGET="$BOTTLE/drive_c/editorbridge"
BACKUP="$TARGET/installer-backup"
BOTTLE_NAME="$(basename "$BOTTLE")"

HELPER_ID="$(printf '%s' "$BOTTLE" | shasum -a 256 | cut -c1-16)"
HELPER="$HOME/Library/Application Support/EditorBridge/Helpers/$HELPER_ID/EditorBridgeHelper.app"


# The host CPU and UEFN executable do not distinguish ARM64X Wine from
# Intel Wine under Rosetta. Select the payload for the bottle's system DLLs.
config_value() {
    sed -nE 's/^[[:space:]]*"'"$1"'"[[:space:]]*=[[:space:]]*"([^"]*)".*/\1/p' "$BOTTLE/cxbottle.conf" | head -1
}
WINPAYLOAD="$PAYLOAD"
case "$(LC_ALL=C /usr/bin/file -Lb "$BOTTLE/drive_c/windows/system32/ntdll.dll")" in
    *PE32+*x86-64*) arch=x86_64; WINPAYLOAD="$PAYLOAD/x86_64" ;;
    *PE32+*Aarch64*|*PE32+*ARM64*) arch=arm64 ;;
    *) echo "Unsupported or missing 64-bit Windows runtime in $BOTTLE"; exit 2 ;;
esac
version=$(config_value Version)
regular="/Applications/CrossOver.app"
preview="/Applications/CrossOver Preview.app"
candidates=("$regular" "$preview")
if [[ "$(config_value Preview)" == 1 || "$arch" == arm64 ]]; then
    candidates=("$preview" "$regular")
fi
CROSSOVER="${CROSSOVER_APP:-}"
if [[ -z "$CROSSOVER" ]]; then
    for app in "${candidates[@]}"; do
        [[ -x "$app/Contents/SharedSupport/CrossOver/bin/wine" ]] || continue
        if [[ -z "$CROSSOVER" ]]; then CROSSOVER="$app"; fi
        if [[ -n "$version" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null)" == "$version" ]]; then
            CROSSOVER="$app"
            break
        fi
    done
fi
WINE="$CROSSOVER/Contents/SharedSupport/CrossOver/bin/wine"
[[ -x "$WINE" ]] || { echo "CrossOver Wine executable not found"; exit 2; }
if [[ "$ACTION" == urc-status || "$ACTION" == urc-on ]]; then
    # Compare release components only. CFBundleVersion also includes a build number.
    release=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$CROSSOVER/Contents/Info.plist" 2>/dev/null || true)
    eligible=0
    if [[ "$release" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)(\.[0-9]+)?$ ]]; then
        major=$((10#${BASH_REMATCH[1]}))
        minor=$((10#${BASH_REMATCH[2]}))
        patch=$((10#${BASH_REMATCH[3]}))
        if (( major < 26 || (major == 26 && (minor < 3 || (minor == 3 && patch == 0))) )); then
            eligible=1
        fi
        release="$major.$minor.$patch"
    fi
    if [[ "$ACTION" == urc-status ]]; then echo "$eligible ${release:-Unknown}"; exit 0; fi
    [[ "$eligible" == 1 ]] || { echo "EditorURCFix requires CrossOver 26.3.0 or earlier unless explicitly overridden."; exit 4; }
fi
echo "Using $(basename "$CROSSOVER") for $arch bottle ($version)"
REG() {
    "$WINE" --no-gui --no-update --bottle "$BOTTLE" reg "$@"
}

TASK='HKCR\CLSID\{56FDF344-FD6D-11D0-958A-006097C9A090}'
PICK='HKCR\CLSID\{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}'
DLL='C:\editorbridge\EditorBridge.dll'

if pgrep -f '[U]nrealEditorFortnite-Win64-Shipping.exe' >/dev/null; then
    echo "UEFN is running. Close it before applying changes."
    exit 3
fi

UI="$BOTTLE/drive_c/EditorUIFixes"
LOADER='C:\EditorUIFixes\EditorLoader.dll'
KEY="$TASK\InprocServer32"
ORIGINAL='C:\windows\system32\explorerframe.dll'
registered() {
    local result
    if ! result=$(REG query "$KEY" /ve); then
        echo "Cannot read the taskbar registration with $CROSSOVER. Check the bottle and CrossOver version." >&2
        exit 4
    fi
    printf '%s\n' "$result" | tr -d '\r' | grep -Fi 'REG_SZ' | sed -E 's/^.*REG_SZ[[:space:]]+//' | grep -Fix -- "$1" >/dev/null
}
loader_enabled() {
    [[ -f "$UI/installed" && -s "$UI/taskbar.reg" && -s "$UI/EditorLoader.dll" && ( -s "$UI/EditorUIFixes.dll" || -s "$UI/editorurcfix.dll" || -s "$UI/EditorPerformance.dll" ) ]]
}
# An earlier development build left its files in place when switched off.
# Keep that payload intact, and migrate only an inactive, verified install.
legacy=""
if [[ -e "$UI" || -L "$UI" ]]; then
    if [[ -L "$UI" ]]; then echo "Refusing linked UI folder"; exit 4; fi
    if loader_enabled; then
        registered "$LOADER" || { echo "Changed taskbar registration"; exit 4; }
    elif [[ "$ACTION" == ui-* || "$ACTION" == perf-* || "$ACTION" == urc-* ]]; then
        for file in instance sha256 EditorUIFixes.dll; do
            [[ -f "$UI/$file" && ! -L "$UI/$file" ]] || { echo "Unmanaged UI folder"; exit 4; }
        done
        instance=$(cat "$UI/instance")
        [[ "$instance" =~ ^[0-9a-f]{32}$ &&
           ! -e "$HOME/Library/LaunchAgents/com.iflone.EditorUIFixes.$instance.plist" &&
           "$(shasum -a 256 "$UI/EditorUIFixes.dll" | cut -d' ' -f1)" == "$(cat "$UI/sha256")" ]] ||
            { echo "Legacy UI install is active or modified"; exit 4; }
        legacy="$UI.previous-$instance"
        [[ ! -e "$legacy" && ! -L "$legacy" ]] || exit 4
    elif registered "$LOADER"; then
        echo "Incomplete UI installation"
        exit 4
    fi
fi
module=EditorUIFixes.dll
if [[ "$ACTION" == urc-* ]]; then module=editorurcfix.dll; fi
if [[ "$ACTION" == perf-* ]]; then module=EditorPerformance.dll; fi
set_performance_mode() {
    [[ "$ACTION" == perf-on ]] || return 0
    local marker="$UI/EditorPerformance.taa"
    if (( taa )); then
        [[ ! -L "$marker" && ! -d "$marker" ]] || return 4
        touch "$marker"
    else
        rm -f "$marker"
    fi
}
if [[ "$ACTION" == ui-on || "$ACTION" == perf-on || "$ACTION" == urc-on || "$ACTION" == urc-force-on ]]; then
    [[ -s "$WINPAYLOAD/$module" && -s "$WINPAYLOAD/EditorLoader.dll" ]] || { echo "Missing payload"; exit 2; }
    if loader_enabled; then
        if [[ -s "$UI/$module" && "$ACTION" != perf-on ]]; then
            # Refresh only EditorUIFixes. Preserve shared loader and registration.
            if [[ "$ACTION" == ui-on ]]; then
                [[ -f "$UI/$module" && ! -L "$UI/$module" ]] || exit 4
                staged=$(mktemp "$UI/.update.XXXXXXXX")
                trap 'rm -f "$staged"' EXIT
                cp -p "$WINPAYLOAD/$module" "$staged"
                mv -f "$staged" "$UI/$module"
                echo "$module updated for the next UEFN launch."
            fi
            exit 0
        fi
        # Upgrade the old UI-only loader before adding a second module.
        staging=$(mktemp -d "$UI/.install.XXXXXXXX")
        trap 'rm -f "$staging/EditorLoader.dll" "$staging/$module"; rmdir "$staging"' EXIT
        cp "$WINPAYLOAD/EditorLoader.dll" "$WINPAYLOAD/$module" "$staging/"
        mv -f "$staging/EditorLoader.dll" "$UI/EditorLoader.dll"
        mv -f "$staging/$module" "$UI/$module"
        set_performance_mode
        echo "$module enabled for the next UEFN launch."
        exit 0
    fi
    if [[ -f "$BACKUP/installation-complete" ]]; then
        registered "$DLL" && [[ -s "$BACKUP/taskbar.reg" ]] || { echo "Unexpected EditorBridge registration"; exit 4; }
    else
        registered "$ORIGINAL" || { echo "Unknown taskbar server"; exit 4; }
    fi
    if [[ -n "$legacy" ]]; then mv "$UI" "$legacy"; fi
    mkdir "$UI" || { if [[ -n "$legacy" ]]; then mv "$legacy" "$UI"; fi; exit 4; }
    trap 'rm -f "$UI"/{installed,taskbar.reg,EditorLoader.dll,EditorPerformance.taa,"$module"}; rmdir "$UI"; if [[ -n "$legacy" ]]; then mv "$legacy" "$UI"; fi' ERR
    cp "$WINPAYLOAD/EditorLoader.dll" "$WINPAYLOAD/$module" "$UI/"
    if [[ -f "$BACKUP/installation-complete" ]]; then
        cp "$BACKUP/taskbar.reg" "$UI/taskbar.reg"
    else
        REG export "$TASK" "$UI/taskbar.reg" /y
    fi
    set_performance_mode
    touch "$UI/installed"
    REG add "$KEY" /ve /t REG_SZ /d "$LOADER" /f
    trap - ERR
    echo "$module enabled for the next UEFN launch."
    exit 0
elif [[ "$ACTION" == ui-off || "$ACTION" == perf-off || "$ACTION" == urc-off ]]; then
    if ! loader_enabled || [[ ! -f "$UI/$module" ]]; then exit 0; fi
    for other in EditorPerformance.dll EditorUIFixes.dll editorurcfix.dll; do
        [[ "$other" != "$module" && -s "$UI/$other" ]] || continue
        if [[ "$ACTION" == perf-off ]]; then rm -f "$UI/EditorPerformance.taa"; fi
        rm "$UI/$module"
        if [[ "$ACTION" == urc-off ]]; then rm -f "$UI/editorurcfix.log"; fi
        echo "$module removed."
        exit 0
    done
    if [[ -f "$BACKUP/installation-complete" ]]; then
        REG add "$KEY" /ve /t REG_SZ /d "$DLL" /f
    else
        REG import "$UI/taskbar.reg"
    fi
    rm -f "$UI"/{installed,taskbar.reg,EditorLoader.dll,EditorPerformance.taa,"$module",startup.log,editorurcfix.log}
    rmdir "$UI" || echo "Additional files retained."
    echo "$module removed."
    exit 0
fi

save_file() {
    local name="$1"
    if [[ -e "$TARGET/$name" ]]; then
        cp -p "$TARGET/$name" "$BACKUP/$name.original"
        touch "$BACKUP/$name.existed"
    else
        touch "$BACKUP/$name.absent"
    fi
}

restore_file() {
    local name="$1"
    if [[ -f "$BACKUP/$name.existed" ]]; then
        cp -p "$BACKUP/$name.original" "$TARGET/$name"
    elif [[ -f "$BACKUP/$name.absent" ]]; then
        rm -f "$TARGET/$name"
    else
        echo "Missing backup state for $name"
        return 1
    fi
}

backup_valid() {
    [[ -f "$BACKUP/created" &&
       -f "$BACKUP/taskbar.reg" &&
       -f "$BACKUP/picker.reg" ]] || return 1

    for name in EditorBridge.dll helper.txt finder-enable startup-disable; do
        if [[ -f "$BACKUP/$name.existed" ]]; then
            [[ -f "$BACKUP/$name.original" ]] || return 1
        elif [[ ! -f "$BACKUP/$name.absent" ]]; then
            return 1
        fi
    done
}

# Only the UEFN Engine import reads this private command. Leave system
# Code associations, PATH and existing Windows editors untouched.
VERSE_KEY='HKCU\Software\EditorBridge\VerseCommand'
VERSE_CMD='"C:\editorbridge\Code.exe" "%1"'
# UEFN looks for bin/code.cmd beside Code.exe before deciding whether
# to offer its Windows installer. Back up this new file on upgrades too.
save_code_command() {
    local BACKUP="$1"
    if [[ -f "$BACKUP/bin/code.cmd.absent" || -f "$BACKUP/bin/code.cmd.existed" ]]; then
        return 0
    fi
    mkdir -p "$BACKUP/bin"
    if [[ ! -d "$TARGET/bin" ]]; then touch "$BACKUP/bin.absent"; fi
    save_file bin/code.cmd
}

install_code_command() {
    mkdir -p "$TARGET/bin"
    printf '%s\r\n' '@echo off' '@rem EditorBridge managed VS Code launcher' \
        '"%~dp0..\Code.exe" %*' > "$TARGET/bin/code.cmd.tmp"
    mv "$TARGET/bin/code.cmd.tmp" "$TARGET/bin/code.cmd"
}

save_verse() {
    local BACKUP="$1"
    mkdir -p "$BACKUP"
    save_code_command "$BACKUP"
    save_file Code.exe
    save_file vscode-enable
    save_file vscode-diagnostics-enable
    if REG query "$VERSE_KEY" >/dev/null 2>&1; then
        REG export "$VERSE_KEY" "$BACKUP/command.reg" /y
    fi
    touch "$BACKUP/complete"
}

restore_verse() {
    local BACKUP="$1"
    [[ -f "$BACKUP/complete" ]] || return 0
    if [[ -f "$BACKUP/bin/code.cmd.absent" || -f "$BACKUP/bin/code.cmd.existed" ]]; then
        restore_file bin/code.cmd
        if [[ -f "$BACKUP/bin.absent" ]]; then rmdir "$TARGET/bin" 2>/dev/null || true; fi
    fi
    restore_file Code.exe
    restore_file vscode-enable
    if [[ -f "$BACKUP/vscode-diagnostics-enable.existed" || -f "$BACKUP/vscode-diagnostics-enable.absent" ]]; then
        restore_file vscode-diagnostics-enable
    fi
    if [[ -f "$BACKUP/command.reg" ]]; then
        REG import "$BACKUP/command.reg"
    elif REG query "$VERSE_KEY" >/dev/null 2>&1; then
        REG delete "$VERSE_KEY" /f
    fi
}

restore_original() {
    backup_valid || {
        echo "Backup incomplete. Refusing unsafe rollback."
        return 4
    }

    if [[ -d "$BACKUP/verse" && ! -f "$BACKUP/verse/complete" ]]; then
        echo "Incomplete Verse backup. Aborting rollback."
        return 4
    fi
    if ! loader_enabled; then REG import "$BACKUP/taskbar.reg"; fi
    REG import "$BACKUP/picker.reg"

    restore_verse "$BACKUP/verse"
    restore_file EditorBridge.dll
    restore_file helper.txt
    restore_file finder-enable
    restore_file startup-disable
}

helper_belongs_to_bottle() {
    local external="$(dirname "$HELPER")/ipc-path.txt"
    local legacy="$HELPER/Contents/Resources/ipc-path.txt"
    local expected="$TARGET/ipc"

    if [[ -f "$external" ]]; then
        [[ "$(cat "$external")" == "$expected" ]]
    elif [[ -f "$legacy" ]]; then
        [[ "$(cat "$legacy")" == "$expected" ]]
    else
        return 1
    fi
}

if [[ "$ACTION" == install ]]; then

    [[ -f "$WINPAYLOAD/EditorBridge.dll" && -f "$WINPAYLOAD/Code.exe" &&
       -d "$PAYLOAD/EditorBridgeHelper.app" ]] || {
        echo "Build payload first"
        exit 2
    }

    # A previous failed first registry export can leave an empty directory.
    if [[ -d "$BACKUP" && ! -L "$BACKUP" && ! -e "$BACKUP/created" ]]; then
        rmdir "$BACKUP" 2>/dev/null || true
    fi
    if [[ -e "$BACKUP" && ! -f "$BACKUP/created" ]]; then
        echo "Incomplete backup directory exists. Refusing installation."
        exit 4
    fi

    if [[ -f "$BACKUP/created" ]]; then
        backup_valid || {
            echo "Existing backup is incomplete or incompatible."
            exit 4
        }
        if [[ ! -f "$BACKUP/installation-complete" ]]; then
            echo "Reusing verified original backup after rollback."
        fi
    else
        mkdir -p "$TARGET" "$BACKUP"

        if loader_enabled; then
            cp "$UI/taskbar.reg" "$BACKUP/taskbar.reg"
        else
            REG export "$TASK" "$BACKUP/taskbar.reg" /y
        fi
        REG export "$PICK" "$BACKUP/picker.reg" /y

        for name in EditorBridge.dll helper.txt finder-enable startup-disable; do
            save_file "$name"
        done

        touch "$BACKUP/created"
    fi

    if [[ -d "$BACKUP/verse" && ! -f "$BACKUP/verse/complete" ]]; then
        echo "Incomplete Verse backup. Preserve and inspect it before reinstalling."
        exit 4
    fi
    if [[ ! -f "$BACKUP/verse/complete" ]]; then
        save_verse "$BACKUP/verse"
    fi
    save_code_command "$BACKUP/verse"
    TRANSACTION="$(mktemp -d "${TMPDIR:-/tmp}/editorbridge-transaction.XXXXXX")"

    if [[ -f "$BACKUP/installation-complete" ]]; then
        save_verse "$TRANSACTION/verse"
        cp -p "$TARGET/EditorBridge.dll" "$TRANSACTION/EditorBridge.dll"
        cp -p "$TARGET/helper.txt" "$TRANSACTION/helper.txt"
        [[ ! -f "$TARGET/finder-enable" ]] || touch "$TRANSACTION/finder-enable"
        [[ ! -f "$TARGET/startup-disable" ]] || touch "$TRANSACTION/startup-disable"
        REG export "$TASK" "$TRANSACTION/taskbar.reg" /y
        REG export "$PICK" "$TRANSACTION/picker.reg" /y
        if [[ -d "$HELPER" ]]; then
            ditto "$HELPER" "$TRANSACTION/EditorBridgeHelper.app"
        fi
        if [[ -f "$(dirname "$HELPER")/ipc-path.txt" ]]; then
            cp -p "$(dirname "$HELPER")/ipc-path.txt" \
                "$TRANSACTION/ipc-path.txt"
        fi
        touch "$TRANSACTION/previous-installed"
    fi

    recover() {
        local result=$?
        trap - ERR

        echo "Installation failed (exit $result). Attempting recovery."

        if [[ -f "$TRANSACTION/previous-installed" ]]; then
            restore_verse "$TRANSACTION/verse" || true
            REG import "$TRANSACTION/taskbar.reg" || true
            REG import "$TRANSACTION/picker.reg" || true
            cp -p "$TRANSACTION/EditorBridge.dll" "$TARGET/EditorBridge.dll" || true
            cp -p "$TRANSACTION/helper.txt" "$TARGET/helper.txt" || true

            if [[ -f "$TRANSACTION/finder-enable" ]]; then
                touch "$TARGET/finder-enable"
            else
                rm -f "$TARGET/finder-enable"
            fi

            if [[ -f "$TRANSACTION/startup-disable" ]]; then
                touch "$TARGET/startup-disable"
            else
                rm -f "$TARGET/startup-disable"
            fi

            if [[ -d "$TRANSACTION/EditorBridgeHelper.app" ]]; then
                rm -rf "$HELPER"
                ditto "$TRANSACTION/EditorBridgeHelper.app" "$HELPER" || true
            fi

            if [[ -f "$TRANSACTION/ipc-path.txt" ]]; then
                cp -p "$TRANSACTION/ipc-path.txt" \
                    "$(dirname "$HELPER")/ipc-path.txt" || true
            else
                rm -f "$(dirname "$HELPER")/ipc-path.txt"
            fi

            touch "$BACKUP/installation-complete"
        else
            restore_original || true

            # Remove a newly installed helper only if it belongs to this bottle.
            if [[ -d "$HELPER" ]]; then
                if helper_belongs_to_bottle; then
                    rm -rf "$HELPER"
                    rm -f "$(dirname "$HELPER")/ipc-path.txt"
                    echo "Recovery: Removed bottle-specific helper."
                else
                    echo "Recovery: Helper identity mismatch; preserving it."
                fi
            fi

            rm -f "$BACKUP/installation-complete"
        fi

        rm -f "$(dirname "$HELPER")/ipc-path.txt.tmp"
        rm -rf "$HELPER.tmp"
        rm -rf "$TRANSACTION"
        exit "$result"
    }

    trap recover ERR

    mkdir -p "$(dirname "$HELPER")" "$TARGET/ipc"

    if [[ -d "$HELPER" ]] && ! helper_belongs_to_bottle; then
        echo "Helper ownership mismatch. Refusing overwrite."
        exit 4
    fi

    rm -rf "$HELPER.tmp"
    ditto "$PAYLOAD/EditorBridgeHelper.app" "$HELPER.tmp"

    # Configuration lives outside the signed application bundle.
    printf '%s\n' "$TARGET/ipc" > "$(dirname "$HELPER")/ipc-path.txt.tmp"

    # Verify the copied helper before activating it.
    codesign --verify --strict "$HELPER.tmp"

    rm -rf "$HELPER"
    mv "$HELPER.tmp" "$HELPER"
    mv "$(dirname "$HELPER")/ipc-path.txt.tmp" \
       "$(dirname "$HELPER")/ipc-path.txt"

    printf '%s\n' "$HELPER" > "$TARGET/helper.txt"

    cp "$WINPAYLOAD/Code.exe" "$TARGET/Code.exe"
    install_code_command
    REG add "$VERSE_KEY" /ve /t REG_SZ /d "$VERSE_CMD" /f
    touch "$TARGET/vscode-enable"
    if [[ -f "$BACKUP/verse/vscode-diagnostics-enable.existed" ]]; then
        rm -f "$TARGET/vscode-diagnostics-enable"
    fi
    cp "$WINPAYLOAD/EditorBridge.dll" "$TARGET/EditorBridge.dll"

    if [[ "$FINDER" == 1 ]]; then
        touch "$TARGET/finder-enable"
    else
        rm -f "$TARGET/finder-enable"
    fi

    if [[ "$STARTUP" == 1 ]]; then
        rm -f "$TARGET/startup-disable"
    else
        touch "$TARGET/startup-disable"
    fi

    if [[ "$PICKER" == 1 ]]; then
        REG add "$PICK\\InprocServer32" /ve /t REG_SZ /d "$DLL" /f
    else
        REG import "$BACKUP/picker.reg"
    fi

    if ! loader_enabled; then REG add "$KEY" /ve /t REG_SZ /d "$DLL" /f; fi

    touch "$BACKUP/installation-complete"

    trap - ERR
    rm -rf "$TRANSACTION"

    echo "EditorBridge installed successfully."
    echo "Bottle: $BOTTLE_NAME"
    echo "Helper: $HELPER"

elif [[ "$ACTION" == uninstall ]]; then

    [[ -f "$BACKUP/installation-complete" ]] || {
        echo "No completed managed installation. Refusing rollback."
        exit 4
    }

    restore_original
    rm -f "$TARGET/ipc/code-version.txt"

    if [[ -d "$HELPER" ]]; then
        if helper_belongs_to_bottle; then
            rm -rf "$HELPER"
            rm -f "$(dirname "$HELPER")/ipc-path.txt"
            echo "Removed bottle-specific helper."
        else
            echo "Helper configuration mismatch; leaving helper untouched."
        fi
    fi

    rm -f "$BACKUP/installation-complete"

    echo "Original registry and files restored."
    echo "Backup retained: $BACKUP"
fi
