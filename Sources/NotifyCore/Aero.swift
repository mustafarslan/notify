// Aero: a macOS app that runs Claude Code sessions in its own terminals (PTYs inside the
// Aero process, never Terminal.app tabs). Notify must not double Aero's banners, and "Open
// session" must not hunt for a Terminal tab or attach a Terminal window to an Aero session.
import Foundation

public enum Aero {
    /// Aero's bundle ids, current and earlier, each with .dev / .selftest variants.
    public static let bundleIDPrefixes = ["me.mustafarslan.aero", "com.mustafarslan.aero"]

    /// The pid of the Aero that owns this terminal (AERO_HOOK_PID: the Aero that opened the
    /// session's socket; not a secret). Several Aeros can run at once (its GUI self-test starts a
    /// debug one), so "Open session" brings this one forward, not any Aero.
    public static func ownerPID(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Int32? {
        guard let s = env["AERO_HOOK_PID"], let pid = Int32(s), pid > 1 else { return nil }
        return pid
    }

    /// Guards against pid reuse: the process at AERO_HOOK_PID must still be an Aero.
    public static func isAeroBundle(_ id: String?) -> Bool {
        guard let id else { return false }
        return bundleIDPrefixes.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Does this process run in one of Aero's terminals? AERO_WORKTREE_ID set and AERO_HOOK_SOCKET
    /// naming a live socket (a stale export elsewhere doesn't count; Aero's shells die with Aero).
    /// AERO_HOOK_TOKEN is Aero's secret: never read.
    /// Used for "Open session": in Aero's terminals there is no Terminal.app tab to find, so Aero
    /// comes forward. This is NOT the needs-you hook's question ("does Aero banner this session?").
    /// The hook also needs AERO_SESSION=1, which only Aero's own launches carry. This rule must not:
    /// a claude typed by hand in an Aero shell still lives in Aero's terminal.
    public static func inAeroTerminal(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let wt = env["AERO_WORKTREE_ID"], !wt.isEmpty,
              let sock = env["AERO_HOOK_SOCKET"], !sock.isEmpty else { return false }
        var st = stat()
        return stat(sock, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK
    }
}
