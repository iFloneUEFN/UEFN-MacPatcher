// Slate's Project Browser can request a minimum height larger than the
// monitor work area. Keep the editor frame and non-resizable popups alone.
static UINT fitMessage;

static BOOL editorDialog(HWND hwnd) {
    HWND owner = GetWindow(hwnd, GW_OWNER);
    WCHAR name[64];
    DWORD style = GetWindowLongW(hwnd, GWL_STYLE);
    const DWORD frame = WS_CAPTION | WS_THICKFRAME;
    return owner && (style & frame) == frame && !(style & WS_CHILD) &&
           !(GetWindowLongW(hwnd, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW | WS_EX_LAYERED)) &&
           GetWindowThreadProcessId(owner, NULL) == GetCurrentThreadId() &&
           GetClassNameW(hwnd, name, ARRAYSIZE(name)) && !wcscmp(name, L"UnrealWindow") &&
           GetClassNameW(owner, name, ARRAYSIZE(name)) && !wcscmp(name, L"UnrealWindow");
}

static BOOL dialogWorkArea(HWND hwnd, RECT *work) {
    MONITORINFO info = {.cbSize = sizeof(info)};
    if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &info) ||
        IsRectEmpty(&info.rcWork)) return FALSE;
    *work = info.rcWork;
    return TRUE;
}

static void fitDialog(HWND hwnd) {
    RECT r, work;
    if (!IsWindowVisible(hwnd) || IsZoomed(hwnd) || IsIconic(hwnd) ||
        !editorDialog(hwnd) || !GetWindowRect(hwnd, &r) || IsRectEmpty(&r) ||
        !dialogWorkArea(hwnd, &work)) return;
    LONG width = min(r.right - r.left, work.right - work.left);
    LONG height = min(r.bottom - r.top, work.bottom - work.top);
    LONG x = max(work.left, min(r.left, work.right - width));
    LONG y = max(work.top, min(r.top, work.bottom - height));
    if (r.left == x && r.top == y && r.right == x + width && r.bottom == y + height) return;
    SetWindowPos(hwnd, NULL, x, y, width, height,
                 SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOOWNERZORDER);
}

static LRESULT CALLBACK dialogProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l,
                                   UINT_PTR id, DWORD_PTR data) {
    (void)data;
    if (!hook || msg == WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, dialogProc, id);
    } else if (msg == fitMessage) {
        fitDialog(hwnd);
        return 0;
    } else if (msg == WM_GETMINMAXINFO && l) {
        // Slate writes the minimum in its own handler. Lower only the axes
        // that cannot fit. Wine also uses these values for native dragging.
        LRESULT result = DefSubclassProc(hwnd, msg, w, l);
        RECT work;
        if (dialogWorkArea(hwnd, &work)) {
            POINT *p = &((MINMAXINFO *)l)->ptMinTrackSize;
            p->x = min(p->x, work.right - work.left);
            p->y = min(p->y, work.bottom - work.top);
        }
        return result;
    } else if (msg == WM_DISPLAYCHANGE || msg == WM_DPICHANGED ||
               msg == WM_SETTINGCHANGE || msg == WM_EXITSIZEMOVE) {
        PostMessageW(hwnd, fitMessage, 0, 0);
    }
    return DefSubclassProc(hwnd, msg, w, l);
}

static void watchDialog(HWND hwnd) {
    if (!editorDialog(hwnd)) return;
    if (!fitMessage) fitMessage = RegisterWindowMessageW(L"EditorUIFixes.FitDialog");
    // Let Slate finish applying its saved geometry before measuring the HWND.
    if (fitMessage && SetWindowSubclass(hwnd, dialogProc, (UINT_PTR)dialogProc, 0))
        PostMessageW(hwnd, fitMessage, 0, 0);
}
