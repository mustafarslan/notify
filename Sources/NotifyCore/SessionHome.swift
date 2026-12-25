// The app the asking session runs in, from its environment: with it, another app in front may be known
// not to be this session's, even a terminal app whose tabs Notify can't read.
import Foundation

public enum SessionHome: Equatable, Sendable {
    /// One of Aero's terminals, in any Aero build.
    case aero
    /// A terminal app, by bundle id.
    case terminal(String)

    /// Only an exact TERM_PROGRAM that one app sets. Not "vscode" (several apps set it): that, like any
    /// other or an unset one, is unknown.
    static let termPrograms = [
        "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2",
        "ghostty": "com.mitchellh.ghostty", "WezTerm": "com.github.wez.wezterm",
    ]

    /// Terminal apps that put their own TERM_PROGRAM (Aero: its variables) on their sessions. A session
    /// running in one would say so, which a session in kitty, Alacritty or a JetBrains IDE started from
    /// Terminal doesn't: it keeps Terminal's.
    static let selfMarking = Set(termPrograms.values).union(["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"])

    /// Could a session that names another home be running in `app` all the same?
    static func mayHideIn(_ app: String) -> Bool {
        Presence.isTerminal(app) && !selfMarking.contains(app) && !Aero.isAeroBundle(app)
    }

    /// Aero goes first: an Aero shell may carry another app's TERM_PROGRAM. A multiplexer (TMUX, STY) may
    /// carry the TERM_PROGRAM of a terminal it is no longer shown in: unknown.
    public static func app(env: [String: String] = ProcessInfo.processInfo.environment) -> SessionHome? {
        if Aero.inAeroTerminal(env) { return .aero }
        if isMultiplexed(env) { return nil }
        return env["TERM_PROGRAM"].flatMap { termPrograms[$0] }.map(SessionHome.terminal)
    }

    /// Under tmux or screen, whose panes have ttys of their own: never the tty of the tab they are shown in.
    public static func isMultiplexed(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        ["TMUX", "STY"].contains { !(env[$0] ?? "").isEmpty }
    }

    public func isApp(_ bundle: String) -> Bool {
        switch self {
        case .aero: return Aero.isAeroBundle(bundle)
        case .terminal(let id): return bundle == id
        }
    }
}

extension Presence {
    /// `terminalTab`: the tty of the selected tab of Terminal's front window, asked only when Terminal is in front.
    public init(locked: Bool, idleSeconds: Int, frontApp: String?, home: SessionHome?, tty: String?,
                multiplexed: Bool = false, terminalTab: () -> String?) {
        var watching: Bool? = nil
        var unsure: Bool? = nil
        if let home, let frontApp, !home.isApp(frontApp) {
            // Another app than the session's. The environment may be inherited, so for some apps that isn't sure.
            if SessionHome.mayHideIn(frontApp) { unsure = true } else { watching = false }
        } else if let tty, !tty.isEmpty {
            if frontApp == "com.apple.Terminal" {
                if multiplexed { unsure = true } else if let tab = terminalTab() { watching = tab == tty }
            } else if let frontApp, !Presence.isTerminal(frontApp) {
                watching = false
            }
        }
        self.init(locked: locked, idleSeconds: idleSeconds, frontApp: frontApp, watching: watching)
        // An Aero in front of an Aero session: its row may or may not be the one shown.
        if home == .aero, let frontApp, Aero.isAeroBundle(frontApp) { unsure = true }
        self.unsure = unsure
    }
}
