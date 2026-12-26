#define WIN32_LEAN_AND_MEAN
#define UNICODE
#include <windows.h>
#include <stdio.h>
typedef HRESULT (WINAPI *Factory)(REFCLSID, REFIID, void **);
typedef BOOL (WINAPI *Enable)(BOOL);
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
static Factory forward;

static BOOL CALLBACK initialize(INIT_ONCE *state, void *arg, void **context) {
    (void)state; (void)arg; (void)context;
    WCHAR exe[MAX_PATH];
    DWORD n = GetModuleFileNameW(NULL, exe, MAX_PATH);
    BOOL target = n && n < MAX_PATH && wcsrchr(exe,L'\\') &&
        !_wcsicmp(wcsrchr(exe,L'\\')+1,L"UnrealEditorFortnite-Win64-Shipping.exe") &&
        GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version");
    if (target) {
        HMODULE urc = LoadLibraryW(L"C:\\EditorUIFixes\\editorurcfix.dll");
        typedef BOOL (WINAPI *StartURC)(void);
        StartURC fix = urc ? (StartURC)(void *)GetProcAddress(urc,"EditorURCFixStart") : NULL;
        BOOL urcActive = fix && fix();
        HMODULE perf = LoadLibraryW(L"C:\\EditorUIFixes\\EditorPerformance.dll");
        typedef BOOL (WINAPI *StartPerformance)(void);
        StartPerformance optimize = perf ? (StartPerformance)(void *)GetProcAddress(perf,"EditorPerformanceStart") : NULL;
        BOOL optimized = optimize && optimize();
        HMODULE ui = LoadLibraryW(L"C:\\EditorUIFixes\\EditorUIFixes.dll");
        Enable start = ui ? (Enable)(void *)GetProcAddress(ui,"EditorUIFixesEnable") : NULL;
        BOOL active = start && start(TRUE);
        if (GetFileAttributesW(L"C:\\editorbridge\\installer-backup\\installation-complete") != INVALID_FILE_ATTRIBUTES) {
            HMODULE bridge = LoadLibraryW(L"C:\\editorbridge\\EditorBridge.dll");
            if (bridge) forward = (Factory)(void *)GetProcAddress(bridge,"DllGetClassObject");
        }
        FILE *log = fopen("C:\\EditorUIFixes\\startup.log","w");
        if (log) {
            fprintf(log,"pid=%lu tid=%lu EditorUIFixes=%d EditorBridge=%d EditorURCFix=%d EditorPerformance=%d\n",
                    GetCurrentProcessId(),GetCurrentThreadId(),active,forward != NULL,urcActive,optimized);
            fclose(log);
        }
    }
    if (!forward) {
        HMODULE original = LoadLibraryW(L"C:\\windows\\system32\\explorerframe.dll");
        if (original) forward = (Factory)(void *)GetProcAddress(original,"DllGetClassObject");
    }
    return forward != NULL;
}

__declspec(dllexport) HRESULT WINAPI DllGetClassObject(REFCLSID cls, REFIID iid, void **out) {
    if (!InitOnceExecuteOnce(&once,initialize,NULL,NULL)) return CLASS_E_CLASSNOTAVAILABLE;
    return forward(cls,iid,out);
}
__declspec(dllexport) HRESULT WINAPI DllCanUnloadNow(void) { return S_FALSE; }
