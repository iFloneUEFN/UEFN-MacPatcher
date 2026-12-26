/* Experimental UEFN-only IAT interception of ShellExecuteW / ShellExecuteExW.
 * Opt-in: C:\editorbridge\finder-enable; disable by removing that file.
 * Installs when explicitly initialized or COM first loads.
 * Patches only the Engine DLL imports, not delay-load/dynamic calls.
 */
#ifndef UEFN_FINDER_H
#define UEFN_FINDER_H
#include <shellapi.h>
#include <winnt.h>
#include <stdint.h>

static HINSTANCE (WINAPI *finder_orig_w)(HWND,LPCWSTR,LPCWSTR,LPCWSTR,LPCWSTR,INT);
static BOOL (WINAPI *finder_orig_ex)(SHELLEXECUTEINFOW *);
static volatile LONG finder_busy;
static volatile LONG finder_installed;

static BOOL finder_enabled(void) {
    return GetFileAttributesW(L"C:\\editorbridge\\finder-enable") != INVALID_FILE_ATTRIBUTES;
}
static BOOL finder_is_folder(LPCWSTR path) {
    DWORD attr = path ? GetFileAttributesW(path) : INVALID_FILE_ATTRIBUTES;
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY);
}
static BOOL finder_is_verb(LPCWSTR verb) {
    return verb && !_wcsicmp(verb,L"explore");
}
/* Finder requests are handled by the already-running native picker helper.
 * Do not wait on a Wine-created macOS process handle: CrossOver reports
 * WAIT_FAILED even when /usr/bin/open successfully launches Finder.
 */
static BOOL finder_open(LPCWSTR path) {
    if (!finder_enabled() || !finder_is_folder(path)) return FALSE;
    // A crashed helper can leave resident.ready behind. Avoid blocking the
    // editor for the entire acknowledgement timeout on a stale heartbeat.
    if (!helper_ready()) {
        logf_("Finder: resident helper not ready");
        return FALSE;
    }
    if (InterlockedCompareExchange(&finder_busy,1,0)) return FALSE;
    BOOL ok=FALSE;
    HMODULE kernel=GetModuleHandleW(L"kernel32.dll");
    UnixNameFn convert=kernel ? (UnixNameFn)(void*)GetProcAddress(kernel,"wine_get_unix_file_name") : NULL;
    char *unix_path=convert ? convert(path) : NULL;
    if (!unix_path || unix_path[0]!='/' || strlen(unix_path)>=PATH_CAP*3 ||
        strchr(unix_path,'\n') || strchr(unix_path,'\r')) {
        logf_("Finder: invalid or unavailable Unix path");
        goto done;
    }
    WCHAR request[MAX_PATH],response[MAX_PATH],temporary[MAX_PATH];
    static volatile LONG sequence;
    LONG seq=InterlockedIncrement(&sequence);
    _snwprintf(request,MAX_PATH-1,L"C:\\editorbridge\\ipc\\finder-%lu-%lu-%ld.finder-request",
               (unsigned long)GetCurrentProcessId(),(unsigned long)GetTickCount(),(long)seq);
    request[MAX_PATH-1]=0;
    /* Use the request basename for response to avoid tick-count changes. */
    wcscpy(response,request);
    WCHAR *suffix=wcsstr(response,L".finder-request");
    if (!suffix) goto done;
    wcscpy(suffix,L".finder-response");
    _snwprintf(temporary,MAX_PATH,L"%ls.tmp",request);
    HANDLE f=CreateFileW(temporary,GENERIC_WRITE,0,NULL,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,NULL);
    if (f==INVALID_HANDLE_VALUE) {
        logf_("Finder: request create failed error=%lu",(unsigned long)GetLastError());
        goto done;
    }
    DWORD written=0;
    DWORD len=(DWORD)strlen(unix_path);
    BOOL wrote=WriteFile(f,unix_path,len,&written,NULL);
    CloseHandle(f);
    if (!wrote || written!=len || !MoveFileW(temporary,request)) {
        DeleteFileW(temporary);
        logf_("Finder: request write failed");
        goto done;
    }
    /* The Swift helper writes a response only after NSWorkspace accepts the open. */
    for (int attempt=0;attempt<100;attempt++) {
        HANDLE r=CreateFileW(response,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                             NULL,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,NULL);
        if (r!=INVALID_HANDLE_VALUE) {
            char answer[16]={0}; DWORD got=0;
            BOOL read_ok=ReadFile(r,answer,sizeof(answer)-1,&got,NULL);
            CloseHandle(r);
            ok=read_ok && got>=2 && answer[0]=='O' && answer[1]=='K';
            logf_("Finder: native helper acknowledgment=%s",ok?"OK":"FAIL");
            break;
        }
        if (attempt % 10 == 9 && !helper_ready()) break;
        Sleep(50);
    }
    if (GetFileAttributesW(response)==INVALID_FILE_ATTRIBUTES)
        logf_("Finder: native helper acknowledgment timeout");
    DeleteFileW(request);
    DeleteFileW(response);
done:
    if (unix_path) HeapFree(GetProcessHeap(),0,unix_path);
    InterlockedExchange(&finder_busy,0);
    logf_("Finder folder redirect: %s",ok?"success":"fallback");
    return ok;
}
static HINSTANCE WINAPI finder_shell_w(HWND hwnd,LPCWSTR verb,LPCWSTR file,LPCWSTR params,LPCWSTR dir,INT show) {
    logf_("Finder: ShellExecuteW intercepted verb=%ls file=%ls",verb?verb:L"(null)",file?file:L"(null)");
    if (vscode_route(verb,file,params))
        return finder_orig_w(hwnd,verb,CODE_SHIM,params,dir,SW_HIDE);
    if (finder_is_verb(verb) && (!params || !*params) && finder_open(file)) return (HINSTANCE)(INT_PTR)33;
    return finder_orig_w ? finder_orig_w(hwnd,verb,file,params,dir,show) : (HINSTANCE)(INT_PTR)SE_ERR_ACCESSDENIED;
}
static BOOL WINAPI finder_shell_ex(SHELLEXECUTEINFOW *info) {
    if (info) logf_("Finder: ShellExecuteExW intercepted verb=%ls file=%ls",info->lpVerb?info->lpVerb:L"(null)",info->lpFile?info->lpFile:L"(null)");
    if (info && vscode_route(info->lpVerb,info->lpFile,info->lpParameters)) {
        LPCWSTR previous = info->lpFile;
        info->lpFile = CODE_SHIM;
        BOOL ok = finder_orig_ex(info);
        info->lpFile = previous;
        return ok;
    }
    if (info && finder_is_verb(info->lpVerb) && (!info->lpParameters || !*info->lpParameters) &&
        !(info->fMask & SEE_MASK_NOCLOSEPROCESS) && finder_open(info->lpFile)) {
        info->hInstApp=(HINSTANCE)(INT_PTR)33;
        return TRUE;
    }
    return finder_orig_ex ? finder_orig_ex(info) : FALSE;
}
/* Patch only the named Engine module's shell32 IAT. Never modify disk files. */
static void finder_install(void) {
    if (!is_target() || InterlockedCompareExchange(&finder_installed, 1, 0) != 0) return;
    vscode_active = vscode_enabled();
    if (!finder_enabled() && !vscode_active) { logf_("Finder: disabled (create C:\\editorbridge\\finder-enable to opt in)"); InterlockedExchange(&finder_installed, 0); return; }
    HMODULE engine=GetModuleHandleW(L"UnrealEditorFortnite-Engine-Win64-Shipping.dll");
    if (!engine) { logf_("Finder: Engine module not loaded"); InterlockedExchange(&finder_installed, 0); return; }
    const BOOL vscode_diagnostics = vscode_diag_enabled();
    vscode_diagnostics_active = vscode_diagnostics;
    BYTE *base=(BYTE*)engine;
    IMAGE_DOS_HEADER *dos=(IMAGE_DOS_HEADER*)base;
    if (dos->e_magic!=IMAGE_DOS_SIGNATURE || dos->e_lfanew<=0 || dos->e_lfanew>0x100000) goto retry;
    IMAGE_NT_HEADERS64 *nt=(IMAGE_NT_HEADERS64*)(base+dos->e_lfanew);
    if (nt->Signature!=IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic!=IMAGE_NT_OPTIONAL_HDR64_MAGIC) goto retry;
    DWORD size=nt->OptionalHeader.SizeOfImage;
    DWORD rva=nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress;
    if (!rva || rva>=size) { logf_("Finder: Engine import directory unavailable"); goto retry; }
    IMAGE_IMPORT_DESCRIPTOR *desc=(IMAGE_IMPORT_DESCRIPTOR*)(base+rva);
    int count=0;
    for (unsigned int d=0;d<4096 && (uintptr_t)((BYTE*)&desc[d]-base)+sizeof(*desc)<=size;d++) {
        IMAGE_IMPORT_DESCRIPTOR *entry=&desc[d];
        if (!entry->Name) break;
        if (entry->Name>=size || !entry->OriginalFirstThunk || !entry->FirstThunk) continue;
        const char *dll=(const char*)(base+entry->Name);
        if (!memchr(dll,0,size-entry->Name)) continue;
        BOOL shell = !_stricmp(dll,"shell32.dll");
        BOOL kernel = !_stricmp(dll,"kernel32.dll");
        BOOL registry = !_stricmp(dll,"advapi32.dll");

        if (!shell && !(vscode_diagnostics && kernel) && !((vscode_active || vscode_diagnostics) && registry))
            continue;
        DWORD name_rva=entry->OriginalFirstThunk, slot_rva=entry->FirstThunk;
        if (name_rva>=size || slot_rva>=size) continue;
        IMAGE_THUNK_DATA64 *names=(IMAGE_THUNK_DATA64*)(base+name_rva);
        IMAGE_THUNK_DATA64 *slots=(IMAGE_THUNK_DATA64*)(base+slot_rva);
        for (unsigned int i=0;i<65536 && name_rva+(uint64_t)(i+1)*sizeof(*names)<=size && slot_rva+(uint64_t)(i+1)*sizeof(*slots)<=size;i++) {
            ULONGLONG adr=names[i].u1.AddressOfData;
            if (!adr) break;
            if (IMAGE_SNAP_BY_ORDINAL64(adr) || adr>=size || size-(DWORD)adr<sizeof(IMAGE_IMPORT_BY_NAME)) continue;
            IMAGE_IMPORT_BY_NAME *imp=(IMAGE_IMPORT_BY_NAME*)(base+(DWORD)adr);
            if (!memchr(imp->Name,0,size-(DWORD)adr-2)) continue;
            void *replacement=NULL;
            const char *name=(const char*)imp->Name;

            if (shell) {
                if (!strcmp(name,"ShellExecuteW"))
                    replacement=(void*)finder_shell_w;
                else if (!strcmp(name,"ShellExecuteExW"))
                    replacement=(void*)finder_shell_ex;
            } else if (vscode_diagnostics && kernel) {
                if (!strcmp(name,"CreateProcessW"))
                    replacement=(void*)vscode_createprocess;
                else if (!strcmp(name,"GetFileAttributesW"))
                    replacement=(void*)vscode_getattributes;
            } else if ((vscode_active || vscode_diagnostics) && registry) {
                if (!strcmp(name,"RegOpenKeyExW"))
                    replacement=(void*)vscode_regopen;
            }

            if (!replacement) continue;
            void **slot=(void**)&slots[i].u1.Function;
            void *previous=*slot;
            if (previous==replacement) continue;
            DWORD old=0;
            if (!VirtualProtect(slot,sizeof(void*),PAGE_READWRITE,&old)) {
                logf_("Finder: VirtualProtect failed error=%lu",(unsigned long)GetLastError()); continue;
            }
            if (replacement==(void*)finder_shell_w)
                finder_orig_w=(void*)previous;
            else if (replacement==(void*)finder_shell_ex)
                finder_orig_ex=(void*)previous;
            else if (replacement==(void*)vscode_createprocess)
                vscode_orig_createprocess=(void*)previous;
            else if (replacement==(void*)vscode_getattributes)
                vscode_orig_getattributes=(void*)previous;
            else if (replacement==(void*)vscode_regopen)
                vscode_orig_regopen=(void*)previous;

            InterlockedExchangePointer((PVOID volatile*)slot,replacement);
            DWORD unused; VirtualProtect(slot,sizeof(void*),old,&unused);
            FlushInstructionCache(GetCurrentProcess(),slot,sizeof(void*));
            count++;
            logf_("Finder: hooked Engine import=%s",(const char*)imp->Name);
        }
    }
    logf_("Finder: patched %d Engine import(s)",count);
    if (finder_orig_w && finder_orig_ex) {
        InterlockedExchange(&finder_installed, 2);
        return;
    }
retry:
    InterlockedExchange(&finder_installed, 0);
}
#endif
