// Activated by EditorLoader on the UEFN taskbar COM thread.
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <commctrl.h>
#include <wchar.h>

static HHOOK hook;
static DWORD thread;
static BOOL adjusting;
static ULONG changes, failures;
#include "EditorUIFixesHome.h"
#include "EditorUIFixesDialogs.h"
#include "EditorUIFixesStartup.h"

static Import splashImport;

// UEFN reserves 180 px at the right of the splash for the copyright.
// TextOutW draws the outline at +/-1 px around the same anchor. Apply
// one translation to all nine passes so the outline stays intact.
static BOOL WINAPI splashText(HDC dc, int x, int y, LPCWSTR text, int length) {
    DWORD error = GetLastError();
    if (text && length >= 12 && length <= 256 && x > 0 && y > 0 &&
        wmemchr(text, L'©', length)) {
        HWND hwnd = WindowFromDC(dc);
        WCHAR name[40];
        RECT area;
        SIZE extent;
        if (hwnd && GetClassNameW(hwnd, name, ARRAYSIZE(name)) &&
            !wcscmp(name, L"SplashScreenClass") && GetClientRect(hwnd, &area) &&
            y >= area.bottom - 20 && y < area.bottom &&
            x >= area.right - 181 && x <= area.right - 179 &&
            GetTextAlign(dc) == TA_LEFT &&
            GetTextExtentPoint32W(dc, text, length, &extent) && extent.cx > 170 &&
            extent.cx < area.right / 2)
            x -= extent.cx - 170;
    }
    SetLastError(error);
    return TextOutW(dc, x, y, text, length);
}

static void installSplash(HMODULE engine) {
    BYTE *base = (BYTE *)engine;
    const IMAGE_NT_HEADERS *nt = (const void *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    DWORD size = nt->OptionalHeader.SizeOfImage;
    IMAGE_DATA_DIRECTORY d = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!d.VirtualAddress || d.VirtualAddress >= size || d.Size > size - d.VirtualAddress) return;
    const IMAGE_IMPORT_DESCRIPTOR *desc = (const void *)(base + d.VirtualAddress);
    for (size_t i = 0; i < d.Size / sizeof(*desc) && desc[i].Name; ++i) {
        DWORD rva = desc[i].FirstThunk;
        if (!rva || rva >= size) continue;
        void **table = (void *)(base + rva);
        for (size_t j = 0; j < (size - rva) / sizeof(*table) && table[j]; ++j) {
            if (table[j] != (void *)TextOutW) continue;
            splashImport = (Import){table + j, (void *)TextOutW, (void *)splashText};
            if (!swapImport(&splashImport, TRUE)) return;
            // The early splash can already be visible when the taskbar
            // initializes. Request a paint now instead of waiting for the
            // next progress update. Its window belongs to another thread.
            HWND hwnd = NULL;
            while ((hwnd = FindWindowExW(NULL, hwnd, L"SplashScreenClass", NULL))) {
                DWORD pid = 0;
                RECT line;
                if (GetWindowThreadProcessId(hwnd, &pid) && pid == GetCurrentProcessId() &&
                    GetClientRect(hwnd, &line)) {
                    line.top = max(0, line.bottom - 20);
                    InvalidateRect(hwnd, &line, FALSE);
                    break;
                }
            }
            return;
        }
    }
}

// UEFN's editor build passes a case-preserving FName by value (12 bytes).
// Use the engine's config entry point after ini loading, before CEF starts.
// The setting lasts for this process only. Leave the editor RHI unchanged.
typedef struct { DWORD comparison, display, number; } EditorName;
typedef void (__cdecl *SetEntry)(LPCWSTR, LPCWSTR, LPCWSTR, DWORD, BOOLEAN, BOOLEAN, EditorName);
typedef LPCWSTR (__cdecl *SetByName)(DWORD);

static void configureStartup(void) {
    HMODULE engine = GetModuleHandleW(L"UnrealEditorFortnite-Engine-Win64-Shipping.dll");
    if (!engine) return;
    startupFrames = (const volatile ULONGLONG *)(void *)GetProcAddress(engine,
        "?GFrameCounterRenderThread@@3_KA");
    installSplash(engine);
    if (GetModuleHandleW(L"libcef.dll")) return;
    SetEntry apply = (SetEntry)(void *)GetProcAddress(engine,
        "?OnSetCVarFromIniEntry@ConfigUtilities@UE@@YAXPEB_W00I_N1VFName@@@Z");
    SetByName source = (SetByName)(void *)GetProcAddress(engine,
        "?GetConsoleVariableSetByName@@YAPEB_WW4EConsoleVariableFlags@@@Z");
    const DWORD priority = 0x0a000000;
    if (!apply || !source) return;
    LPCWSTR name = source(priority);
    if (!name || wcscmp(name, L"ConsoleVariablesIni")) return;
    apply(L"EditorUIFixes", L"r.CEFGPUAcceleration", L"0", priority,
          FALSE, FALSE, (EditorName){0});
    installHome(engine);
}

static BOOL tooltip(HWND hwnd) {
    WCHAR name[64];
    DWORD ex = GetWindowLongW(hwnd, GWL_EXSTYLE);
    const DWORD required = WS_EX_TOOLWINDOW | WS_EX_LAYERED | WS_EX_TOPMOST;
    DWORD style = GetWindowLongW(hwnd, GWL_STYLE);
    return (ex & required) == required && (style & WS_POPUP) &&
           !(style & (WS_CHILD | WS_CAPTION | WS_THICKFRAME)) &&
           GetClassNameW(hwnd, name, ARRAYSIZE(name)) && !wcscmp(name, L"UnrealWindow");
}

// Slate shows the reused layered popup at alpha zero, requests a capacity
// resize, then assigns its visible region in the same dispatch. Defer only
// that capacity request. Fall back to the requested size on the next timer
// tick if the expected region update never arrives.
static HWND pending;
static SIZE capacity;
static UINT_PTR timer;

static void clearPending(void) {
    if (timer) KillTimer(NULL, timer);
    timer = 0;
    pending = NULL;
}

static void CALLBACK fallback(HWND h, UINT msg, UINT_PTR id, DWORD time) {
    (void)h; (void)msg; (void)time;
    if (timer != id || !pending) return;
    HWND hwnd = pending;
    clearPending();
    adjusting = TRUE;
    SetWindowPos(hwnd, NULL, 0, 0, capacity.cx, capacity.cy,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    adjusting = FALSE;
}

static LRESULT CALLBACK resizeProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l,
                                   UINT_PTR id, DWORD_PTR data) {
    (void)data;
    if (msg == WM_NCDESTROY || (msg == WM_SHOWWINDOW && !w)) {
        if (pending == hwnd) clearPending();
        RemoveWindowSubclass(hwnd, resizeProc, id);
    } else if (hook && !adjusting && msg == WM_WINDOWPOSCHANGING && l) {
        WINDOWPOS *p = (WINDOWPOS *)l;
        BYTE alpha;
        DWORD flags;
        if (!pending && p->flags == (SWP_NOACTIVATE | SWP_NOZORDER) &&
            p->cx > 0 && p->cy > 0 && tooltip(hwnd) &&
            GetLayeredWindowAttributes(hwnd, NULL, &alpha, &flags) &&
            (flags & LWA_ALPHA) && !alpha && (timer = SetTimer(NULL,0,20,fallback))) {
            pending = hwnd;
            capacity = (SIZE){p->cx,p->cy};
            p->flags |= SWP_NOSIZE;
        }
    }
    return DefSubclassProc(hwnd,msg,w,l);
}

static void fit(HWND hwnd) {
    RECT region, client;
    HRGN shape = CreateRectRgn(0, 0, 0, 0);
    if (!shape) return;
    BOOL simple = GetWindowRgn(hwnd, shape) == SIMPLEREGION &&
                  GetRgnBox(shape, &region) == SIMPLEREGION;
    DeleteObject(shape);
    if (!simple || region.left || region.top || region.right <= 0 || region.bottom <= 0 ||
        !GetClientRect(hwnd, &client)) return;
    LONG width = pending == hwnd ? capacity.cx : client.right;
    LONG height = pending == hwnd ? capacity.cy : client.bottom;
    if (region.right > width || region.bottom > height) return;
    if (pending == hwnd) clearPending();
    if (EqualRect(&region, &client)) return;

    adjusting = TRUE;
    if (SetWindowPos(hwnd, NULL, 0, 0, region.right, region.bottom,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER))
        ++changes;
    else ++failures;
    adjusting = FALSE;
}

static BOOL menu(HWND hwnd) {
    WCHAR name[64];
    DWORD style = GetWindowLongW(hwnd, GWL_STYLE);
    return GetWindowThreadProcessId(hwnd, NULL) == thread &&
           (style & WS_POPUP) && !(style & (WS_CHILD | WS_CAPTION | WS_THICKFRAME)) &&
           GetWindowLongW(hwnd, GWL_EXSTYLE) == WS_EX_TOOLWINDOW &&
           GetClassNameW(hwnd, name, ARRAYSIZE(name)) && !wcscmp(name, L"UnrealWindow");
}

// Wine can activate the main editor during the destruction of an active
// submenu. Slate then dismisses the entire stack. Hand activation back
// before the hide commits, only while the pointer is over its menu owner.
static void returnToMenu(HWND hwnd) {
    if (GetActiveWindow() != hwnd || GetForegroundWindow() != hwnd || !menu(hwnd)) return;
    POINT cursor;
    if (!GetCursorPos(&cursor)) return;
    HWND target = WindowFromPoint(cursor);
    for (HWND parent = GetWindow(hwnd, GW_OWNER); parent && menu(parent);
         parent = GetWindow(parent, GW_OWNER)) {
        if (parent == target) {
            if (IsWindowVisible(parent) && IsWindowEnabled(parent))
                SetActiveWindow(parent);
            return;
        }
    }
}

// A window can acquire its final extended styles after HCBT_CREATEWND.
// Wait for the region change to complete. Ignore ordinary animation moves.
static LRESULT CALLBACK afterMessage(int code, WPARAM w, LPARAM l) {
    if (code == HC_ACTION && !adjusting && hook) {
        const CWPRETSTRUCT *m = (const CWPRETSTRUCT *)l;
        if (m->message != WM_WINDOWPOSCHANGING && m->message != WM_SHOWWINDOW && m->message != WM_WINDOWPOSCHANGED &&
            !(startupWindow && m->message == WM_NCDESTROY))
            return CallNextHookEx(hook, code, w, l);
        DWORD error = GetLastError();
        if (startupWindow && m->hwnd == startupWindow && m->message == WM_NCDESTROY)
            finishStartupWindow(FALSE);
        if (m->message == WM_WINDOWPOSCHANGING && m->lParam &&
            (((const WINDOWPOS *)m->lParam)->flags & SWP_HIDEWINDOW)) {
            if (startupWindow && m->hwnd == startupWindow) finishStartupWindow(ownsStartupAlpha());
            returnToMenu(m->hwnd);
        }
        if (m->message == WM_SHOWWINDOW && m->wParam) {
            if (startupFrames && !startupWindow) prepareStartupWindow(m->hwnd);
            if (tooltip(m->hwnd))
                SetWindowSubclass(m->hwnd, resizeProc, (UINT_PTR)resizeProc, 0);
            else
                watchDialog(m->hwnd);
        }
        if (m->message == WM_WINDOWPOSCHANGED && m->lParam &&
            (((const WINDOWPOS *)m->lParam)->flags & SWP_FRAMECHANGED) &&
            tooltip(m->hwnd)) {
            fit(m->hwnd);
        }
        SetLastError(error);
    }
    return CallNextHookEx(hook, code, w, l);
}

__declspec(dllexport) BOOL WINAPI EditorUIFixesEnable(BOOL enable) {
    WCHAR exe[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, exe, MAX_PATH);
    if (!len || len >= MAX_PATH || !wcsrchr(exe, L'\\') ||
        _wcsicmp(wcsrchr(exe, L'\\')+1, L"UnrealEditorFortnite-Win64-Shipping.exe") ||
        !GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version")) return FALSE;
    DWORD current = GetCurrentThreadId();
    if (thread && current != thread) return FALSE;
    if (enable && !hook) {
        HMODULE self;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_PIN, (LPCWSTR)afterMessage, &self)) return FALSE;
        hook = SetWindowsHookExW(WH_CALLWNDPROCRET, afterMessage, NULL, current);
        if (!hook) return FALSE;
        thread = current;
        configureStartup();
    } else if (!enable && hook) {
        if (!UnhookWindowsHookEx(hook)) return FALSE;
        hook = NULL;
        if (startupWindow) finishStartupWindow(ownsStartupAlpha());
        startupFrames = NULL;
        swapImport(&splashImport, FALSE);
    }
    return TRUE;
}

__declspec(dllexport) ULONG WINAPI EditorUIFixesCount(BOOL errors) {
    return errors ? failures : changes;
}
