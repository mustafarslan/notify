// The app the asking session's environment names. It is no proof of where the session runs: the variables
// are inherited (by VS Code and its extensions, tmux, Zellij, an IDE started from a shell). So it only ever
// adds notices: it never makes the verdict `elsewhere`, and so never starts a hold.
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

    /// A multiplexer's session may be shown anywhere: unknown, checked first. Then Aero, since an Aero
    /// shell may carry another app's TERM_PROGRAM.
    public static func app(env: [String: String]) -> SessionHome? {
        if isMultiplexed(env) { return nil }
        if Aero.inAeroTerminal(env) { return .aero }
        return env["TERM_PROGRAM"].flatMap { termPrograms[$0] }.map(SessionHome.terminal)
    }

    /// Under tmux, screen or Zellij. Their panes have ttys of their own: never the tty of the tab they are shown in.
    public static func isMultiplexed(_ env: [String: String]) -> Bool {
        ["TMUX", "STY", "ZELLIJ"].contains { !(env[$0] ?? "").isEmpty }
    }

    public func isApp(_ bundle: String) -> Bool {
        switch self {
        case .aero: return Aero.isAeroBundle(bundle)
        case .terminal(let id): return bundle == id
        }
    }
}

extension Presence {
    /// `env`: the asking session's. `terminalTab`: the tty of the selected tab of Terminal's front window,
    /// asked only when Terminal is in front and there is a tty to compare.
    public init(locked: Bool, idleSeconds: Int, frontApp: String?, tty: String?, env: [String: String],
                terminalTab: () -> String?) {
        let home = SessionHome.app(env: env), multiplexed = SessionHome.isMultiplexed(env)
        // The environment names an app, and another one is in front.
        let otherApp = frontApp.map { !(home?.isApp($0) ?? true) } ?? false
        var watching: Bool? = nil
        var unsure: Bool? = nil
        if frontApp == "com.apple.Terminal" {
            if let tty, !tty.isEmpty, let tab = terminalTab() {
                if tab == tty { watching = true }
                else if multiplexed { unsure = true }   // a pane's tty is no tab's
                else { watching = false }
            } else if otherApp || multiplexed {
                unsure = true
            }
        } else if let frontApp, Presence.isTerminal(frontApp) {
            // Its tabs can't be read. An Aero in front of an Aero session: its row may or may not be the one shown.
            if otherApp || multiplexed || (home == .aero && Aero.isAeroBundle(frontApp)) { unsure = true }
        } else if frontApp != nil, let tty, !tty.isEmpty {
            watching = false
        }
        self.init(locked: locked, idleSeconds: idleSeconds, frontApp: frontApp, watching: watching)
        self.unsure = unsure
    }
}
