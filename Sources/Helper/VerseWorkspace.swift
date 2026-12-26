import Foundation
import CryptoKit

private typealias JSON = [String: Any]
private enum BridgeError: Error { case invalidPath, missingWorkspace, invalidMetadata, wrongProject }

/// One cache per original workspace and bottle. Only generated JSON is mirrored.
final class VerseWorkspace {
    let drive: URL
    let original: URL
    let cache: URL
    private var watches = [DispatchSourceFileSystemObject]()
    private var pending: DispatchWorkItem?
    private var roots = [URL]()
    private let files = FileManager.default

    init(drive: URL, original: URL, base: URL) {
        self.drive = drive
        self.original = original
        let key = SHA256.hash(data: Data(original.path.utf8)).map { String(format: "%02x", $0) }.joined()
        cache = base.appendingPathComponent(key)
    }

    static func translate(_ path: String, drive: URL, relativeTo parent: URL? = nil) throws -> URL {
        let p = path.replacingOccurrences(of: "\\", with: "/")
        guard !p.isEmpty, !p.contains("//"), !p.contains(where: { $0.isNewline }) else { throw BridgeError.invalidPath }
        let url: URL
        if p.range(of: "^[a-zA-Z]:/", options: .regularExpression) != nil {
            let letter = p.prefix(1).lowercased()
            let root = letter == "c" ? drive : drive.deletingLastPathComponent()
                .appendingPathComponent("dosdevices/\(letter):").resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: root.path),
                  !p.split(separator: "/").contains("..") else { throw BridgeError.invalidPath }
            url = root.appendingPathComponent(String(p.dropFirst(3)))
        } else if let parent = parent, !p.contains(":") {
            url = URL(fileURLWithPath: p, relativeTo: parent)
        } else { throw BridgeError.invalidPath }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func read(_ url: URL) throws -> JSON {
        guard let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSON else {
            throw BridgeError.invalidMetadata
        }
        return obj
    }

    private func write(_ obj: JSON, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if (try? Data(contentsOf: url)) == data { return }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func watch(_ url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.schedule() }
        watches.append(source)
        source.resume()
    }

    private func schedule(_ attempts: Int = 4) {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            do { _ = try self.refresh() }
            catch {
                if attempts > 0 { self.schedule(attempts - 1) }
                else { mark("Verse refresh failed: \(error)") }
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: item)
    }

    deinit { watches.forEach { $0.cancel() } }

    func contains(_ file: URL) -> Bool { roots.contains { file.path.hasPrefix($0.path + "/") } }

    func refresh() throws -> URL {
        watches.forEach { $0.cancel() }
        watches.removeAll()
        let parent = original.deletingLastPathComponent()
        watch(parent)
        watch(original)
        var workspace = try read(original)
        guard var folders = workspace["folders"] as? [JSON] else { throw BridgeError.invalidMetadata }
        var paths = [URL]()
        var count = 0
        for i in folders.indices {
            guard let path = folders[i]["path"] as? String else { continue }
            let folder = try Self.translate(path, drive: drive, relativeTo: parent)
            paths.append(folder)
            folders[i]["path"] = folder.path
            guard folder.lastPathComponent.lowercased() == "vproject" else { continue }
            watch(folder.deletingLastPathComponent())
            watch(folder)
            let dest = cache.appendingPathComponent("metadata-\(i)")
            let inputs = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "vproject" }
            guard !inputs.isEmpty else { throw BridgeError.invalidMetadata }
            for input in inputs {
                watch(input)
                var project = try read(input)
                guard var packages = project["packages"] as? [JSON], !packages.isEmpty else { throw BridgeError.invalidMetadata }
                for j in packages.indices {
                    guard var desc = packages[j]["desc"] as? JSON, let path = desc["dirPath"] as? String else {
                        throw BridgeError.invalidMetadata
                    }
                    desc["dirPath"] = try Self.translate(path, drive: drive, relativeTo: folder).path
                    packages[j]["desc"] = desc
                }
                project["packages"] = packages
                try write(project, to: dest.appendingPathComponent(input.lastPathComponent))
                count += 1
            }
            for old in try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
                where old.pathExtension == "vproject" && !inputs.contains(where: { $0.lastPathComponent == old.lastPathComponent }) {
                try files.removeItem(at: old)
            }
            folders[i]["path"] = dest.path
        }
        guard count > 0 else { throw BridgeError.invalidMetadata }
        roots = paths
        workspace["folders"] = folders
        var settings = workspace["settings"] as? JSON ?? [:]
        settings["verse.serverPath"] = ""
        settings["verse.useRelease"] = true
        settings["editor.semanticHighlighting.enabled"] = true
        workspace["settings"] = settings
        let output = cache.appendingPathComponent(original.lastPathComponent)
        try write(workspace, to: output)
        try write(["original": original.path], to: cache.appendingPathComponent("origin.json"))
        return output
    }
}

final class VerseRouter {
    let drive: URL
    let base: URL
    private var sessions = [String: VerseWorkspace]()

    init(drive: URL, base: URL) {
        self.drive = drive
        self.base = base
        for dir in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("origin.json")),
                  let path = (try? JSONDecoder().decode([String:String].self, from: data))?["original"],
                  path.hasSuffix(".code-workspace") else { continue }
            let session = VerseWorkspace(drive: drive, original: URL(fileURLWithPath: path), base: base)
            if session.cache.lastPathComponent == dir.lastPathComponent { sessions[path] = session; _ = try? session.refresh() }
        }
    }

    func arguments(_ raw: String) throws -> [String] {
        var workspace: URL?, file: URL?, location = ""
        for arg in raw.split(whereSeparator: { $0.isNewline }).map(String.init) {
            if arg.lowercased().hasSuffix(".code-workspace") {
                workspace = try VerseWorkspace.translate(arg, drive: drive)
            } else if let suffix = arg.range(of: #"(?i)\.verse(:[0-9]+){0,2}$"#, options: .regularExpression) {
                let end = arg.index(suffix.lowerBound, offsetBy: 6)
                file = try VerseWorkspace.translate(String(arg[..<end]), drive: drive)
                location = String(arg[end...])
            }
        }
        if workspace == nil, let file = file {
            var dir = file.deletingLastPathComponent()
            while dir.path != "/" {
                let candidate = dir.appendingPathComponent(dir.lastPathComponent + ".code-workspace")
                if FileManager.default.fileExists(atPath: candidate.path) { workspace = candidate; break }
                dir.deleteLastPathComponent()
            }
            if workspace == nil {
                let matches = sessions.values.filter { $0.contains(file) }
                if matches.count == 1 { workspace = matches.first?.original }
            }
        }
        guard let original = workspace else { throw BridgeError.missingWorkspace }
        let session = sessions[original.path] ?? VerseWorkspace(drive: drive, original: original, base: base)
        sessions[original.path] = session
        var args = [try session.refresh().path]
        if let file = file {
            guard session.contains(file) else { throw BridgeError.wrongProject }
            args += ["--goto", file.path + location]
        }
        return args
    }
}
