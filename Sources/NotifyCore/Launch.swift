// Resuming an ended Claude session, or starting a new one, from a notification button. A click
// must never run anything a caller could smuggle in: a checked session id or a directory Claude
// has already worked in, and nothing else.
import Foundation

public enum ClaudeHistory {
    public static func configDir(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let d = env["CLAUDE_CONFIG_DIR"], !d.isEmpty { return URL(fileURLWithPath: d) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }

    /// Session ids are UUIDs.
    public static func isSessionID(_ id: String) -> Bool { id.count == 36 && UUID(uuidString: id) != nil }

    static func safeDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return path.hasPrefix("/") && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Claude Code's folder name for a project directory: everything but letters and digits is "-".
    public static func projectKey(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// `path` in canonical form, when Claude Code has a session history for it.
    public static func knownDirectory(_ path: String, config: URL = configDir()) -> String? {
        let full = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        guard safeDirectory(full) else { return nil }
        let history = config.appendingPathComponent("projects/\(projectKey(full))").path
        return FileManager.default.fileExists(atPath: history) ? full : nil
    }

    /// The directory a saved session ran in, from its transcript; nil when there is none.
    public static func directory(ofSession id: String, config: URL = configDir()) -> String? {
        guard isSessionID(id) else { return nil }
        let projects = config.appendingPathComponent("projects")
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let file = projects.appendingPathComponent("\(folder)/\(id).jsonl")
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 1 << 18)) ?? Data()
            for line in head.split(separator: 0x0A) {
                guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let cwd = entry["cwd"] as? String else { continue }
                // The folder must be the one the transcript sits in: a session can cd elsewhere.
                if projectKey(cwd) == folder && safeDirectory(cwd) { return cwd }
            }
        }
        return nil
    }
}

public enum HostApp {
    /// The outermost .app an executable sits in (a helper inside VS Code belongs to VS Code).
    public static func bundlePath(of executable: String) -> String? {
        var path = ""
        for part in executable.split(separator: "/") {
            path += "/" + part
            if part.hasSuffix(".app") { return path }
        }
        return nil
    }
}
