// CrossOver can expose the empty DXMT surface while the splash is still
// visible. Only the first ownerless editor frame may use this transition.
static const volatile ULONGLONG *startupFrames;
static HWND startupWindow;
static UINT_PTR startupTimer;
static DWORD startupTime;
static BYTE startupAlpha;

static BOOL ownsStartupAlpha(void) {
    DWORD flags;
    BYTE alpha;
    return GetLayeredWindowAttributes(startupWindow, NULL, &alpha, &flags) &&
           flags == LWA_ALPHA && alpha == startupAlpha;
}

static void finishStartupWindow(BOOL restore) {
    if (!startupWindow) return;
    HWND hwnd = startupWindow;
    KillTimer(NULL, startupTimer);
    startupTimer = 0;
    startupWindow = NULL;
    startupFrames = NULL;
    if (restore) {
        SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
        LONG ex = GetWindowLongW(hwnd, GWL_EXSTYLE);
        if (ex & WS_EX_LAYERED) SetWindowLongW(hwnd, GWL_EXSTYLE, ex & ~WS_EX_LAYERED);
    }
}

static void CALLBACK startupTick(HWND hwnd, UINT msg, UINT_PTR id, DWORD time) {
    (void)hwnd; (void)msg; (void)time;
    if (id != startupTimer || !startupWindow || adjusting) return;
    DWORD error = GetLastError(), now = GetTickCount();
    adjusting = TRUE;
    if (!ownsStartupAlpha()) {
        finishStartupWindow(FALSE);
    } else if (startupFrames) {
        // Slate can stall between ticks. Never wait synchronously for it.
        if (*startupFrames) {
            startupFrames = NULL;
            startupTime = now;
        } else if (now - startupTime >= 30000) finishStartupWindow(TRUE);
    } else {
        const DWORD duration = 200;
        DWORD elapsed = now - startupTime;
        if (elapsed >= duration) finishStartupWindow(TRUE);
        else {
            DWORD left = duration - elapsed;
            BYTE alpha = (BYTE)(255 - 255 * left * left / (duration * duration));
            if (SetLayeredWindowAttributes(startupWindow, 0, alpha, LWA_ALPHA))
                startupAlpha = alpha;
            else finishStartupWindow(TRUE);
        }
    }
    adjusting = FALSE;
    SetLastError(error);
}

static void prepareStartupWindow(HWND hwnd) {
    WCHAR name[64];
    DWORD style = GetWindowLongW(hwnd, GWL_STYLE);
    const DWORD frame = WS_CAPTION | WS_THICKFRAME;
    LONG ex = GetWindowLongW(hwnd, GWL_EXSTYLE);
    if ((style & frame) != frame || (style & (WS_VISIBLE | WS_CHILD | WS_MINIMIZE)) ||
        !(ex & WS_EX_APPWINDOW) || (ex & (WS_EX_LAYERED | WS_EX_TOOLWINDOW |
        WS_EX_NOACTIVATE | WS_EX_TRANSPARENT)) || GetWindow(hwnd, GW_OWNER) ||
        !GetClassNameW(hwnd, name, ARRAYSIZE(name)) || wcscmp(name, L"UnrealWindow")) return;
    if (*startupFrames || !(startupTimer = SetTimer(NULL, 0, 16, startupTick))) {
        startupFrames = NULL;
        return;
    }
    startupWindow = hwnd;
    startupTime = GetTickCount();
    startupAlpha = 0;
    adjusting = TRUE;
    SetWindowLongW(hwnd, GWL_EXSTYLE, ex | WS_EX_LAYERED);
    if (!(GetWindowLongW(hwnd, GWL_EXSTYLE) & WS_EX_LAYERED)) finishStartupWindow(FALSE);
    else if (!SetLayeredWindowAttributes(hwnd, 0, 0, LWA_ALPHA)) finishStartupWindow(TRUE);
    adjusting = FALSE;
}
