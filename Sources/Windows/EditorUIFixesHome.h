// CEF 147 Win64 C API prefixes. These are size-checked before using
// versioned members. All operations run on the editor's CEF UI thread.
typedef struct {
    size_t size;
    void (*add)(void *);
    int (*release)(void *);
    void *one, *some;
} CefRef;
typedef struct { int x,y,width,height; } CefRect;
typedef struct {
    CefRef ref;
    void *accessibility, *root;
    void (*rect)(void *,void *,CefRect *);
    void *screenPoint, *screenInfo, *popupShow, *popupSize;
    void (*paint)(void *,void *,int,size_t,const CefRect *,const void *,int,int);
} CefRender;
typedef struct {
    CefRef ref;
    void *handlers[16];
    CefRender *(*getRender)(void *);
} CefClient;
typedef struct CefView CefView;
typedef void *(*GetHost)(CefView *);
struct CefView {
    CefRef ref;
    int (*valid)(CefView *);
    GetHost host;
    void *navigation[4];
    int (*loading)(CefView *);
};
typedef struct { const WCHAR *data; size_t length; void *destroy; } CefString;
typedef CefView *(*CreateView)(const void *, CefClient *, const CefString *,
                               const void *,void *,void *);
typedef void (*Pump)(void);
typedef struct { void **slot; void *original; void *callback; } Import;

static BOOL swapImport(Import *import, BOOL enable) {
    DWORD old, ignored;
    if (!import->slot || !VirtualProtect(import->slot, sizeof(void *), PAGE_READWRITE, &old))
        return FALSE;
    void *expected = enable ? import->original : import->callback;
    void *next = enable ? import->callback : import->original;
    void *previous = InterlockedCompareExchangePointer(import->slot, next, expected);
    VirtualProtect(import->slot, sizeof(void *), old, &ignored);
    return previous == expected;
}
// Look up just the requested CEF delay import in the loaded UEFN engine.
// The directory may have padding after its terminating descriptor.
static void **cefSlot(HMODULE module, const char *symbol) {
    BYTE *base = (BYTE *)module;
    const IMAGE_NT_HEADERS *nt = (const void *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    DWORD size = nt->OptionalHeader.SizeOfImage;
    IMAGE_DATA_DIRECTORY d = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT];
    if (!d.VirtualAddress || d.VirtualAddress >= size || d.Size > size - d.VirtualAddress)
        return NULL;
    const IMAGE_DELAYLOAD_DESCRIPTOR *desc = (const void *)(base + d.VirtualAddress);
    for (size_t i = 0; i < d.Size / sizeof(*desc); i++, desc++) {
        DWORD dll = desc->DllNameRVA;
        if (!dll || dll > size - sizeof("libcef.dll")) break;
        if (!desc->Attributes.RvaBased ||
            _strnicmp((char *)base + dll, "libcef.dll", sizeof("libcef.dll"))) continue;
        DWORD names = desc->ImportNameTableRVA, slots = desc->ImportAddressTableRVA;
        if (!names || !slots || names >= size || slots >= size) break;
        const IMAGE_THUNK_DATA *entry = (const void *)(base + names);
        size_t count = (size - max(names, slots)) / sizeof(*entry);
        for (size_t j = 0; j < count; ++j) {
            ULONG_PTR rva = entry[j].u1.AddressOfData;
            if (!rva) break;
            if (IMAGE_SNAP_BY_ORDINAL(rva) || rva >= size - 2 ||
                strlen(symbol) >= size - 2 - rva) continue;
            if (!memcmp(base + rva + 2, symbol, strlen(symbol) + 1))
                return (void **)(base + slots) + j;
        }
        break;
    }
    return NULL;
}

static Import createImport, pumpImport;
static GetHost originalHost;
static CefView *homeView;
static CefRender *homeRender;

static void *homeHost(CefView *view);

static void stopInit(CefView *view) {
    if (view && view->host == homeHost) view->host = originalHost;
    if (homeRender) {
        homeRender->ref.release(homeRender);
        homeRender = NULL;
    }
}

static void *homeHost(CefView *view) {
    GetHost forward = originalHost;
    if (GetCurrentThreadId() == thread && view == homeView && homeRender) {
        CefRect area = {0};
        CefRender *render = homeRender;
        view->ref.add(view);
        render->rect(render, view, &area);
        // Ignore CEF's provisional 1x1 viewport. Slate checks the buffer
        // dimensions against the actual view before accepting the upload.
        if (area.width > 1 && area.height > 1) {
            view->host = forward;
            if (hook && area.width <= 8192 && area.height <= 4096 &&
                (size_t)area.width * area.height <= 8 * 1024 * 1024) {
                CefRect dirty = {0,0,area.width,area.height};
                void *clear = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY,
                                        (size_t)area.width * area.height * 4);
                if (clear) {
                    // The initial software paint switches UE off shared
                    // textures. The next one initializes the transparent view.
                    for (int i = 0; i < 2; ++i) {
                        view->ref.add(view);
                        render->paint(render, view, 0, 1, &dirty, clear, area.width, area.height);
                    }
                    HeapFree(GetProcessHeap(), 0, clear);
                }
            }
            stopInit(view);
        }
    }
    return forward(view);
}

static void endStartup(void) {
    if (homeView) {
        stopInit(homeView);
        homeView->ref.release(homeView);
        homeView = NULL;
    }
}

static CefView *newBrowser(const void *info, CefClient *client, const CefString *url,
                           const void *settings, void *extra, void *context) {
    HMODULE cef = GetModuleHandleW(L"libcef.dll");
    CreateView create = (CreateView)(void *)GetProcAddress(cef,"cef_browser_host_create_browser_sync");
    BOOL restored = swapImport(&createImport,FALSE);
    if (!create && restored) create = (CreateView)createImport.original;
    if (!create) return NULL;
    int (*version)(int) = (void *)GetProcAddress(cef, "cef_version_info");
    CefRender *render = NULL;
    if (hook && restored && GetCurrentThreadId() == thread && version && version(0)==147 &&
        (!url || !url->length) && client && client->ref.size==192 && client->getRender)
        render = client->getRender(client);
    CefView *view = create(info,client,url,settings,extra,context);
    if (render && render->ref.size==184 && render->rect && render->paint &&
        view && view->ref.size==208 && view->host && view->valid && view->loading) {
        view->ref.add(view);
        homeRender = render;
        homeView = view;
        originalHost = view->host;
        view->host = homeHost;
    } else if (render) render->ref.release(render);
    return view;
}

// UE may spend tens of seconds loading assets between the first two CEF
// ticks. Service the first navigation before this gap, on its own thread.
// Bound both the page load and the tail of queued renderer notifications.
static void startupPump(void) {
    HMODULE cef = GetModuleHandleW(L"libcef.dll");
    Pump pump = cef ? (Pump)(void *)GetProcAddress(cef,"cef_do_message_loop_work") : NULL;
    static BOOL busy;
    if (busy) return;
    if (!swapImport(&pumpImport,FALSE)) {
        if (pump) pump();
        return;
    }
    swapImport(&createImport,FALSE);
    if (!pump) pump = (Pump)pumpImport.original;
    busy = TRUE;
    CefView *view = homeView;
    // Let queued renderer callbacks run briefly after navigation. A redirect
    // starts a new quiet interval but never extends the overall deadline.
    const DWORD budget = 8000, quiet = 160;
    DWORD start = GetTickCount(), lastLoading = 0;
    BOOL sawLoad = FALSE;
    do {
        pump();
        if (!hook || GetCurrentThreadId() != thread || !view || homeRender ||
            !view->valid(view)) break;
        DWORD elapsed = GetTickCount() - start;
        if (elapsed >= budget) break;
        if (view->loading(view)) {
            sawLoad = TRUE;
            lastLoading = elapsed;
        } else if (!sawLoad || elapsed - lastLoading >= quiet) {
            break;
        }
        // Wine can keep QS_POSTMESSAGE signalled for unrelated editor
        // messages. Leave those for Slate and yield between CEF slices.
        Sleep(2);
    } while (TRUE);
    endStartup();
    busy = FALSE;
}
static void installHome(HMODULE engine) {
    if (createImport.slot) return;
    void **create = cefSlot(engine,"cef_browser_host_create_browser_sync");
    void **pump = cefSlot(engine,"cef_do_message_loop_work");
    if (!create || !*create || !pump || !*pump) return;
    createImport = (Import){create,*create,(void*)newBrowser};
    pumpImport = (Import){pump,*pump,(void*)startupPump};
    if (swapImport(&pumpImport,TRUE) && !swapImport(&createImport,TRUE))
        swapImport(&pumpImport,FALSE);
}
