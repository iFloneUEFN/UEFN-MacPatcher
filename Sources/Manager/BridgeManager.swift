import Foundation

struct Bottle: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

@MainActor final class BridgeManager: ObservableObject {
    @Published var bottles: [Bottle] = []
    @Published var selected: String = ""
    @Published var editorBridgeEnabled = true
    @Published var status = "Ready. Choose a CrossOver bottle."
    @Published var busy = false
    @Published var installed = false
    @Published var managedInstallation = false

    init() { refresh() }

    var bottle: Bottle? { bottles.first(where: { $0.id == selected }) }

    func refresh() {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles")
        let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        bottles = urls.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("drive_c").path) }
            .map(Bottle.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !bottles.contains(where: { $0.id == selected }) {
            selected = bottles.first(where: { $0.name == "Epic Games Store" })?.id ?? bottles.first?.id ?? ""
        }
        updateInstalled()
    }

    func updateInstalled() {
        installed = bottle.map { FileManager.default.fileExists(atPath: $0.url.appendingPathComponent("drive_c/editorbridge/EditorBridge.dll").path) } ?? false
        managedInstallation = bottle.map { selected in
            let backup = selected.url.appendingPathComponent("drive_c/editorbridge/installer-backup")
            return ["created", "taskbar.reg", "picker.reg"].allSatisfy {
                FileManager.default.fileExists(atPath: backup.appendingPathComponent($0).path)
            }
        } ?? false
    }

    var installationLabel: String {
        if !installed { return "Not installed" }
        return managedInstallation ? "Managed installation" : "Existing installation"
    }

    func perform(_ action: String) {
        guard let bottle else { status = "Select a bottle first."; return }
        guard !busy else { return }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("Scripts/bridge-install.sh"),
              FileManager.default.isExecutableFile(atPath: script.path) else {
            status = "Installer resources missing. Build using Scripts/build-all.sh."; return
        }
        busy = true
        status = "Running \(action)… Close UEFN before changing its DLL or registry."
        let path = bottle.url.path
        let enabled = editorBridgeEnabled
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path, action, path, enabled ? "1" : "0", enabled ? "1" : "0", enabled ? "1" : "0"]
            process.environment = ProcessInfo.processInfo.environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let message = String(data: output, encoding: .utf8) ?? "No output"
                await MainActor.run {
                    self.status = "Exit \(process.terminationStatus):\n" + String(message.suffix(9000))
                    self.busy = false
                    self.updateInstalled()
                }
            } catch {
                await MainActor.run { self.status = "Error: \(error)"; self.busy = false }
            }
        }
    }
}
