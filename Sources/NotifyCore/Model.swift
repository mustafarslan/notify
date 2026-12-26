import Foundation

/// The API version printed by `notify --version`. Scripts check for "(api 1)" before they rely on
/// the flags and the JSON answer below.
public let notifyAPIVersion = 1
public let notifyVersion = "0.8.3"
/// The app's bundle id. macOS keys permission, style and the login item to it: never change it.
public let notifyBundleID = "me.mustafarslan.notify"
/// Ids earlier builds used: their agent is still replaced on update.
public let notifyLegacyBundleIDs = ["com.example.notify"]

/// One notification to show.
public struct NoticeRequest: Codable, Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var message: String
    /// Buttons, in order. macOS shows them under the notification's Options menu.
    public var actions: [String]
    /// When set, the notification gets a Reply field with this placeholder.
    public var replyPlaceholder: String?
    /// Kept for alerter compatibility. macOS labels the dismiss button itself ("Close").
    public var closeLabel: String?
    /// Seconds before the notification is taken away and the answer is `timeout`. 0 = never.
    public var timeout: Int
    /// A notification with the same group replaces the one before it.
    public var group: String?
    public var sound: Bool
    /// Show it only when no other exclusive notification is on screen; otherwise it waits.
    public var exclusive: Bool
    /// A picture (PNG/JPEG/GIF path) shown as the notification's thumbnail, on the right.
    public var imagePath: String?
    /// Who the notice is from: a plugin, skill, mod or agent. With the communication-notification
    /// permission (a Developer ID build) macOS shows the sender's name and image on the left of
    /// the notification instead of Notify's; without it, the name is the title's prefix and the
    /// image the thumbnail.
    public var senderName: String?
    public var senderImagePath: String?
    /// A named sound instead of the default one (a system sound such as "Glass", or a file in
    /// ~/Library/Sounds). Only used when `sound` is on.
    public var soundName: String?
    /// How strongly it interrupts: passive (no sound, no screen wake), active (default), or
    /// timeSensitive (breaks through Focus; needs a Developer ID build with that permission,
    /// otherwise it is shown as active).
    public var level: String?
    /// A multi-select: the button labelled Ask.chooseLabel opens a panel with these as checkboxes.
    public var choices: [String]?
    /// The question itself, without the numbered list, for the panel.
    public var prompt: String?
    /// Buttons that only work on an unlocked Mac.
    public var protected: [String]?

    public static let levels = ["passive", "active", "timeSensitive"]

    public init(title: String = "notify", subtitle: String? = nil, message: String = "", actions: [String] = [],
                replyPlaceholder: String? = nil, closeLabel: String? = nil, timeout: Int = 0,
                group: String? = nil, sound: Bool = false, exclusive: Bool = false, imagePath: String? = nil,
                senderName: String? = nil, senderImagePath: String? = nil, soundName: String? = nil,
                level: String? = nil) {
        self.soundName = soundName
        self.level = level
        self.imagePath = imagePath
        self.senderName = senderName
        self.senderImagePath = senderImagePath
        self.title = title
        self.subtitle = subtitle
        self.message = message
        self.actions = actions
        self.replyPlaceholder = replyPlaceholder
        self.closeLabel = closeLabel
        self.timeout = timeout
        self.group = group
        self.sound = sound
        self.exclusive = exclusive
    }

    /// Whether the person can answer it: buttons or a reply field.
    public var isQuestion: Bool { !actions.isEmpty || replyPlaceholder != nil }
}

/// How the notification ended. The field names and values match alerter's `--json` output, so
/// scripts written for alerter read it unchanged.
public struct NoticeResult: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case actionClicked, replied, closed, timeout, contentsClicked, removed, error
        /// picked in the multi-select panel: `indices`, and `activationValue` for "Other"
        case chosen
    }

    public var activationType: Kind
    public var activationValue: String?
    public var activationValueIndex: Int?
    public var error: String?
    public var indices: [Int]?

    public init(_ kind: Kind, value: String? = nil, index: Int? = nil, error: String? = nil, indices: [Int]? = nil) {
        self.indices = indices
        activationType = kind
        activationValue = value
        activationValueIndex = index
        self.error = error
    }
}

/// Agent health, for `notify doctor`.
public struct AgentStatus: Codable, Equatable, Sendable {
    /// notDetermined, denied, authorized, provisional, ephemeral
    public var authorization: String
    /// none, banner, alert. Only "alert" keeps a notification on screen until it's answered.
    public var alertStyle: String
    public var version: String
    public var api: Int
    public var showing: Int
    public var waiting: Int
    /// Registered as a login item (SMAppService), so the agent is there after a restart.
    public var startsAtLogin: Bool
    /// Signed with the communication-notification permission: senders show on the left.
    public var senderStyle: Bool

    public init(authorization: String, alertStyle: String, version: String = notifyVersion,
                api: Int = notifyAPIVersion, showing: Int = 0, waiting: Int = 0, startsAtLogin: Bool = false,
                senderStyle: Bool = false) {
        self.startsAtLogin = startsAtLogin
        self.senderStyle = senderStyle
        self.authorization = authorization
        self.alertStyle = alertStyle
        self.version = version
        self.api = api
        self.showing = showing
        self.waiting = waiting
    }

    /// Fields added after api 1 shipped are optional on the wire, so a newer command still reads
    /// an older running agent's status (and then replaces it) instead of failing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        authorization = try c.decode(String.self, forKey: .authorization)
        alertStyle = try c.decode(String.self, forKey: .alertStyle)
        version = try c.decode(String.self, forKey: .version)
        api = try c.decodeIfPresent(Int.self, forKey: .api) ?? 1
        showing = try c.decodeIfPresent(Int.self, forKey: .showing) ?? 0
        waiting = try c.decodeIfPresent(Int.self, forKey: .waiting) ?? 0
        startsAtLogin = try c.decodeIfPresent(Bool.self, forKey: .startsAtLogin) ?? false
        senderStyle = try c.decodeIfPresent(Bool.self, forKey: .senderStyle) ?? false
    }
}

/// One line from the command to the agent.
public enum WireRequest: Codable, Equatable, Sendable {
    case post(NoticeRequest)
    case remove(group: String)
    case status
    case requestPermission
    /// Bring up the setup window of an agent that's already running.
    case showSetup
    /// Quit (the command found an agent from another version, e.g. after `brew upgrade`).
    case quit
}

/// One line from the agent back to the command.
public enum WireReply: Codable, Equatable, Sendable {
    case result(NoticeResult)
    case removed(count: Int)
    case status(AgentStatus)
}

public enum Wire {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }
}

public enum Paths {
    /// ~/Library/Application Support/notify — the agent's socket lives here.
    public static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("notify", isDirectory: true)
    }

    public static var socket: URL {
        if let override = ProcessInfo.processInfo.environment["NOTIFY_SOCKET"] {
            return URL(fileURLWithPath: override)
        }
        return supportDir.appendingPathComponent("agent.sock")
    }
}
