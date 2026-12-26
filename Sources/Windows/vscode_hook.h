#ifndef UEFN_VSCODE_H
#define UEFN_VSCODE_H

#include <winreg.h>
static BOOL vscode_diagnostics_active = FALSE;
static BOOL vscode_active = FALSE;
#define CODE_SHIM L"C:\\editorbridge\\Code.exe"

static BOOL vscode_enabled(void) {
    return GetFileAttributesW(L"C:\\editorbridge\\vscode-enable") != INVALID_FILE_ATTRIBUTES &&
           GetFileAttributesW(CODE_SHIM) != INVALID_FILE_ATTRIBUTES;
}

// UEFN calls ShellExecute with bare "code" even after detecting an installation.
static BOOL vscode_route(LPCWSTR verb, LPCWSTR file, LPCWSTR params) {
    if (!vscode_active || !file || (verb && *verb && _wcsicmp(verb,L"open"))) return FALSE;
    const WCHAR *base = wcsrchr(file, L'\\');
    base = base ? base+1 : file;
    if ((_wcsicmp(base,L"code") && _wcsicmp(base,L"code.exe")) ||
        !params || (!wcsstr(params,L".code-workspace") && !wcsstr(params,L".verse"))) return FALSE;
    if (!helper_ready()) launch_helper();
    logf_("VSCode: routing UEFN launch to Code shim");
    return TRUE;
}

static BOOL vscode_diag_enabled(void) {
    return GetFileAttributesW(L"C:\\editorbridge\\vscode-diagnostics-enable")
        != INVALID_FILE_ATTRIBUTES;
}

static BOOL vscode_relevant(LPCWSTR text) {
    if (!text) return FALSE;
    return wcsstr(text, L"Code") || wcsstr(text, L"code") ||
           wcsstr(text, L"VSCode") || wcsstr(text, L"vscode") ||
           wcsstr(text, L"Visual Studio");
}

static BOOL (WINAPI *vscode_orig_createprocess)(
    LPCWSTR, LPWSTR, LPSECURITY_ATTRIBUTES, LPSECURITY_ATTRIBUTES,
    BOOL, DWORD, LPVOID, LPCWSTR, LPSTARTUPINFOW, LPPROCESS_INFORMATION);

static BOOL WINAPI vscode_createprocess(
    LPCWSTR app, LPWSTR cmd, LPSECURITY_ATTRIBUTES pa,
    LPSECURITY_ATTRIBUTES ta, BOOL inherit, DWORD flags,
    LPVOID env, LPCWSTR cwd, LPSTARTUPINFOW si,
    LPPROCESS_INFORMATION pi)
{
    if (vscode_diagnostics_active &&
        (vscode_relevant(app) || vscode_relevant(cmd))) {
        logf_("VSCode: CreateProcessW app=%ls cmd=%ls",
              app ? app : L"(null)", cmd ? cmd : L"(null)");
    }

    return vscode_orig_createprocess(
        app, cmd, pa, ta, inherit, flags, env, cwd, si, pi);
}

static DWORD (WINAPI *vscode_orig_getattributes)(LPCWSTR);

static DWORD WINAPI vscode_getattributes(LPCWSTR path)
{
    DWORD result = vscode_orig_getattributes(path);

    if (vscode_diagnostics_active && vscode_relevant(path)) {
        logf_("VSCode: GetFileAttributesW path=%ls result=0x%08lX",
              path, (unsigned long)result);
    }

    return result;
}

static LSTATUS (WINAPI *vscode_orig_regopen)(
    HKEY, LPCWSTR, DWORD, REGSAM, PHKEY);

static LSTATUS WINAPI vscode_regopen(
    HKEY key, LPCWSTR subkey, DWORD options,
    REGSAM access, PHKEY result)
{
    if (vscode_active && subkey &&
        !_wcsicmp(subkey, L"SOFTWARE\\Classes\\Applications\\Code.exe\\shell\\open\\command\\")) {
        return vscode_orig_regopen(HKEY_CURRENT_USER, L"Software\\EditorBridge\\VerseCommand",
                                   options, access, result);
    }
    LSTATUS status = vscode_orig_regopen(
        key, subkey, options, access, result);

    if (vscode_diagnostics_active && vscode_relevant(subkey)) {
        logf_("VSCode: RegOpenKeyExW key=%ls status=%ld",
              subkey, (long)status);
    }

    return status;
}

#endif
