// Where the person is, for an approval banner that holds Claude's own prompt back while it waits:
// holding only makes sense when they are at the Mac but not looking at that session's terminal.
import Foundation

public struct Presence: Codable, Equatable, Sendable {
    /// The screen is locked, or this user's session isn't on the console.
    public var locked: Bool
    /// Seconds since the last keyboard or mouse input.
    public var idleSeconds: Int
    /// The frontmost app's bundle id.
    public var frontApp: String?
    /// Is the asking session's terminal tab the one in front? nil: can't tell (no tty given, or a
    /// terminal app whose tabs Notify can't read).
    public var watching: Bool?
    /// The verdict is `watching` only in case, and the person may not be looking at this session: the
    /// app in front isn't the one its environment names, or it is an Aero in front of an Aero session
    /// (Notify can't see rows), or the session is in a multiplexer. A notice that holds nothing back
    /// should still be posted. nil otherwise.
    public var unsure: Bool?

    public init(locked: Bool, idleSeconds: Int, frontApp: String?, watching: Bool?) {
        self.locked = locked; self.idleSeconds = idleSeconds; self.frontApp = frontApp; self.watching = watching
    }

    /// Terminal apps: when one of them is in front and Notify can't read its tabs, assume the person
    /// is at a terminal, maybe this session's, and don't hold its prompt back.
    public static let terminalApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.github.wez.wezterm",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "co.zeit.hyper",
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed", "com.exafunction.windsurf",
    ]
    /// Apps with a built-in terminal whose ids vary by product (JetBrains IDEs). Aero, every id
    /// and build, is recognised by Aero.isAeroBundle.
    public static let terminalAppPrefixes = ["com.jetbrains."]

    public static func isTerminal(_ app: String) -> Bool {
        terminalApps.contains(app) || terminalAppPrefixes.contains { app.hasPrefix($0) } || Aero.isAeroBundle(app)
    }

    public enum Verdict: String, Codable, Sendable {
        /// Locked or away: no one can answer a banner now; let Claude's prompt show (the reminder
        /// waits in Notification Center).
        case away
        /// Looking at this session's terminal, or at a terminal Notify can't see into: no hold.
        case watching
        /// At the Mac, elsewhere: the banner can ask, holding the prompt back for a short while.
        case elsewhere
    }

    /// What `notify presence` prints.
    public var json: [String: Any] {
        var obj: [String: Any] = ["locked": locked, "idleSeconds": idleSeconds, "verdict": verdict.rawValue]
        if let frontApp { obj["frontApp"] = frontApp }
        if let watching { obj["watching"] = watching }
        if let unsure { obj["unsure"] = unsure }
        return obj
    }

    public var verdict: Verdict {
        if locked { return .away }
        if watching == true { return .watching }
        if watching == nil, let app = frontApp, Self.isTerminal(app) { return .watching }
        return .elsewhere
    }
}
