#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <wchar.h>
#include <string.h>

static int send_workspace(const wchar_t *workspace)
{
    wchar_t request[MAX_PATH];
    wchar_t response[MAX_PATH];

    DWORD pid = GetCurrentProcessId();
    DWORD tick = GetTickCount();

    swprintf(request, MAX_PATH,
        L"C:\\editorbridge\\ipc\\code-%lu-%lu.vscode-request",
        (unsigned long)pid, (unsigned long)tick);

    swprintf(response, MAX_PATH,
        L"C:\\editorbridge\\ipc\\code-%lu-%lu.vscode-response",
        (unsigned long)pid, (unsigned long)tick);

    int length = WideCharToMultiByte(
        CP_UTF8, 0, workspace, -1, NULL, 0, NULL, NULL);

    if (length <= 1 || length > 16384)
        return 2;

    char buffer[16384];

    if (!WideCharToMultiByte(
        CP_UTF8, 0, workspace, -1,
        buffer, sizeof(buffer), NULL, NULL))
        return 3;

    wchar_t temporary[MAX_PATH];
    swprintf(temporary, MAX_PATH, L"%ls.tmp", request);
    HANDLE file = CreateFileW(
        temporary, GENERIC_WRITE, 0, NULL,
        CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);

    if (file == INVALID_HANDLE_VALUE)
        return 4;

    DWORD written = 0;
    BOOL ok = WriteFile(
        file, buffer, (DWORD)(length - 1), &written, NULL);

    CloseHandle(file);

    if (!ok || written != (DWORD)(length - 1) || !MoveFileW(temporary, request)) {
        DeleteFileW(temporary);
        return 5;
    }

    int result = 6;

    for (int i = 0; i < 200; ++i) {
        HANDLE reply = CreateFileW(
            response, GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);

        if (reply != INVALID_HANDLE_VALUE) {
            char answer[32] = {0};
            DWORD count = 0;
            BOOL read_ok = ReadFile(
                reply, answer, sizeof(answer) - 1, &count, NULL);
            CloseHandle(reply);

            if (read_ok && count >= 2 &&
                answer[0] == 'O' && answer[1] == 'K')
                result = 0;
            else
                result = 7;

            break;
        }

        Sleep(50);
    }

    DeleteFileW(request);
    DeleteFileW(response);

    return result;
}

int wmain(int argc, wchar_t **argv)
{
    // UEFN probes the command and tries to install Windows extensions
    // before opening a workspace. Only actual opens should reach AppKit.
    if (argc == 2 && !_wcsicmp(argv[1], L"--version")) {
        FILE *version = fopen("C:\\editorbridge\\ipc\\code-version.txt", "r");
        if (version) {
            char line[128];
            if (fgets(line, sizeof(line), version)) fputs(line, stdout);
            fclose(version);
        }
        return 0;
    }
    // VerseLauncher installs the Mac-compatible VSIX on the first open.
    for (int i = 1; i < argc; ++i)
        if (!_wcsicmp(argv[i], L"--install-extension")) return 0;

    wchar_t payload[16384] = {0};
    for (int i = 1; i < argc; ++i) {
        const wchar_t *arg = argv[i];
        if (!wcsncmp(arg, L"--goto=", 7)) arg += 7;
        if (wcslen(arg) < 3 || arg[1] != L':' || wcspbrk(arg, L"\r\n")) continue;
        if (wcslen(payload) + wcslen(arg) + 2 > 16384) return 2;
        wcscat(payload, arg);
        wcscat(payload, L"\n");
    }
    return payload[0] ? send_workspace(payload) : 8;
}
