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

    /// `path` in canonical form, when a saved session ran there. The folder name alone isn't
    /// proof: "a/b", "a-b" and "a_b" share one.
    public static func knownDirectory(_ path: String, config: URL = configDir()) -> String? {
        guard path.hasPrefix("/") || path.hasPrefix("~/") else { return nil }
        let full = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        guard safeDirectory(full) else { return nil }
        let folder = config.appendingPathComponent("projects/\(projectKey(full))")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let ran = names.contains { $0.hasSuffix(".jsonl") && directories(in: folder.appendingPathComponent($0)).contains(full) }
        return ran ? full : nil
    }

    /// The working directories named at the start of a transcript.
    private static func directories(in transcript: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return [] }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1 << 18)) ?? Data()
        return head.split(separator: 0x0A).compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])?["cwd"] as? String
        }
    }

    /// The directory a saved session ran in, from its transcript; nil when there is none.
    public static func directory(ofSession id: String, config: URL = configDir()) -> String? {
        guard isSessionID(id) else { return nil }
        let projects = config.appendingPathComponent("projects")
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] {
            // The folder must be the one the transcript sits in: a session can cd elsewhere.
            if let cwd = directories(in: projects.appendingPathComponent("\(folder)/\(id).jsonl"))
                .first(where: { projectKey($0) == folder && safeDirectory($0) }) { return cwd }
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
