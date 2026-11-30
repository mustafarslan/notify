import Foundation

/// Caller profiles: a plugin, skill or agent keeps its look in one file and passes `--profile ID`
/// (or "profile" in a notify ask request) instead of repeating it on every call.
///
///   ~/.config/notify/profiles/<id>.json
///   {"sender": {"name": "pr-pulse", "image": "~/logo.png"}, "sound": "Glass",
///    "level": "active", "timeout": 300}
///
/// Anything the call states itself wins over the profile.
public struct Profile: Codable, Equatable, Sendable {
    public struct Sender: Codable, Equatable, Sendable {
        public var name: String?
        public var image: String?
    }
    public var sender: Sender?
    /// true/false, or a sound name
    public var sound: SoundSetting?
    public var level: String?
    public var timeout: Int?
}

/// `"sound": true | false | "Glass"` in JSON.
public enum SoundSetting: Codable, Equatable, Sendable {
    case on(Bool)
    case named(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .on(b); return }
        self = .named(try c.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .on(let b): try c.encode(b)
        case .named(let n): try c.encode(n)
        }
    }

    public var enabled: Bool { if case .on(let b) = self { return b }; return true }
    public var name: String? { if case .named(let n) = self { return n }; return nil }
}

public enum Profiles {
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 40 && id.first != "-"
            && id.allSatisfy { ($0.isLowercase && $0.isASCII) || $0.isNumber || $0 == "-" }
    }

    public static var dir: URL {
        if let d = ProcessInfo.processInfo.environment["NOTIFY_PROFILES"] { return URL(fileURLWithPath: d) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/notify/profiles")
    }

    public static func load(_ id: String) throws -> Profile {
        guard isValidID(id) else { throw ArgumentError("profile ids are lowercase letters, digits and dashes (got \"\(id)\")") }
        let url = dir.appendingPathComponent("\(id).json")
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw ArgumentError("no profile \(id) (expected \(url.path))")
        }
        do { return try JSONDecoder().decode(Profile.self, from: data) } catch {
            throw ArgumentError("profile \(id) isn't valid: \(error)")
        }
    }

    /// Fills what the call left unset. `explicit` holds the flags the call used.
    public static func apply(_ id: String, to req: NoticeRequest, explicit: Set<String>) throws -> NoticeRequest {
        let p = try load(id)
        var r = req
        if !explicit.contains("--sender-name"), let n = p.sender?.name { r.senderName = n }
        if !explicit.contains("--sender-image"), let i = p.sender?.image { r.senderImagePath = i }
        if !explicit.contains("--sound") && !explicit.contains("-sound"), let s = p.sound {
            r.sound = s.enabled
            r.soundName = s.name
        }
        if !explicit.contains("--level"), let l = p.level, NoticeRequest.levels.contains(l) {
            if !(l == "passive" && r.isQuestion) { r.level = l }
        }
        if !explicit.contains("--timeout") && !explicit.contains("-timeout"), let t = p.timeout { r.timeout = t }
        return r
    }
}
