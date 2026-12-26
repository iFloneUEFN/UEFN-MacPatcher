/* EditorBridge.c: COM shim + native macOS bridge. */
#define COBJMACROS
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define MAX_SEL 256
#define MAX_FILTERS 128
#define PATH_CAP 1024

static const GUID TASKBAR_CLSID = {0x56fdf344, 0xfd6d, 0x11d0,
    {0x95, 0x8a, 0x00, 0x60, 0x97, 0xc9, 0xa0, 0x90}};

static const GUID TEST_CLSID = {0x8c52b760, 0x6a19, 0x4c0d,
    {0x92, 0x31, 0x45, 0x70, 0x12, 0x34, 0x56, 0x78}};

static void logf_(const char *fmt, ...)
{
    FILE *f = fopen("C:\\editorbridge\\log.txt", "a");
    if (!f) return;
    va_list ap; va_start(ap, fmt); vfprintf(f, fmt, ap); va_end(ap);
    fputc('\n', f); fclose(f);
}

static BOOL is_target(void)
{
    WCHAR p[PATH_CAP] = {0};
    GetModuleFileNameW(NULL, p, PATH_CAP - 1);
    const WCHAR *n = wcsrchr(p, L'\\');
    n = n ? n + 1 : p;
    return !_wcsicmp(n, L"UnrealEditorFortnite-Win64-Shipping.exe")
        || !_wcsicmp(n, L"wrapper_test.exe");
}

static BOOL log_only(void)
{
    return GetFileAttributesW(L"C:\\editorbridge\\logonly") != INVALID_FILE_ATTRIBUTES;
}

#include "picker_bridge.h"
#include "vscode_hook.h"
#include "finder_hook.h"

/* A heartbeat owned by the UEFN process. When UEFN exits, this thread stops.
 * The native helper observes the timestamp and shuts down after it goes stale.
 * Do not start it for the wrapper test or other applications. */
static volatile LONG session_heartbeat_started;
static DWORD WINAPI session_heartbeat_worker(LPVOID unused)
{
    (void)unused;
    const WCHAR *path = L"C:\\editorbridge\\ipc\\uefn-session.alive";
    for (;;) {
        HANDLE file = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                  NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (file != INVALID_HANDLE_VALUE) {
            char data[80];
            int n = snprintf(data, sizeof data, "pid=%lu tick=%lu\n",
                             (unsigned long)GetCurrentProcessId(),
                             (unsigned long)GetTickCount());
            DWORD written = 0;
            if (n > 0) WriteFile(file, data, (DWORD)n, &written, NULL);
            CloseHandle(file);
        }
        Sleep(2000);
    }
}
static void session_heartbeat_start(void)
{
    if (!is_target()) return;
    WCHAR path[PATH_CAP] = {0};
    GetModuleFileNameW(NULL, path, PATH_CAP - 1);
    const WCHAR *name = wcsrchr(path, L'\\');
    if (!name || _wcsicmp(name + 1, L"UnrealEditorFortnite-Win64-Shipping.exe")) return;
    if (InterlockedCompareExchange(&session_heartbeat_started, 1, 0)) return;
    HANDLE thread = CreateThread(NULL, 0, session_heartbeat_worker, NULL, 0, NULL);
    if (thread) {
        CloseHandle(thread);
        logf_("SessionHeartbeat: started pid=%lu", (unsigned long)GetCurrentProcessId());
    } else {
        InterlockedExchange(&session_heartbeat_started, 0);
        logf_("SessionHeartbeat: thread failed error=%lu", (unsigned long)GetLastError());
    }
}

/* ---- Dialog wrapper ---- */
typedef struct {
    IFileOpenDialog iface;
    LONG refs;
    IFileOpenDialog *real;
    IShellItemArray *results;
    IShellItem *folder;
    IShellItem *default_folder;
    WCHAR title[PATH_CAP];
    COMDLG_FILTERSPEC *filters;
    UINT filter_count;
    WCHAR ok_label[PATH_CAP];
} Dialog;

static Dialog *impl(IFileOpenDialog *p) { return (Dialog *)p; }
#define REAL (impl(This)->real)

static HRESULT WINAPI D_QueryInterface(IFileOpenDialog *This, REFIID iid, void **out)
{
    if (!out) return E_POINTER;
    if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IModalWindow) ||
        IsEqualIID(iid, &IID_IFileDialog) || IsEqualIID(iid, &IID_IFileOpenDialog)) {
        *out = This;
        IFileOpenDialog_AddRef(This);
        return S_OK;
    }
    /* Forwarding these would let the caller bypass our Show(). */
    logf_("QI refused: {%08lX-%04X-...}", (unsigned long)iid->Data1, iid->Data2);
    *out = NULL;
    return E_NOINTERFACE;
}
static ULONG WINAPI D_AddRef(IFileOpenDialog *This)
{
    return InterlockedIncrement(&impl(This)->refs);
}
static ULONG WINAPI D_Release(IFileOpenDialog *This)
{
    Dialog *d = impl(This);
    ULONG n = InterlockedDecrement(&d->refs);
    if (!n) {
        if (d->filters) {
            for (UINT i = 0; i < d->filter_count; ++i) {
                HeapFree(GetProcessHeap(), 0, (void *)d->filters[i].pszName);
                HeapFree(GetProcessHeap(), 0, (void *)d->filters[i].pszSpec);
            }
            HeapFree(GetProcessHeap(), 0, d->filters);
        }
        if (d->results) IShellItemArray_Release(d->results);
        if (d->folder) IShellItem_Release(d->folder);
        if (d->default_folder) IShellItem_Release(d->default_folder);
        IFileOpenDialog_Release(d->real);
        HeapFree(GetProcessHeap(), 0, d);
    }
    return n;
}

static HRESULT build_array(WCHAR (*paths)[PATH_CAP], int n, IShellItemArray **out)
{
    PIDLIST_ABSOLUTE ids[MAX_SEL] = {0};
    HRESULT hr = S_OK;
    int i;
    for (i = 0; i < n && SUCCEEDED(hr); i++) {
        hr = SHParseDisplayName(paths[i], NULL, &ids[i], 0, NULL);
        if (FAILED(hr)) logf_("bad path %ls: 0x%08lX", paths[i], (unsigned long)hr);
    }
    if (SUCCEEDED(hr))
        hr = SHCreateShellItemArrayFromIDLists(n, (PCIDLIST_ABSOLUTE_ARRAY)ids, out);
    for (i = 0; i < n; i++) CoTaskMemFree(ids[i]);
    return hr;
}

static HRESULT WINAPI D_Show(IFileOpenDialog *This, HWND owner)
{
    Dialog *d = impl(This);
    perf_mark("C Show entered");
    DWORD opts = 0;
    IFileOpenDialog_GetOptions(d->real, &opts);

    /* Diagnostic: inspect Wine's current dialog folder. */
    IShellItem *diagnostic_folder = NULL;
    HRESULT folder_hr = IFileOpenDialog_GetFolder(
        d->real, &diagnostic_folder);

    logf_("GetFolder diagnostic: hr=0x%08lX",
          (unsigned long)folder_hr);

    if (SUCCEEDED(folder_hr) && diagnostic_folder) {
        PWSTR folder_path = NULL;
        HRESULT path_hr = IShellItem_GetDisplayName(
            diagnostic_folder, SIGDN_FILESYSPATH, &folder_path);

        if (SUCCEEDED(path_hr) && folder_path) {
            logf_("GetFolder path: %ls", folder_path);
            CoTaskMemFree(folder_path);
        } else {
            logf_("GetFolder filesystem path unavailable: 0x%08lX",
                  (unsigned long)path_hr);
        }

        IShellItem_Release(diagnostic_folder);
    }
    if (d->results) { IShellItemArray_Release(d->results); d->results = NULL; }

    WCHAR (*paths)[PATH_CAP] = HeapAlloc(GetProcessHeap(), 0, MAX_SEL * sizeof *paths);
    if (!paths) return E_OUTOFMEMORY;
    IShellItem *queried_folder = NULL;
    IShellItem *initial = d->folder ? d->folder : d->default_folder;
    if (!initial) {
        HRESULT folder_hr = IFileOpenDialog_GetFolder(d->real, &queried_folder);
        if (SUCCEEDED(folder_hr) && queried_folder) {
            initial = queried_folder;
            logf_("Native picker: using GetFolder fallback");
        } else {
            logf_("Native picker: GetFolder fallback unavailable: 0x%08lX",
                  (unsigned long)folder_hr);
            if (queried_folder) {
                IShellItem_Release(queried_folder);
                queried_folder = NULL;
            }
        }
    }
    perf_mark("C before run_picker");
    int n = log_only() ? -1 : run_picker(owner, opts, d->title, initial, d->filters, d->filter_count,
                                               d->real, d->ok_label, paths, MAX_SEL);
    perf_mark("C after run_picker");
    if (queried_folder) IShellItem_Release(queried_folder);
    HRESULT hr;
    if (n > 0) {
        hr = build_array(paths, n, &d->results);
    } else if (n == 0) {
        hr = HRESULT_FROM_WIN32(ERROR_CANCELLED);
    } else {                       /* bridge failed: use Wine's dialog */
        hr = IFileOpenDialog_Show(d->real, owner);
        if (SUCCEEDED(hr))
            hr = IFileOpenDialog_GetResults(d->real, &d->results);
    }
    HeapFree(GetProcessHeap(), 0, paths);
    logf_("Show: %d item(s), hr=0x%08lX", n, (unsigned long)hr);
    return hr;
}

static HRESULT WINAPI D_GetResult(IFileOpenDialog *This, IShellItem **out)
{
    if (!out) return E_POINTER;
    *out = NULL;
    if (!impl(This)->results) return E_UNEXPECTED;
    return IShellItemArray_GetItemAt(impl(This)->results, 0, out);
}
static HRESULT WINAPI D_GetResults(IFileOpenDialog *This, IShellItemArray **out)
{
    if (!out) return E_POINTER;
    *out = impl(This)->results;
    if (!*out) return E_UNEXPECTED;
    IShellItemArray_AddRef(*out);
    return S_OK;
}

#define FWD(name, params, args) \
    static HRESULT WINAPI D_##name params { return IFileOpenDialog_##name args; }
#define T IFileOpenDialog *This

static WCHAR *dup_wstr(const WCHAR *src)
{
    if (!src) src = L"";
    size_t bytes = (wcslen(src) + 1) * sizeof(WCHAR);
    WCHAR *dst = HeapAlloc(GetProcessHeap(), 0, bytes);
    if (dst) memcpy(dst, src, bytes);
    return dst;
}
static HRESULT WINAPI D_SetFileTypes(T, UINT c, const COMDLG_FILTERSPEC *specs)
{
    HRESULT hr = IFileOpenDialog_SetFileTypes(REAL, c, specs);
    if (FAILED(hr)) return hr;
    Dialog *d = impl(This);
    if (d->filters) {
        for (UINT i = 0; i < d->filter_count; ++i) {
            HeapFree(GetProcessHeap(), 0, (void *)d->filters[i].pszName);
            HeapFree(GetProcessHeap(), 0, (void *)d->filters[i].pszSpec);
        }
        HeapFree(GetProcessHeap(), 0, d->filters);
        d->filters = NULL;
        d->filter_count = 0;
    }
    if (!c || !specs || c > MAX_FILTERS) return hr;
    d->filters = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, c * sizeof(*d->filters));
    if (!d->filters) return hr; /* Wine retains the authoritative configuration. */
    d->filter_count = c;
    for (UINT i = 0; i < c; ++i) {
        d->filters[i].pszName = dup_wstr(specs[i].pszName);
        d->filters[i].pszSpec = dup_wstr(specs[i].pszSpec);
    }
    return hr;
}
FWD(SetFileTypeIndex, (T, UINT i), (REAL, i))
FWD(GetFileTypeIndex, (T, UINT *i), (REAL, i))
static HRESULT WINAPI D_Advise(T, IFileDialogEvents *e, DWORD *cookie)
{
    logf_("Advise called: events will NOT fire");
    return IFileOpenDialog_Advise(REAL, e, cookie);
}
FWD(Unadvise, (T, DWORD c), (REAL, c))
static HRESULT WINAPI D_SetOptions(T, DWORD o)
{
    logf_("SetOptions 0x%08lX", (unsigned long)o);
    return IFileOpenDialog_SetOptions(REAL, o);
}
FWD(GetOptions, (T, DWORD *o), (REAL, o))
static HRESULT WINAPI D_SetDefaultFolder(T, IShellItem *i)
{
    HRESULT hr = IFileOpenDialog_SetDefaultFolder(REAL, i);
    if (SUCCEEDED(hr)) {
        Dialog *d = impl(This);
        if (i) IShellItem_AddRef(i);
        if (d->default_folder) IShellItem_Release(d->default_folder);
        d->default_folder = i;
    }
    return hr;
}
static HRESULT WINAPI D_SetFolder(T, IShellItem *i)
{
    HRESULT hr = IFileOpenDialog_SetFolder(REAL, i);
    if (SUCCEEDED(hr)) {
        Dialog *d = impl(This);
        if (i) IShellItem_AddRef(i);
        if (d->folder) IShellItem_Release(d->folder);
        d->folder = i;
    }
    return hr;
}
FWD(GetFolder, (T, IShellItem **i), (REAL, i))
FWD(GetCurrentSelection, (T, IShellItem **i), (REAL, i))
static HRESULT WINAPI D_SetFileName(T, LPCWSTR s)
{
    logf_("SetFileName: %ls", s ? s : L"(null)");
    return IFileOpenDialog_SetFileName(REAL, s);
}
FWD(GetFileName, (T, LPWSTR *s), (REAL, s))
static HRESULT WINAPI D_SetTitle(T, LPCWSTR s)
{
    logf_("SetTitle: %ls", s ? s : L"(null)");
    HRESULT hr = IFileOpenDialog_SetTitle(REAL, s);
    if (SUCCEEDED(hr)) {
        Dialog *d = impl(This);
        if (s) { wcsncpy(d->title, s, PATH_CAP - 1); d->title[PATH_CAP - 1] = 0; }
        else d->title[0] = 0;
    }
    return hr;
}
static HRESULT WINAPI D_SetOkButtonLabel(T, LPCWSTR s)
{
    HRESULT hr = IFileOpenDialog_SetOkButtonLabel(REAL, s);
    if (SUCCEEDED(hr)) {
        Dialog *d = impl(This);
        if (s) { wcsncpy(d->ok_label, s, PATH_CAP - 1); d->ok_label[PATH_CAP - 1] = 0; }
        else d->ok_label[0] = 0;
    }
    return hr;
}
FWD(SetFileNameLabel, (T, LPCWSTR s), (REAL, s))
FWD(AddPlace, (T, IShellItem *i, FDAP a), (REAL, i, a))
static HRESULT WINAPI D_SetDefaultExtension(T, LPCWSTR s)
{
    logf_("SetDefaultExtension: %ls", s ? s : L"(null)");
    return IFileOpenDialog_SetDefaultExtension(REAL, s);
}
FWD(Close, (T, HRESULT h), (REAL, h))
FWD(SetClientGuid, (T, REFGUID g), (REAL, g))
static HRESULT WINAPI D_ClearClientData(T) { return IFileOpenDialog_ClearClientData(REAL); }
FWD(SetFilter, (T, IShellItemFilter *f), (REAL, f))
static HRESULT WINAPI D_GetSelectedItems(T, IShellItemArray **out)
{
    return D_GetResults(This, out);
}
#undef T

static IFileOpenDialogVtbl dialog_vtbl = {
    D_QueryInterface, D_AddRef, D_Release, D_Show,
    D_SetFileTypes, D_SetFileTypeIndex, D_GetFileTypeIndex, D_Advise, D_Unadvise,
    D_SetOptions, D_GetOptions, D_SetDefaultFolder, D_SetFolder, D_GetFolder,
    D_GetCurrentSelection, D_SetFileName, D_GetFileName, D_SetTitle,
    D_SetOkButtonLabel, D_SetFileNameLabel, D_GetResult, D_AddPlace,
    D_SetDefaultExtension, D_Close, D_SetClientGuid, D_ClearClientData,
    D_SetFilter, D_GetResults, D_GetSelectedItems
};

/* ---- Class factory ---- */
typedef struct { IClassFactory iface; LONG refs; IClassFactory *real; } Factory;

static HRESULT WINAPI F_QueryInterface(IClassFactory *This, REFIID iid, void **out)
{
    if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IClassFactory)) {
        *out = This; IClassFactory_AddRef(This); return S_OK;
    }
    *out = NULL; return E_NOINTERFACE;
}
static ULONG WINAPI F_AddRef(IClassFactory *This)
{
    return InterlockedIncrement(&((Factory *)This)->refs);
}
static ULONG WINAPI F_Release(IClassFactory *This)
{
    Factory *f = (Factory *)This;
    ULONG n = InterlockedDecrement(&f->refs);
    if (!n) { IClassFactory_Release(f->real); HeapFree(GetProcessHeap(), 0, f); }
    return n;
}
static HRESULT WINAPI F_CreateInstance(IClassFactory *This, IUnknown *outer,
                                       REFIID iid, void **out)
{
    if (!out) return E_POINTER;
    *out = NULL;
    if (outer) return CLASS_E_NOAGGREGATION;
    Dialog *d = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof *d);
    if (!d) return E_OUTOFMEMORY;
    HRESULT hr = IClassFactory_CreateInstance(((Factory *)This)->real, NULL,
                     &IID_IFileOpenDialog, (void **)&d->real);
    if (FAILED(hr)) { HeapFree(GetProcessHeap(), 0, d); return hr; }
    d->iface.lpVtbl = &dialog_vtbl;
    d->refs = 1;
    hr = D_QueryInterface(&d->iface, iid, out);
    D_Release(&d->iface);
    return hr;
}
static HRESULT WINAPI F_LockServer(IClassFactory *This, BOOL lock)
{
    return IClassFactory_LockServer(((Factory *)This)->real, lock);
}
static IClassFactoryVtbl factory_vtbl = {
    F_QueryInterface, F_AddRef, F_Release, F_CreateInstance, F_LockServer
};

/* Explicit initialization, safe to call after the Engine module is loaded.
 * This does not preload the DLL into the UEFN process. */
__declspec(dllexport) BOOL WINAPI UEFNPickerInitialize(void)
{
    if (!is_target()) return FALSE;
    session_heartbeat_start();
    finder_install();
    return InterlockedCompareExchange(&finder_installed, 2, 2) == 2;
}

/* Startup trigger: taskbar COM activation in UEFN's initial thread.
 * Do not install hooks under the loader lock. The worker polls until Engine
 * is present; COM forwarding stays synchronous and unchanged. */
static volatile LONG startup_worker_started;
static DWORD WINAPI editorbridge_startup_worker(LPVOID unused)
{
    (void)unused;
    for (unsigned attempt = 0; attempt < 600; ++attempt) {
        if (GetModuleHandleW(L"UnrealEditorFortnite-Engine-Win64-Shipping.dll")) {
            if (!helper_ready()) {
                logf_("EditorBridge: starting native helper");
                if (!launch_helper()) logf_("EditorBridge: native helper launch failed");
            }
            for (unsigned retry = 0; retry < 20; ++retry) {
                UEFNPickerInitialize();
                if (InterlockedCompareExchange(&finder_installed, 2, 2) == 2)
                    return 0;
                Sleep(500);
            }
            logf_("EditorBridge: startup hook did not install");
            return 1;
        }
        Sleep(100);
    }
    logf_("EditorBridge: Engine not found during startup wait");
    return 2;
}
static void editorbridge_startup_begin(void)
{
    if (!is_target()) return;
    if (GetFileAttributesW(L"C:\\editorbridge\\startup-disable") != INVALID_FILE_ATTRIBUTES)
        return;
    if (InterlockedCompareExchange(&startup_worker_started, 1, 0) != 0)
        return;
    HANDLE h = CreateThread(NULL, 0, editorbridge_startup_worker, NULL, 0, NULL);
    if (h) CloseHandle(h);
    else InterlockedExchange(&startup_worker_started, 0);
}

/* ---- Exports ---- */
typedef HRESULT (WINAPI *GetClassObjectFn)(REFCLSID, REFIID, void **);

__declspec(dllexport) HRESULT WINAPI DllGetClassObject(REFCLSID requested, REFIID iid, LPVOID *out)
{
    if (is_target() && IsEqualCLSID(requested, &TASKBAR_CLSID)) {
        editorbridge_startup_begin();
        HMODULE taskbar = LoadLibraryW(L"C:\\windows\\system32\\explorerframe.dll");
        if (!taskbar) return HRESULT_FROM_WIN32(GetLastError());
        GetClassObjectFn taskbar_get = (GetClassObjectFn)(void *)
            GetProcAddress(taskbar, "DllGetClassObject");
        if (!taskbar_get) return CLASS_E_CLASSNOTAVAILABLE;
        return taskbar_get(requested, iid, out);
    }
    session_heartbeat_start();
    finder_install();
    const CLSID *clsid = IsEqualCLSID(requested, &TEST_CLSID)
                        ? &CLSID_FileOpenDialog : requested;
    HMODULE m = LoadLibraryW(L"C:\\windows\\system32\\comdlg32.dll");
    if (!m) return HRESULT_FROM_WIN32(GetLastError());
    GetClassObjectFn get = (GetClassObjectFn)(void *)GetProcAddress(m, "DllGetClassObject");
    if (!get) return CLASS_E_CLASSNOTAVAILABLE;

    if (!is_target() || !IsEqualCLSID(clsid, &CLSID_FileOpenDialog))
        return get(clsid, iid, out);

    Factory *f = HeapAlloc(GetProcessHeap(), 0, sizeof *f);
    if (!f) return E_OUTOFMEMORY;
    f->iface.lpVtbl = &factory_vtbl;
    f->refs = 1;
    HRESULT hr = get(clsid, &IID_IClassFactory, (void **)&f->real);
    if (FAILED(hr)) { HeapFree(GetProcessHeap(), 0, f); return hr; }
    hr = F_QueryInterface(&f->iface, iid, out);
    F_Release(&f->iface);
    return hr;
}

__declspec(dllexport) HRESULT WINAPI DllCanUnloadNow(void) { return S_FALSE; }
