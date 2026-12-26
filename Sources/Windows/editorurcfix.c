// Adapt the ECN workaround from griffi-gh/wine-uefn to UEFN's Lore client only.
// Preserve working provider implementations and unrelated socket errors.
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdio.h>

static volatile LONG started, reported;
static void record(const char *event, int level, int opt, int error) {
    FILE *f = fopen("C:\\EditorUIFixes\\editorurcfix.log", "a");
    if (f) {
        fprintf(f, "pid=%lu %s level=%d option=%d error=%d\n",
                GetCurrentProcessId(), event, level, opt, error);
        fclose(f);
    }
}
static BOOL ecn(int level, int opt) {
    return (level == IPPROTO_IP && opt == IP_ECN) ||
           (level == IPPROTO_IPV6 && opt == IPV6_ECN);
}
static BOOL unsupported(int error) {
    return error == WSAENOPROTOOPT || error == WSAEOPNOTSUPP || error == WSAEINVAL;
}
static void note(int bit, const char *event, int level, int opt, int error) {
    if (!(InterlockedOr(&reported, bit) & bit)) record(event, level, opt, error);
}
static int WSAAPI lore_set(SOCKET s, int level, int opt, const char *value, int size) {
    if (!ecn(level, opt)) return setsockopt(s, level, opt, value, size);
    if (!value || size < (int)sizeof(DWORD)) { WSASetLastError(WSAEFAULT); return SOCKET_ERROR; }
    int previous = WSAGetLastError();
    int result = setsockopt(s, level, opt, value, size);
    if (result != SOCKET_ERROR) return result;
    int error = WSAGetLastError();
    if (!unsupported(error)) return result;
    note(level == IPPROTO_IP ? 1 : 2, "set ECN fallback", level, opt, error);
    WSASetLastError(previous);
    return 0;
}
static int WSAAPI lore_get(SOCKET s, int level, int opt, char *value, int *size) {
    BOOL v6only = level == IPPROTO_IPV6 && opt == IPV6_V6ONLY;
    if (!v6only && !ecn(level,opt)) return getsockopt(s,level,opt,value,size);
    if (!value || !size || *size < 1) { WSASetLastError(WSAEFAULT); return SOCKET_ERROR; }
    int capacity = *size, previous = WSAGetLastError();
    int result = getsockopt(s,level,opt,value,size);
    if (result != SOCKET_ERROR) return result;
    int error = WSAGetLastError();
    if (!unsupported(error)) return result;
    *size = v6only || capacity < 4 ? 1 : 4;
    memset(value, 0, *size);
    note(v6only ? 4 : level == IPPROTO_IP ? 8 : 16, "get fallback", level, opt, error);
    WSASetLastError(previous);
    return 0;
}

// Only replace direct Winsock imports in the loaded module. No code bytes or
// disk files are changed. Keep both modules resident for the callbacks.
static BOOL attach(HMODULE module) {
    BYTE *base = (BYTE *)module;
    IMAGE_DOS_HEADER *dos = (void *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return FALSE;
    IMAGE_NT_HEADERS64 *nt = (void *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC) return FALSE;
    DWORD size = nt->OptionalHeader.SizeOfImage;
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress || dir.VirtualAddress >= size || dir.Size > size - dir.VirtualAddress) return FALSE;
    IMAGE_IMPORT_DESCRIPTOR *imports = (void *)(base + dir.VirtualAddress);
    void **slots[2] = {NULL,NULL};
    void *original[2] = {(void *)getsockopt,(void *)setsockopt};
    void *replacement[2] = {(void *)lore_get,(void *)lore_set};
    for (DWORD i=0; i<dir.Size/sizeof(*imports) && imports[i].Name; ++i) {
        DWORD name = imports[i].Name, rva = imports[i].FirstThunk;
        if (name >= size || size-name < sizeof("ws2_32.dll") ||
            _stricmp((char *)base+name,"ws2_32.dll") || !rva || rva >= size) continue;
        void **table = (void *)(base+rva);
        for (DWORD j=0; j<(size-rva)/sizeof(void *) && table[j]; ++j)
            for (int k=0;k<2;k++) if (table[j]==original[k]) slots[k]=&table[j];
    }
    if (!slots[0] || !slots[1]) return FALSE;
    DWORD old[2], unused;
    if (!VirtualProtect(slots[0],sizeof(void *),PAGE_READWRITE,&old[0])) return FALSE;
    if (!VirtualProtect(slots[1],sizeof(void *),PAGE_READWRITE,&old[1])) {
        VirtualProtect(slots[0],sizeof(void *),old[0],&unused);
        return FALSE;
    }
    BOOL ok = InterlockedCompareExchangePointer(slots[0],replacement[0],original[0]) == original[0];
    if (ok && InterlockedCompareExchangePointer(slots[1],replacement[1],original[1]) != original[1]) {
        InterlockedCompareExchangePointer(slots[0],original[0],replacement[0]);
        ok = FALSE;
    }
    for (int i=1;i>=0;i--) VirtualProtect(slots[i],sizeof(void *),old[i],&unused);
    return ok;
}
static DWORD WINAPI waitForLore(void *arg) {
    (void)arg;
    HMODULE lore;
    for (int i=0;i<3000;i++) {
        if (GetModuleHandleExW(0,L"lore.dll",&lore)) {
            BOOL ok = attach(lore);
            record(ok ? "Lore ready" : "Lore imports unavailable",0,0,0);
            FreeLibrary(lore);
            return !ok;
        }
        Sleep(100);
    }
    record("Lore not loaded",0,0,0);
    return 1;
}
__declspec(dllexport) BOOL WINAPI EditorURCFixStart(void) {
    WCHAR path[MAX_PATH];
    DWORD n = GetModuleFileNameW(NULL,path,MAX_PATH);
    if (!n || n>=MAX_PATH || !wcsrchr(path,L'\\') ||
        _wcsicmp(wcsrchr(path,L'\\')+1,L"UnrealEditorFortnite-Win64-Shipping.exe") ||
        !GetProcAddress(GetModuleHandleW(L"ntdll.dll"),"wine_get_version")) return FALSE;
    if (InterlockedCompareExchange(&started,1,0)) return TRUE;
    HANDLE h=CreateThread(NULL,0,waitForLore,NULL,0,NULL);
    if (h) CloseHandle(h);
    else InterlockedExchange(&started,0);
    return h!=NULL;
}
