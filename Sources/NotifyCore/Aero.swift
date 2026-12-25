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

    /// The row link Aero gives a worktree row's main shell (AERO_ROW_URL, `aero://row/<id>`, `aero-dev` for a Debug Aero), which
    /// selects that row in the Aero it is opened in. Taken only in the exact form Aero itself accepts, and only for the row this
    /// terminal belongs to (the id equal to AERO_WORKTREE_ID, a lowercase UUID); anything else is nil, and Open session then only
    /// brings Aero forward. An older Aero, a PR lane or a run sets no AERO_ROW_URL. Not a secret: the id is already in the environment.
    public static func rowLink(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let id = env["AERO_WORKTREE_ID"], isLowercaseUUID(id), let raw = env["AERO_ROW_URL"],
              ["aero", "aero-dev"].contains(where: { raw == "\($0)://row/\(id)" }) else { return nil }
        return URL(string: raw)
    }

    /// The scheme the Aero with this bundle id registers: `aero` for a release Aero, `aero-dev` for a Debug one (`.dev`, `.selftest`).
    /// Each refuses the other's links, so a link is opened only in an Aero whose scheme it has.
    public static func rowLinkScheme(forBundle id: String?) -> String? {
        guard let id, isAeroBundle(id) else { return nil }
        return bundleIDPrefixes.contains(id) ? "aero" : "aero-dev"
    }

    /// Whether the Aero with this bundle id takes `link` (its scheme).
    public static func rowLink(_ link: URL, fits bundleID: String?) -> Bool {
        link.scheme != nil && link.scheme == rowLinkScheme(forBundle: bundleID)
    }

    static func isLowercaseUUID(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count == 36 else { return false }
        for (i, b) in bytes.enumerated() {
            let hyphen = [8, 13, 18, 23].contains(i)
            let hex = (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
            guard hyphen ? b == 0x2D : hex else { return false }
        }
        return true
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
