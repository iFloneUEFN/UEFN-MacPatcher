import AppKit

/// Serialize CLI invocations so startup and VSIX installation cannot race.
final class VerseLauncher {
    private let queue = DispatchQueue(label: "org.editorbridge.code")
    private let drive: URL
    private let profile: [String]
    private var prepared: URL?
    private var lastWorkspace: String?
    private var lastProcess: pid_t?

    private func runningCode(_ cli: URL) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.VSCode").first {
            !$0.isTerminated && $0.bundleURL?.appendingPathComponent("Contents/Resources/app/bin/code").path == cli.path
        }
    }

    init(drive: URL, profile: [String] = []) {
        self.drive = drive
        self.profile = profile
    }

    private func run(_ tool: URL, _ args: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }

    private func bundledVerse() -> URL? {
        var roots = [URL]()
        let fm = FileManager.default
        let manifests = drive.appendingPathComponent("ProgramData/Epic/EpicGamesLauncher/Data/Manifests")
        let entries = (try? fm.contentsOfDirectory(at: manifests, includingPropertiesForKeys: nil)) ?? []
        for item in entries where item.pathExtension == "item" {
            guard let data = try? Data(contentsOf: item),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
                  let path = json["InstallLocation"] as? String,
                  let root = try? VerseWorkspace.translate(path, drive: drive) else { continue }
            roots.append(root)
        }
        roots.append(drive.appendingPathComponent("Program Files/Epic Games/Fortnite"))
        for root in roots {
            let editor = root.appendingPathComponent("FortniteGame/Binaries/Win64/UnrealEditorFortnite-Win64-Shipping.exe")
            let vsix = root.appendingPathComponent("VSCode/Verse.vsix")
            if fm.fileExists(atPath: editor.path), fm.isReadableFile(atPath: vsix.path) { return vsix }
        }
        return nil
    }

    func prepare(_ cli: URL) throws {
        if prepared == cli { return }
        let (status, list) = try run(cli, profile + ["--list-extensions"])
        guard status == 0 else { throw SetupError.listFailed }
        if !list.lowercased().split(whereSeparator: { $0.isNewline }).contains("epicgames.verse") {
            guard let vsix = bundledVerse() else { throw SetupError.noVersePackage }
            let (_, manifest) = try run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", vsix.path, "extension/package.json"])
            guard let json = try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? [String:Any],
                  json["publisher"] as? String == "epicgames", json["name"] as? String == "verse" else {
                throw SetupError.invalidPackage
            }
            let (code, _) = try run(cli, profile + ["--install-extension", vsix.path])
            guard code == 0 else { throw SetupError.installFailed }
            mark("Installed epicgames.verse from UEFN")
        }
        prepared = cli
    }

    private enum SetupError: Error { case listFailed, noVersePackage, invalidPackage, installFailed }

    func launch(_ cli: URL, args: [String], response: URL) {
        queue.async { [self] in
            do { try prepare(cli) }
            catch { mark("Verse extension setup failed: \(error)") }
            // Repeated toolbar clicks can go directly to the same Code process.
            // Keep the CLI for project switches and exact file:line:column jumps.
            if profile.isEmpty, args.count == 1, args[0] == lastWorkspace,
               let app = runningCode(cli), app.processIdentifier == lastProcess,
               let bundle = app.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = false
                config.activates = true
                NSWorkspace.shared.open([URL(fileURLWithPath: args[0])],
                                        withApplicationAt: bundle, configuration: config) { opened, error in
                    let result = error == nil && opened != nil ? "OK" : "FAIL"
                    mark("VSCode reuse \(result) pid=\(opened?.processIdentifier ?? 0)")
                    try? (result + "\n").write(to: response, atomically: true, encoding: .utf8)
                }
                return
            }
            let process = Process()
            process.executableURL = cli
            process.arguments = profile + ["--reuse-window"] + args
            var result = "FAIL"
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    lastWorkspace = args.first
                    lastProcess = runningCode(cli)?.processIdentifier
                    result = "OK"
                }
            } catch { mark("Code launch failed: \(error)") }
            mark("VSCode \(result) \(args)")
            try? (result + "\n").write(to: response, atomically: true, encoding: .utf8)
        }
    }
}
