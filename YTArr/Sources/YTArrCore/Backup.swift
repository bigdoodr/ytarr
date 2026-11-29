import Foundation

/// Backup and restore of everything YTArr keeps: state.json (sources, profiles, settings, history),
/// the download archives and the browse catalogs. Uses macOS's own `ditto` for the zip, so no extra dependencies.
/// The yt-dlp binary is not included (it reinstalls itself). Note that state.json holds media-server keys.
public enum Backup {
    public enum BackupError: Error, LocalizedError {
        case failed(String)
        public var errorDescription: String? { if case .failed(let m) = self { return m }; return nil }
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err; p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw BackupError.failed("\(tool) failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ytarr-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A zip of the current data, as bytes.
    public static func export() throws -> Data {
        let fm = FileManager.default
        let tmp = try tempDir()
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("YTArr-backup", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.copyItem(at: AppPaths.stateFile, to: root.appendingPathComponent("state.json"))
        try fm.copyItem(at: AppPaths.archives, to: root.appendingPathComponent("archives"))
        try fm.copyItem(at: AppPaths.catalogs, to: root.appendingPathComponent("catalogs"))
        let zip = tmp.appendingPathComponent("backup.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", root.path, zip.path])
        return try Data(contentsOf: zip)
    }

    /// Unpacks a backup zip and puts its files in place. The old state.json is kept next to it as `state.json.before-restore`.
    /// The caller then asks the Store to reload.
    public static func restore(zipPath: String) throws {
        let fm = FileManager.default
        let path = AppPaths.expand(zipPath.trimmingCharacters(in: .whitespacesAndNewlines))
        guard fm.fileExists(atPath: path) else { throw BackupError.failed("No file at \(path)") }
        let tmp = try tempDir()
        defer { try? fm.removeItem(at: tmp) }
        try run("/usr/bin/ditto", ["-x", "-k", path, tmp.path])
        // The zip holds one folder (YTArr-backup); accept the files directly in the zip root too.
        var root = tmp
        if !fm.fileExists(atPath: tmp.appendingPathComponent("state.json").path) {
            let sub = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
            guard let d = sub.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("state.json").path) }) else {
                throw BackupError.failed("That zip doesn't look like a YTArr backup (no state.json inside).")
            }
            root = d
        }
        let stateData = try Data(contentsOf: root.appendingPathComponent("state.json"))
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard (try? dec.decode(Store.State.self, from: stateData)) != nil else {
            throw BackupError.failed("The state.json in that backup can't be read.")
        }
        // Keep the current state in case this was a mistake.
        let before = AppPaths.stateFile.appendingPathExtension("before-restore")
        try? fm.removeItem(at: before)
        try? fm.copyItem(at: AppPaths.stateFile, to: before)
        try stateData.write(to: AppPaths.stateFile, options: .atomic)
        for (name, dest) in [("archives", AppPaths.archives), ("catalogs", AppPaths.catalogs)] {
            let src = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: src, to: dest)
        }
    }
}
