import AppKit
import Darwin
import UniformTypeIdentifiers

let fm = FileManager.default
let helperDirectory = Bundle.main.bundleURL.deletingLastPathComponent()
let configURL = helperDirectory.appendingPathComponent("ipc-path.txt")
let configuredPath = (try String(contentsOf: configURL, encoding: .utf8))
    .trimmingCharacters(in: .whitespacesAndNewlines)
guard configuredPath.hasPrefix("/"), configuredPath.hasSuffix("/editorbridge/ipc") else {
    fatalError("Invalid IPC configuration")
}
let ipc = URL(fileURLWithPath: configuredPath, isDirectory: true)
let lockURL = ipc.appendingPathComponent("resident.lock")
let uefnHeartbeatURL = ipc.appendingPathComponent("uefn-session.alive")
let lockFD = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
guard lockFD >= 0 else { exit(1) }
guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { exit(0) }

func mark(_ message: String) {
    let ms = Int64(Date().timeIntervalSince1970 * 1000)
    let line = "\(ms) Swift pid=\(getpid()) \(message)\n"
    let url = ipc.appendingPathComponent("perf.log")
    if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
    }
}
mark("resident process started")

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = NSOpenPanel()
mark("resident panel initialized")

@MainActor func claim(_ names: [String]) -> (String, String)? {
    for name in names.sorted() where name.hasSuffix(".request") {
        let id = String(name.dropLast(".request".count))
        let claimed = ipc.appendingPathComponent(id + ".claimed")
        do { try fm.moveItem(at: ipc.appendingPathComponent(name), to: claimed) }
        catch { continue }
        return (id, (try? String(contentsOf: claimed, encoding: .utf8)) ?? "")
    }
    return nil
}

@Sendable func parse(_ body: String) -> [String: String] {
    var result: [String: String] = [:]
    for line in body.split(separator: "\n") {
        guard let pos = line.firstIndex(of: "=") else { continue }
        result[String(line[..<pos])] = String(line[line.index(after: pos)...])
    }
    return result
}

var lastActivity = Date()
var busy = false
// Observe a fresh heartbeat from the UEFN process, never an old file left by
// an earlier session. The helper is not killed during an active file dialog.
var sawLiveUEFN = false
var uefnStaleSince: Date? = nil
let ready = ipc.appendingPathComponent("resident.ready")

@MainActor func handle(_ id: String, _ body: String) {
    busy = true
    lastActivity = Date()
    let fields = parse(body)
    let alive = ipc.appendingPathComponent(id + ".alive")
    let heartbeat = DispatchSource.makeTimerSource(queue: .global())
    heartbeat.schedule(deadline: .now(), repeating: 1.0)
    heartbeat.setEventHandler {
        try? Date().description.write(to: alive, atomically: false, encoding: .utf8)
    }
    heartbeat.resume()
    defer { heartbeat.cancel(); busy = false; lastActivity = Date() }

    // Clear all per-dialog state before applying the current request.
    panel.title = fields["title"] ?? ""
    panel.message = ""
    panel.prompt = fields["okLabel"].flatMap { $0.isEmpty ? nil : $0 } ?? "Open"
    panel.allowedContentTypes = []
    panel.accessoryView = nil
    // Convert Windows filter groups into UTTypes and expose a native filter selector.
    let filterCount = min(max(Int(fields["filterCount"] ?? "0") ?? 0, 0), 128)
    let filterIndex = max(1, min(Int(fields["filterIndex"] ?? "1") ?? 1, max(filterCount, 1)))
    let groups: [(String, [UTType])] = (1...max(filterCount, 1)).compactMap { i in
        guard i <= filterCount else { return nil }
        let name = fields["filterName\(i)"] ?? "Files"
        let spec = fields["filterSpec\(i)"] ?? "*.*"
        let patterns = spec.split(separator: ";").map(String.init)
        if patterns.contains(where: { $0 == "*.*" || $0 == "*" }) { return (name, []) }
        let types = patterns.compactMap { pattern -> UTType? in
            guard pattern.hasPrefix("*."), pattern.count > 2 else { return nil }
            let ext = String(pattern.dropFirst(2))
            guard !ext.contains("*"), !ext.contains("?"), !ext.contains("/") else { return nil }
            return UTType(filenameExtension: ext) ?? UTType(tag: ext, tagClass: .filenameExtension, conformingTo: .data)
        }
        return (name, types)
    }
    var filterPopup: NSPopUpButton? = nil
    if groups.count > 1 {
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        for (name, _) in groups { popup.addItem(withTitle: name) }
        popup.selectItem(at: min(filterIndex - 1, groups.count - 1))
        filterPopup = popup
        panel.accessoryView = popup
    }
    if !groups.isEmpty {
        let idx = min(filterIndex - 1, groups.count - 1)
        panel.allowedContentTypes = groups[idx].1
    }
    // NSPopUpButton's selection change must update enabled file types immediately.
    let filterObserver = filterPopup.map { popup -> NSObjectProtocol in
        NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification,
            object: popup.menu, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let idx = popup.indexOfSelectedItem
                    if idx >= 0 && idx < groups.count { panel.allowedContentTypes = groups[idx].1 }
                }
            }
    }
    defer { if let observer = filterObserver { NotificationCenter.default.removeObserver(observer) } }
    panel.nameFieldStringValue = ""
    panel.canChooseDirectories = fields["folders"] == "1"
    panel.canChooseFiles = fields["folders"] != "1"
    panel.allowsMultipleSelection = fields["multi"] == "1"
    panel.showsHiddenFiles = false
    panel.directoryURL = nil
    if let path = fields["initialDir"], path.hasPrefix("/") {
        var directory: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &directory), directory.boolValue {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
    }
    app.activate(ignoringOtherApps: true)
    mark("resident before runModal")
    let result = panel.runModal()
    mark("resident after runModal")
    let reply = result == .OK
        ? (["OK"] + panel.urls.map(\.path)).joined(separator: "\n") + "\n"
        : "CANCEL\n"
    do {
        try reply.write(to: ipc.appendingPathComponent(id + ".response"),
                        atomically: true, encoding: .utf8)
    } catch { mark("resident response write failed") }
}

// Respond to Engine ShellExecute requests using NSWorkspace, not a Wine
// process handle. Only acknowledge once macOS accepts the open operation.
@MainActor func handleFinderRequest(_ names: [String]) -> Bool {
    for name in names.sorted() where name.hasSuffix(".finder-request") {
        let source = ipc.appendingPathComponent(name)
        let response = ipc.appendingPathComponent(String(name.dropLast(".finder-request".count)) + ".finder-response")
        let age = ((try? fm.attributesOfItem(atPath: source.path)[.modificationDate]) as? Date)
            .map { Date().timeIntervalSince($0) } ?? 999
        // Prevent a late Finder window after the DLL has already fallen back.
        guard age >= -2 && age < 4 else {
            try? fm.removeItem(at: source)
            continue
        }
        let path = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
        var isDirectory: ObjCBool = false
        let valid = path.hasPrefix("/") && !path.contains("\n") && !path.contains("\r")
            && fm.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        let opened = valid && NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
        do {
            try (opened ? "OK\n" : "FAIL\n").write(to: response, atomically: true, encoding: .utf8)
            mark("Finder acknowledgment: \(opened ? "OK" : "FAIL")")
        } catch { mark("Finder acknowledgment write failed") }
        try? fm.removeItem(at: source)
        lastActivity = Date()
        return true
    }
    return false
}


// MARK: - Native VS Code IPC
// UEFN probes the Windows command before opening a workspace. Report the
// native bundle version when available, without starting an Electron process.
let codeVersion = ipc.appendingPathComponent("code-version.txt")
if let url = MainActor.assumeIsolated({ MissingCode.locateNativeVSCode() }),
   let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
    try? (version + "\r\n").write(to: codeVersion, atomically: true, encoding: .utf8)
} else {
    try? fm.removeItem(at: codeVersion)
}
let launcher = VerseLauncher(drive: ipc.deletingLastPathComponent().deletingLastPathComponent())
let verse = VerseRouter(drive: ipc.deletingLastPathComponent().deletingLastPathComponent(),
                        base: helperDirectory.appendingPathComponent("Verse"))


@MainActor func handleVSCodeRequest(_ names: [String]) -> Bool {

    for name in names.sorted() where name.hasSuffix(".vscode-request") {
        let source = ipc.appendingPathComponent(name)
        let id = String(name.dropLast(".vscode-request".count))
        let response = ipc.appendingPathComponent(id + ".vscode-response")

        defer {
            try? fm.removeItem(at: source)
            lastActivity = Date()
        }

        guard let modified = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              abs(modified.timeIntervalSinceNow) < 10,
              let raw = try? String(contentsOf: source, encoding: .utf8) else {
            try? "FAIL\n".write(to: response, atomically: true, encoding: .utf8)
            return true
        }

        do {
            guard let vscode = MissingCode.locateNativeVSCode() else {
                try "OK\n".write(to: response, atomically: true, encoding: .utf8)
                MissingCode.shared.show()
                return true
            }
            MissingCode.shared.dismiss()
            let args = try verse.arguments(raw)
            launcher.launch(vscode.appendingPathComponent("Contents/Resources/app/bin/code"),
                            args: args, response: response)
        } catch {
            mark("VSCode request failed: \(error)")
            try? "FAIL\n".write(to: response, atomically: true, encoding: .utf8)
        }

        return true
    }

    return false
}

// Directory events wake the queue. A short delay lets legacy Wine writers
// finish their non-atomic messages. Heartbeat checks also drain missed events.
let processIPC: @MainActor () -> Void = {
    guard !busy, let names = try? fm.contentsOfDirectory(atPath: ipc.path) else { return }
    if handleFinderRequest(names) || handleVSCodeRequest(names) { return }
    if let (id, body) = claim(names) { handle(id, body) }
}
let ipcFD = open(ipc.path, O_EVTONLY)
guard ipcFD >= 0 else { exit(1) }
let requests = DispatchSource.makeFileSystemObjectSource(fileDescriptor: ipcFD, eventMask: .write, queue: .main)
requests.setEventHandler {
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { processIPC() }
}
requests.setCancelHandler { close(ipcFD) }
requests.resume()
let timer = Timer(timeInterval: 1, repeats: true) { _ in
    MainActor.assumeIsolated {
        if busy { return }
        processIPC()
        let now = Date()
        let modified = (try? fm.attributesOfItem(atPath: uefnHeartbeatURL.path)[.modificationDate]) as? Date
        let live = modified.map { now.timeIntervalSince($0) >= -2 && now.timeIntervalSince($0) < 8 } ?? false
        if live {
            sawLiveUEFN = true
            uefnStaleSince = nil
        } else if sawLiveUEFN {
            if uefnStaleSince == nil { uefnStaleSince = now }
            if let stale = uefnStaleSince, now.timeIntervalSince(stale) > 8 {
                mark("resident exiting: UEFN heartbeat stopped")
                try? fm.removeItem(at: ready)
                app.terminate(nil)
                return
            }
        }
        if !live && now.timeIntervalSince(lastActivity) > 1800 {
            try? fm.removeItem(at: ready)
            app.terminate(nil)
        }
    }
}
RunLoop.main.add(timer, forMode: .common)
let heartbeat = Timer(timeInterval: 0.5, repeats: true) { _ in
    try? Date().description.write(to: ready, atomically: false, encoding: .utf8)
}
RunLoop.main.add(heartbeat, forMode: .common)
try? Date().description.write(to: ready, atomically: false, encoding: .utf8)
app.run()
try? fm.removeItem(at: ready)
flock(lockFD, LOCK_UN)
close(lockFD)


// MARK: - Native VS Code Integration

// A modeless alert keeps IPC responsive and coalesces repeated toolbar clicks.
@MainActor private final class MissingCode: NSObject {
    static let shared = MissingCode()
    static func locateNativeVSCode() -> URL? {
        #if BRIDGE_TEST
        if fm.fileExists(atPath: ipc.appendingPathComponent("simulate-missing").path) { return nil }
        #endif
        // Re-query Launch Services on every request, including after an installation.
        let id = "com.microsoft.VSCode"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { !$0.isTerminated }.compactMap { $0.bundleURL }
        let candidates = running + NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
            + [URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
               fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Visual Studio Code.app")]
        return candidates.first {
            fm.isExecutableFile(atPath: $0.appendingPathComponent("Contents/Resources/app/bin/code").path)
                && Bundle(url: $0)?.bundleIdentifier == id
        }
    }

    private var alert: NSAlert?

    func show() {
        if let current = alert {
            current.window.makeKeyAndOrderFront(nil)
            mark("VSCode missing alert reused")
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "Visual Studio Code is not installed"
        dialog.informativeText = "Install Visual Studio Code for macOS to edit Verse files."
        let download = dialog.addButton(withTitle: "Download Visual Studio Code")
        let cancel = dialog.addButton(withTitle: "Cancel")
        download.target = self
        download.action = #selector(openDownload)
        cancel.target = self
        cancel.action = #selector(dismiss)
        cancel.keyEquivalent = "\u{1b}"
        alert = dialog
        dialog.layout()
        dialog.window.center()
        NSApp.activate(ignoringOtherApps: true)
        dialog.window.makeKeyAndOrderFront(nil)
        mark("VSCode missing alert shown")
    }

    @objc func dismiss() {
        guard let current = alert else { return }
        current.window.orderOut(nil)
        alert = nil
        mark("VSCode missing alert dismissed")
    }

    @objc private func openDownload() {
        dismiss()
        if let page = URL(string: "https://code.visualstudio.com/download") {
            mark("VSCode download opened: \(NSWorkspace.shared.open(page))")
        }
    }
}
