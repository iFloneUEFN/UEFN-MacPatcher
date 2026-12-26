import Foundation

struct Bottle: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

@MainActor final class BridgeManager: ObservableObject {
    @Published var bottles: [Bottle] = []
    @Published var selected: String = ""
    @Published var editorBridgeEnabled = false
    @Published var uiFixesEnabled = false
    @Published var uiFixesInstalled = false
    @Published var taaEnabled = false
    private var taaInstalled = false
    var performanceChanged: Bool {
        performanceEnabled != performanceInstalled || (performanceEnabled && taaEnabled != taaInstalled)
    }
    @Published var performanceEnabled = false
    @Published private(set) var performanceInstalled = false
    @Published var urcEnabled = false
    @Published private(set) var urcInstalled = false
    @Published private(set) var urcSupported = false
    @Published private(set) var runtimeVersion = "Unknown"
    @Published var forceURC = false
    @Published var uiFixesConflict = false
    @Published var status = "Ready. Choose a CrossOver bottle."
    @Published var busy = false
    @Published var installed = false
    @Published var managedInstallation = false

    private let base: URL
    private let resources: URL

    init(base: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles"),
         resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
        self.base = base
        self.resources = resources
        refresh()
    }

    var bottle: Bottle? { bottles.first(where: { $0.id == selected }) }


    var canSelectURC: Bool {
        !uiFixesConflict && (urcInstalled || urcSupported || forceURC)
    }

    var urcAvailability: String {
        if uiFixesConflict { return "Check installation folder" }
        if urcEnabled != urcInstalled { return urcEnabled ? "Will install" : "Will remove" }
        if urcInstalled { return "Installed" }
        if forceURC { return "Override active" }
        return urcSupported ? "Off" : "Requires CrossOver 26.3.0 or earlier"
    }

    private func checkRuntime() {
        runtimeVersion = "Unknown"
        urcSupported = false
        guard let bottle else { return }
        let query = Command(script: "bridge-install.sh", arguments: ["urc-status", bottle.id])
        let (ok, log) = Self.run([query], in: resources.appendingPathComponent("Scripts"))
        guard ok, let row = log.split(separator: "\n").last else { return }
        let values = row.split(separator: " ")
        guard values.count == 2 else { return }
        urcSupported = values[0] == "1"
        runtimeVersion = String(values[1])
    }

    var fixesAvailability: String {
        if uiFixesConflict { return "Check installation folder" }
        if uiFixesEnabled != uiFixesInstalled { return uiFixesEnabled ? "Will install" : "Will remove" }
        return uiFixesInstalled ? "Automatic startup" : "Off"
    }

    func refresh() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        bottles = urls.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("drive_c").path) }
            .map(Bottle.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !bottles.contains(where: { $0.id == selected }) {
            selected = bottles.first(where: { $0.name == "Epic Games Store" })?.id ?? bottles.first?.id ?? ""
        }
        updateInstalled()
    }

    func updateInstalled(resetStatus: Bool = true) {
        if resetStatus {
            status = "Ready."
            forceURC = false
        }
        checkRuntime()
        let folder = bottle?.url.appendingPathComponent("drive_c/EditorUIFixes")
        func hasModule(_ name: String) -> Bool {
            guard let folder else { return false }
            return [name, "EditorLoader.dll", "installed", "taskbar.reg"].allSatisfy {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
        }
        uiFixesInstalled = hasModule("EditorUIFixes.dll")
        urcInstalled = hasModule("editorurcfix.dll")
        performanceInstalled = hasModule("EditorPerformance.dll")
        performanceEnabled = performanceInstalled
        taaInstalled = performanceInstalled && hasModule("EditorPerformance.taa")
        taaEnabled = taaInstalled
        urcEnabled = urcInstalled
        let previousVersion = folder.map { root in
            ["instance", "sha256", "EditorUIFixes.dll"].allSatisfy {
                FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
            }
        } ?? false
        uiFixesConflict = !previousVersion && !performanceInstalled && !urcInstalled && !uiFixesInstalled && (folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        uiFixesEnabled = uiFixesInstalled
        installed = bottle.map { FileManager.default.fileExists(atPath: $0.url.appendingPathComponent("drive_c/editorbridge/EditorBridge.dll").path) } ?? false
        managedInstallation = bottle.map { selected in
            let backup = selected.url.appendingPathComponent("drive_c/editorbridge/installer-backup")
            return ["created", "taskbar.reg", "picker.reg", "installation-complete"].allSatisfy {
                FileManager.default.fileExists(atPath: backup.appendingPathComponent($0).path)
            }
        } ?? false
        editorBridgeEnabled = installed
    }

    var installationLabel: String {
        if editorBridgeEnabled != installed { return editorBridgeEnabled ? "Will install" : "Will remove" }
        if !installed { return "Not installed" }
        return managedInstallation ? "Managed installation" : "Existing installation"
    }

    enum Action { case apply, rollback, reinstallBridge, reinstallUIFixes, reinstallPerformance }

    var hasChanges: Bool {
        performanceChanged || editorBridgeEnabled != installed || uiFixesEnabled != uiFixesInstalled || urcEnabled != urcInstalled
    }

    var applyTitle: String {
        let count = [editorBridgeEnabled, uiFixesEnabled, urcEnabled, performanceEnabled].filter { $0 }.count
        let removing = [installed, uiFixesInstalled, urcInstalled, performanceInstalled].filter { $0 }.count
        return count > 1 || (count == 0 && removing > 1) ? "Apply Patches" : "Apply Patch"
    }

    struct Command: Sendable {
        let script: String
        let arguments: [String]
    }

    func commands(for action: Action, bottle: Bottle) -> [Command] {
        let path = bottle.id
        func fixes(_ operation: String) -> Command {
            Command(script: "bridge-install.sh", arguments: ["ui-" + operation, path])
        }
        func performance(_ enable: Bool) -> Command {
            Command(script: "bridge-install.sh", arguments: [enable ? (taaEnabled ? "perf-taa-on" : "perf-on") : "perf-off", path])
        }
        func urc(_ enable: Bool) -> Command {
            let on = forceURC && !urcSupported ? "urc-force-on" : "urc-on"
            return Command(script: "bridge-install.sh", arguments: [enable ? on : "urc-off", path])
        }
        func bridge(_ operation: String) -> Command {
            Command(script: "bridge-install.sh", arguments: [operation, path, "1", "1", "1"])
        }
        switch action {
        case .reinstallPerformance:
            guard performanceInstalled && !uiFixesConflict && !hasChanges else { return [] }
            return [performance(true)]
        case .reinstallUIFixes:
            guard uiFixesInstalled && !uiFixesConflict && !hasChanges else { return [] }
            return [fixes("on")]
        case .reinstallBridge: return [bridge("install")]
        case .apply:
            var result: [Command] = []
            if editorBridgeEnabled != installed {
                guard editorBridgeEnabled || managedInstallation else { return [] }
                result.append(bridge(editorBridgeEnabled ? "install" : "uninstall"))
            }
            if uiFixesEnabled != uiFixesInstalled {
                guard !uiFixesConflict else { return [] }
                result.append(fixes(uiFixesEnabled ? "on" : "off"))
            }
            if performanceChanged {
                guard !uiFixesConflict else { return [] }
                result.append(performance(performanceEnabled))
            }
            if urcEnabled != urcInstalled {
                guard canSelectURC else { return [] }
                result.append(urc(urcEnabled))
            }
            return result
        case .rollback:
            var result: [Command] = []
            if managedInstallation { result.append(bridge("uninstall")) }
            if uiFixesInstalled { result.append(fixes("off")) }
            if performanceInstalled { result.append(performance(false)) }
            if urcInstalled { result.append(urc(false)) }
            return result
        }
    }

    nonisolated private static func run(_ commands: [Command], in scripts: URL) -> (Bool, String) {
        var log = ""
        for command in commands {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [scripts.appendingPathComponent(command.script).path] + command.arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            log += "\(command.script) \(command.arguments.first ?? "")\n"
            do {
                try process.run()
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                log += String(decoding: output, as: UTF8.self)
                guard process.terminationStatus == 0 else { return (false, log) }
            } catch { return (false, log + error.localizedDescription) }
        }
        return (true, log)
    }

    func perform(_ action: Action) {
        guard let bottle, !busy else { return }
        let steps = commands(for: action, bottle: bottle)
        guard !steps.isEmpty else { return }
        busy = true
        let requested = (editorBridgeEnabled, uiFixesEnabled, urcEnabled, performanceEnabled, taaEnabled)
        let previous = (installed, uiFixesInstalled, urcInstalled, performanceInstalled, taaInstalled)
        status = "Working…"
        let scripts = resources.appendingPathComponent("Scripts")
        Task {
            let (ok, log) = await Task.detached { Self.run(steps, in: scripts) }.value
            updateInstalled(resetStatus: false)
            var summary = "Changes applied."
            if !ok {
                summary = previous == (installed, uiFixesInstalled, urcInstalled, performanceInstalled, taaInstalled)
                    ? "Action failed. See console." : "Partially applied. See console."
                if case .apply = action {
                    (editorBridgeEnabled, uiFixesEnabled, urcEnabled, performanceEnabled, taaEnabled) = requested
                }
            }
            status = summary + "\n" + log.suffix(9000)
            busy = false
        }
    }
}
