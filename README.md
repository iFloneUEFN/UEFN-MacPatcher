<p align="center">
  <img src="Resources/AppIcon.png" width="144" height="144" alt="UEFN Mac Patcher app icon">
</p>

<h1 align="center">UEFN Mac Patcher</h1>

<p align="center">
  Open UEFN files in Finder, edit Verse in VS Code, and manage CrossOver fixes from one Mac app.
</p>

<p align="center">
  <strong>v1.0.0 · Preview</strong> &nbsp; · &nbsp; macOS 13+ &nbsp; · &nbsp; Apple silicon &amp; Intel
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> &nbsp; · &nbsp;
  <a href="#choose-your-patches">Patches</a> &nbsp; · &nbsp;
  <a href="#edit-verse-on-macos">Verse</a> &nbsp; · &nbsp;
  <a href="#update-or-roll-back">Rollback</a> &nbsp; · &nbsp;
  <a href="#build-from-source">Build</a>
</p>

## Quick start

You'll need **CrossOver** or **CrossOver Preview** in `/Applications` and a bottle with Unreal Editor for Fortnite (UEFN) already installed. The patcher supports x86-64 and ARM64 bottles.

> [!IMPORTANT]
> Back up your bottle and quit UEFN before applying or removing patches. The installer changes files and registry entries in the selected bottle. Use a dedicated UEFN bottle for this preview.

1. Unzip `UEFN-Mac-Patcher-v1.0.0-macOS-universal.zip` and move **UEFN Mac Patcher.app** to **Applications**. You can also [build it yourself](#build-from-source).
2. Open the patcher and select the CrossOver bottle that contains UEFN.
3. Turn on the patches you want. The switches only stage changes.
4. Click **Apply Patch** or **Apply Patches**. Use the terminal icon to read the installation log.
5. Close the patcher and launch UEFN as usual. The installed patches load automatically.

The preview uses an ad hoc signature and has no Apple notarization. macOS may block the first launch of a downloaded copy.

## Choose your patches

Each switch works independently. Start with **EditorBridge** if you just want Finder and VS Code integration.

| Patch | What it does | When to use it |
| --- | --- | --- |
| **EditorBridge** | Opens folders in Finder, shows native import dialogs and sends Verse files to VS Code on macOS. | You want to work with Mac apps from the editor. |
| **EditorUIFixes** | Adjusts the Home panel, window sizing, tooltips and submenu behavior. | You see a pink Home panel, clipped dialogs or submenus that close unexpectedly. |
| **EditorPerformance** | Shortens the render queue and lets UEFN release unused render targets sooner. | Your bottle uses **DXMT**. Other graphics backends leave this patch inactive. |
| **EditorURCFix** | Works around connection failures in Unreal Revision Control. | You're having trouble connecting on **CrossOver 26.3.0 or earlier**. |

<details>
<summary><strong>Rendering options and trade-offs</strong></summary>

After installing **EditorPerformance**, open **Options**, choose **TAA** or **UEFN Default**, click **Done**, then apply the change. Restart UEFN to see the result.

TAA can improve viewport frame rates, but fine details may look softer or shimmer in motion. The shorter queue can reduce throughput in CPU-heavy projects. The patch changes settings for the editor session and leaves project settings alone.

</details>

<details>
<summary><strong>Why is EditorURCFix disabled?</strong></summary>

On newer or unrecognized versions of CrossOver, the patcher locks the switch by default. If you need the workaround, open the gear menu and confirm **Allow EditorURCFix on newer versions**. Refreshing or changing bottles clears this override. You can still remove a previously installed fix after upgrading CrossOver.

</details>

## Edit Verse on macOS

1. Install [Visual Studio Code](https://code.visualstudio.com/download) on your Mac and enable **EditorBridge**.
2. In UEFN, click **Open the current project in VS Code**. Trust the generated workspace only if you trust the project.
3. Open a `.verse` file to activate Epic's extension. Compiler links open the relevant file at the reported position.

EditorBridge checks the default VS Code profile and installs Epic's bundled `Verse.vsix` if missing. If it can't locate a custom Fortnite installation, use **Extensions → Install from VSIX…** in VS Code and select the bundled file.

> [!TIP]
> Edit your source in the generated workspace. It points to the original files, so saved changes are visible in UEFN. The helper regenerates the workspace and project metadata after updates. Keep personal settings outside that generated copy.

## Update or roll back

Quit UEFN and select the correct bottle before making changes.

| Goal | Action |
| --- | --- |
| Update a patch | Open the newer patcher and click **Reinstall** beside the patch where available. |
| Remove one patch | Turn off its switch and apply the change. |
| Remove all managed patches | Click **Roll Back All…** and confirm **Roll Back**. |

EditorBridge keeps its original registry and file backups in `C:\editorbridge\installer-backup`. An **Existing installation** without a valid manager backup cannot be removed automatically. Rollback leaves the shared VS Code extension and cached Verse workspaces in place.

## Build from source

Use Xcode with Swift and Icon Composer asset support, plus LLVM-MinGW with x86-64, ARM64, ARM64EC and ARM64X linking support. The build looks for the toolchain in `~/Developer/llvm-mingw/bin`. Set `LLVM_MINGW_BIN` to use another location.

Run these commands from the repository root.

```bash
./Scripts/build-all.sh
open "build/UEFN Mac Patcher.app"
```

The script packages the universal Mac app, native helper and Windows components. The Xcode target alone builds only the manager interface.

<details>
<summary><strong>Command-line installation</strong></summary>

Build the app first and quit UEFN. Replace the example bottle name with yours. Set `CROSSOVER_APP` if CrossOver is installed in a custom location.

```bash
BOTTLE="$HOME/Library/Application Support/CrossOver/Bottles/Epic Games Store"
./Scripts/bridge-install.sh install "$BOTTLE"
```

Replace `install` with the action you need.

| Patch | Install | Remove |
| --- | --- | --- |
| EditorBridge | `install` | `uninstall` |
| EditorUIFixes | `ui-on` | `ui-off` |
| EditorPerformance | `perf-on` or `perf-taa-on` | `perf-off` |
| EditorURCFix | `urc-on` | `urc-off` |

</details>

## Credits

Created by **iFlone**. EditorURCFix adapts [griffi-gh's Wine ECN workaround](https://github.com/griffi-gh/wine-uefn/blob/master/stub-ecn.patch).

This independent project is unaffiliated with Epic Games. The imported bridge code has no assigned license.
