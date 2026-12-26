/* Windows side of the bridge. Everything lives in C:\editorbridge\ipc:
 *   <id>.request   written here, renamed to <id>.claimed by the helper
 *   <id>.alive     rewritten by the helper every second
 *   <id>.response  "OK" + one Unix path per line, or "CANCEL"
 * Returns the number of paths, 0 on cancel, -1 on failure. */
#define IPC L"C:\\editorbridge\\ipc\\"

typedef WCHAR *(CDECL *DosNameFn)(const char *);
typedef char *(CDECL *UnixNameFn)(const WCHAR *);

/* Write a single UTF-8 metadata line, stripping CR/LF delimiters. */
static void write_meta(FILE *f, const char *key, const char *value)
{
    fprintf(f, "%s=", key);
    if (value) for (const unsigned char *p = (const unsigned char *)value; *p; ++p)
        fputc((*p == 10 || *p == 13) ? ' ' : *p, f);
    fputc(10, f);
}


/* Cross-process timing: Unix epoch milliseconds, one line per event. */
static void perf_mark(const char *event)
{
    FILETIME ft;
    ULARGE_INTEGER t;
    GetSystemTimeAsFileTime(&ft);
    t.LowPart = ft.dwLowDateTime;
    t.HighPart = ft.dwHighDateTime;
    unsigned long long ms = (t.QuadPart - 116444736000000000ULL) / 10000ULL;
    FILE *f = fopen("C:\\editorbridge\\ipc\\perf.log", "ab");
    if (f) {
        fprintf(f, "%llu C pid=%lu %s\n", ms, GetCurrentProcessId(), event);
        fclose(f);
    }
}

static BOOL helper_ready(void)
{
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (!GetFileAttributesExW(IPC L"resident.ready", GetFileExInfoStandard, &a)) return FALSE;
    FILETIME now;
    ULARGE_INTEGER x, y;
    GetSystemTimeAsFileTime(&now);
    x.LowPart = now.dwLowDateTime; x.HighPart = now.dwHighDateTime;
    y.LowPart = a.ftLastWriteTime.dwLowDateTime; y.HighPart = a.ftLastWriteTime.dwHighDateTime;
    return x.QuadPart >= y.QuadPart && x.QuadPart - y.QuadPart < 30000000ULL;
}

static BOOL launch_helper(void)
{
    /* C:\editorbridge\helper.txt: Unix path of the helper (UTF-8, one line) */
    char line[PATH_CAP] = {0};
    WCHAR unix_path[PATH_CAP], cmd[PATH_CAP + 64];
    FILE *f = fopen("C:\\editorbridge\\helper.txt", "rb");
    if (!f) return FALSE;
    fgets(line, sizeof line, f);
    fclose(f);
    line[strcspn(line, "\r\n")] = 0;
    if (!MultiByteToWideChar(CP_UTF8, 0, line, -1, unix_path, PATH_CAP)) return FALSE;
    _snwprintf(cmd, PATH_CAP + 63,
               L"\"/usr/bin/open\" -n \"%ls\"", unix_path);
    cmd[PATH_CAP + 63] = 0;

    STARTUPINFOW si = { sizeof si };
    PROCESS_INFORMATION pi = {0};
    perf_mark("C before CreateProcessW open");
    if (!CreateProcessW(L"\\\\?\\unix\\usr\\bin\\open",
                        cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW,
                        NULL, NULL, &si, &pi)) {
        logf_("open failed: %lu", GetLastError());
        return FALSE;
    }
    perf_mark("C after CreateProcessW open");
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return TRUE;
}

static BOOL pump(void)
{
    MSG msg;
    MsgWaitForMultipleObjects(0, NULL, FALSE, 100, QS_ALLINPUT);
    // Keep checking the response and deadline even under continuous input.
    for (int i = 0; i < 64 && PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE); ++i) {
        if (msg.message == WM_QUIT) { PostQuitMessage((int)msg.wParam); return FALSE; }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return TRUE;
}

static int read_response(const WCHAR *file, DWORD options,
                         WCHAR (*out)[PATH_CAP], int max)
{
    DosNameFn to_dos = (DosNameFn)(void *)GetProcAddress(
        GetModuleHandleW(L"kernel32.dll"), "wine_get_dos_file_name");
    FILE *f = _wfopen(file, L"rb");
    if (!f) return -1;
    char line[PATH_CAP * 3];
    int n = -1;
    if (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "CANCEL", 6)) n = 0;
        else if (!strncmp(line, "OK", 2) && to_dos) {
            n = 0;
            while (n < max && fgets(line, sizeof line, f)) {
                line[strcspn(line, "\r\n")] = 0;
                if (!*line) continue;
                WCHAR *dos = to_dos(line);
                if (!dos) { n = -1; break; }
                if (wcslen(dos) < PATH_CAP) wcscpy(out[n++], dos);
                HeapFree(GetProcessHeap(), 0, dos);
                if (n && !(options & FOS_ALLOWMULTISELECT)) break;
            }
            if (n == 0) n = -1;
        }
    }
    fclose(f);
    return n;
}

static void write_wide_meta(FILE *f, const char *key, const WCHAR *value)
{
    if (!value || !*value) return;
    int n = WideCharToMultiByte(CP_UTF8, 0, value, -1, NULL, 0, NULL, NULL);
    if (n <= 0) return;
    char *utf8 = HeapAlloc(GetProcessHeap(), 0, n);
    if (utf8) {
        if (WideCharToMultiByte(CP_UTF8, 0, value, -1, utf8, n, NULL, NULL))
            write_meta(f, key, utf8);
        HeapFree(GetProcessHeap(), 0, utf8);
    }
}
static int run_picker(HWND owner, DWORD options, const WCHAR *title,
                      IShellItem *initial_folder, const COMDLG_FILTERSPEC *filters,
                      UINT filter_count, IFileOpenDialog *real, const WCHAR *ok_label,
                      WCHAR (*out)[PATH_CAP], int max)
{
    static LONG counter;
    WCHAR base[128], req[160], temporary[160], claimed[160], alive[160], resp[160];
    _snwprintf(base, 128, IPC L"%lu-%lu-%ld", GetCurrentProcessId(),
               GetTickCount(), InterlockedIncrement(&counter));
    _snwprintf(req, 160, L"%ls.request", base);
    _snwprintf(temporary, 160, L"%ls.request.tmp", base);
    _snwprintf(claimed, 160, L"%ls.claimed", base);
    _snwprintf(alive, 160, L"%ls.alive", base);
    _snwprintf(resp, 160, L"%ls.response", base);

    CreateDirectoryW(L"C:\\editorbridge\\ipc", NULL);
    FILE *f = _wfopen(temporary, L"wb");
    if (!f) return -1;
    fprintf(f, "folders=%d\nmulti=%d\n", !!(options & FOS_PICKFOLDERS),
            !!(options & FOS_ALLOWMULTISELECT));
    write_wide_meta(f, "title", title);
    write_wide_meta(f, "okLabel", ok_label);
    UINT index = 1;
    if (real) IFileOpenDialog_GetFileTypeIndex(real, &index);
    fprintf(f, "filterCount=%u\nfilterIndex=%u\n", filter_count, index);
    for (UINT i = 0; i < filter_count && filters; ++i) {
        char key[64];
        snprintf(key, sizeof(key), "filterName%u", i + 1);
        write_wide_meta(f, key, filters[i].pszName);
        snprintf(key, sizeof(key), "filterSpec%u", i + 1);
        write_wide_meta(f, key, filters[i].pszSpec);
    }
    if (initial_folder) {
        PWSTR windows_path = NULL;
        if (SUCCEEDED(IShellItem_GetDisplayName(initial_folder, SIGDN_FILESYSPATH,
                                                  &windows_path)) && windows_path) {
            UnixNameFn to_unix = (UnixNameFn)(void *)GetProcAddress(
                GetModuleHandleW(L"kernel32.dll"), "wine_get_unix_file_name");
            if (to_unix) {
                char *unix_path = to_unix(windows_path);
                if (unix_path) {
                    write_meta(f, "initialDir", unix_path);
                    HeapFree(GetProcessHeap(), 0, unix_path);
                }
            }
            CoTaskMemFree(windows_path);
        }
    }
    /* A directory event may arrive while the initial folder is resolving. */
    BOOL failed = ferror(f);
    if (fclose(f) != 0 || failed || !MoveFileW(temporary, req)) {
        DeleteFileW(temporary);
        return -1;
    }
    perf_mark("C request ready");

    int n = -1;
    BOOL reenable = FALSE;
    if (helper_ready() || launch_helper()) {
        if (owner && IsWindowEnabled(owner)) {
            EnableWindow(owner, FALSE);
            reenable = TRUE;
        }
        DWORD seen = GetTickCount();
        FILETIME last = {0};
        for (;;) {
            if (GetFileAttributesW(resp) != INVALID_FILE_ATTRIBUTES) {
                perf_mark("C response detected");
                n = read_response(resp, options, out, max);
                break;
            }
            WIN32_FILE_ATTRIBUTE_DATA a;
            if (GetFileAttributesExW(alive, GetFileExInfoStandard, &a) &&
                CompareFileTime(&a.ftLastWriteTime, &last)) {
                last = a.ftLastWriteTime;
                seen = GetTickCount();
            }
            if (GetTickCount() - seen > 15000) {
                logf_("helper not responding");
                break;
            }
            if (!pump()) {
                n = 0;
                break;
            }
        }
        if (reenable) { EnableWindow(owner, TRUE); SetForegroundWindow(owner); }
    }
    DeleteFileW(req); DeleteFileW(claimed); DeleteFileW(alive); DeleteFileW(resp);
    return n;
}
