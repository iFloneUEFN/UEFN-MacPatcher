// EditorLoader invokes this once on the UEFN taskbar thread, outside DllMain.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>

// UEFN Win64 editor ABI with case-preserving FName.
typedef struct { DWORD comparison, display, number; } EditorName;
typedef void (__cdecl *SetEntry)(LPCWSTR, LPCWSTR, LPCWSTR, DWORD, BOOLEAN, BOOLEAN, EditorName);
typedef LPCWSTR (__cdecl *SetByName)(DWORD);

__declspec(dllexport) BOOL WINAPI EditorPerformanceStart(void) {
    WCHAR backend[32];
    DWORD length = GetEnvironmentVariableW(L"CX_GRAPHICS_BACKEND", backend, ARRAYSIZE(backend));
    if (!length || length >= ARRAYSIZE(backend) || _wcsicmp(backend, L"dxmt")) return FALSE;

    HMODULE engine = GetModuleHandleW(L"UnrealEditorFortnite-Engine-Win64-Shipping.dll");
    if (!engine || !GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version")) return FALSE;
    SetEntry apply = (SetEntry)(void *)GetProcAddress(engine,
        "?OnSetCVarFromIniEntry@ConfigUtilities@UE@@YAXPEB_W00I_N1VFName@@@Z");
    SetByName source = (SetByName)(void *)GetProcAddress(engine,
        "?GetConsoleVariableSetByName@@YAPEB_WW4EConsoleVariableFlags@@@Z");
    if (!apply || !source) return FALSE;
    const DWORD priority = 0x0a000000;
    LPCWSTR name = source(priority);
    if (!name || wcscmp(name, L"ConsoleVariablesIni")) return FALSE;

    // Keep game and render work in step. No frame cap, resolution changes,
    // persistent engine settings or per-frame callback.
    apply(L"EditorPerformance", L"r.OneFrameThreadLag", L"0", priority,
          FALSE, FALSE, (EditorName){0});
    // Allow reclamation of unused render targets above 256 MB. This is
    // a retention floor, not a cap on live targets or streaming textures.
    apply(L"EditorPerformance", L"r.RenderTargetPoolMin", L"256", priority,
          FALSE, FALSE, (EditorName){0});

    // Explicit per-bottle choice. Let UEFN select its usual AA otherwise.
    DWORD flags = GetFileAttributesW(L"C:\\EditorUIFixes\\EditorPerformance.taa");
    if (flags != INVALID_FILE_ATTRIBUTES && !(flags & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))
        apply(L"EditorPerformance", L"r.AntiAliasingMethod", L"2", priority,
              FALSE, FALSE, (EditorName){0});
    return TRUE;
}
