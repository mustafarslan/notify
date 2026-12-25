// The app the asking session runs in, from its environment: with it, another terminal app in front is
// known not to be this session's, even one whose tabs Notify can't read.
import Foundation

public enum SessionHome: Equatable, Sendable {
    /// One of Aero's terminals, in any Aero build.
    case aero
    /// A terminal app, by bundle id.
    case terminal(String)

    /// Only an exact TERM_PROGRAM that one app sets. Not tmux (it may be shown anywhere) or "vscode"
    /// (several apps set it): those, like an unset one, are unknown.
    static let termPrograms = [
        "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2",
        "ghostty": "com.mitchellh.ghostty", "WezTerm": "com.github.wez.wezterm",
    ]

    /// Aero goes first: an Aero shell may carry another app's TERM_PROGRAM.
    public static func app(env: [String: String] = ProcessInfo.processInfo.environment) -> SessionHome? {
        if Aero.inAeroTerminal(env) { return .aero }
        return env["TERM_PROGRAM"].flatMap { termPrograms[$0] }.map(SessionHome.terminal)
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
                terminalTab: () -> String?) {
        var watching: Bool? = nil
        if let home, let frontApp, !home.isApp(frontApp) {
            watching = false
        } else if let tty, !tty.isEmpty {
            if frontApp == "com.apple.Terminal" {
                if let tab = terminalTab() { watching = tab == tty }
            } else if let frontApp, !Presence.isTerminal(frontApp) {
                watching = false
            }
        }
        self.init(locked: locked, idleSeconds: idleSeconds, frontApp: frontApp, watching: watching)
        // An Aero in front of an Aero session: its row may or may not be the one shown.
        if home == .aero, let frontApp, Aero.isAeroBundle(frontApp) { unsure = true }
    }
}
