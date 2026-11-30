// notify ask — the agent-native entry point, and "Open session" for the asking Claude session.
import AppKit
import Foundation
import NotifyCore

/// One Claude Code session, from `claude agents --json`.
struct ClaudeSession {
    let id: String
    let name: String
    let pid: Int
    let background: Bool
}

enum Sessions {
    /// The live session with this id, or nil (not running, or `claude` unavailable).
    static func find(_ id: String) -> ClaudeSession? {
        guard let out = run("/usr/bin/env", ["claude", "agents", "--json"], timeout: 15),
              let list = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [[String: Any]] else { return nil }
        for s in list where (s["sessionId"] as? String) == id {
            return ClaudeSession(id: id, name: (s["name"] as? String) ?? "", pid: (s["pid"] as? Int) ?? 0,
                                 background: (s["kind"] as? String) == "background")
        }
        return nil
    }

    /// Brings the session forward: its Terminal tab (matched by tty), or for a background session
    /// a new Terminal window attached to it. Runs from this command, not from Notify.app, so the
    /// person's existing Terminal permissions apply and Notify needs no extra permission.
    static func open(_ s: ClaudeSession) -> Bool {
        if s.background {
            return osa("""
            tell application "Terminal"
              activate
              do script "claude attach \(String(s.id.prefix(8)))"
            end tell
            return "ok"
            """) == "ok"
        }
        guard let tty = run("/bin/ps", ["-o", "tty=", "-p", String(s.pid)], timeout: 5)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !tty.isEmpty, tty != "??" else { return false }
        return osa("""
        tell application "Terminal"
          repeat with w in windows
            -- A window without tabs (Settings, an inspector) can't be searched: skip it.
            try
              repeat with t in tabs of w
                if tty of t is "/dev/\(tty)" then
                  set selected tab of w to t
                  set index of w to 1
                  activate
                  return "ok"
                end if
              end repeat
            end try
          end repeat
        end tell
        return "not found"
        """) == "ok"
    }

    private static func osa(_ script: String) -> String {
        var err: NSDictionary?
        return NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue ?? ""
    }

    static func run(_ tool: String, _ args: [String], timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return nil }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

/// Reads the request: inline JSON, a file, or stdin.
func readAskRequest(file: String?, inline: String?) -> AskRequest {
    let data: Data
    if let inline { data = Data(inline.utf8) }
    else if let file {
        guard let d = FileManager.default.contents(atPath: (file as NSString).expandingTildeInPath) else {
            fail("can't read \(file)", code: 2)
        }
        data = d
    } else {
        data = FileHandle.standardInput.readDataToEndOfFile()
    }
    do { return try Ask.parse(data) } catch { fail("\(error)", code: 2) }
}

/// Shows the question and returns the answer (Ask.perform). `post` hands a notice to the agent; the
/// MCP server passes a version that can be cancelled.
/// How "Open session" brings the asking session forward:
/// - inside Aero (Aero.inAeroTerminal): Aero itself comes forward, where the person sees that session's
///   row. Its sessions live in Aero's own terminals, so no Terminal tab or `claude attach` window.
/// - otherwise: the session found in `claude agents`, in its Terminal tab or a new attached window.
func performAsk(_ req: AskRequest, post: (NoticeRequest) -> NoticeResult) -> AskResult {
    let sessionID = req.session?.id ?? ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"]
    let live: Ask.LiveSession?
    if Aero.inAeroTerminal() {
        // The Aero that owns this terminal, still running and still an Aero (pid reuse); else no button.
        // Aero has no name for the row outside itself: its worktree folder (<repo>-<name>) reads well.
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
        live = sessionID == nil ? nil : AeroApp.owner().map { app in
            Ask.LiveSession(name: folder, open: { onMain { AeroApp.activate(app) } })
        }
    } else {
        live = sessionID.flatMap { Sessions.find($0) }.map { s in
            Ask.LiveSession(name: s.name, open: { onMain { Sessions.open(s) } })
        }
    }
    return Ask.perform(req, sessionID: sessionID, live: live, post: post)
}

/// Runs `body` on the main thread: NSAppleScript and LaunchServices activation belong there.
/// `notify ask` is already on it; `notify mcp` answers on worker threads while main idles.
func onMain(_ body: () -> Bool) -> Bool {
    if Thread.isMainThread { return body() }
    return DispatchQueue.main.sync(execute: body)
}

/// The running Aero that owns this terminal. Never launched or quit from here.
enum AeroApp {
    static func owner() -> NSRunningApplication? {
        guard let pid = Aero.ownerPID(), let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, Aero.isAeroBundle(app.bundleIdentifier) else { return nil }
        return app
    }

    /// Brings that Aero forward through LaunchServices: NSRunningApplication.activate() is
    /// cooperative since macOS 14, and a background command woken by a notification click may be
    /// refused. It is running, so this starts nothing. True only when that same Aero came forward.
    static func activate(_ target: NSRunningApplication) -> Bool {
        guard let url = target.bundleURL, !target.isTerminated else { return false }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            ok = error == nil && app?.processIdentifier == target.processIdentifier
            done.signal()
        }
        return done.wait(timeout: .now() + 10) == .success && ok
    }
}

/// `notify ask`: prints one JSON answer and exits 0 for every human outcome.
/// NOTIFY_PARENT_PID: the caller (a hook) whose life the question is tied to. When that process is
/// gone, even killed with SIGKILL, this command ends and the agent takes the question away, so no
/// banner is left whose answer nobody receives.
func runAsk(_ req: AskRequest) -> Never {
    if let s = ProcessInfo.processInfo.environment["NOTIFY_PARENT_PID"], let parent = Int32(s), parent > 1 {
        Thread.detachNewThread {
            while kill(parent, 0) == 0 || errno == EPERM { sleep(1) }
            exit(143)
        }
    }
    let result = performAsk(req) { notice in
        let watch = FreezeWatch(notice)
        watch.start()
        defer { watch.stop() }
        guard case .result(let r) = ask(.post(notice)) else { fail("unexpected reply from the agent", code: 3) }
        if r.activationType == .error { fail(r.error ?? "macOS refused the notification", code: 4) }
        return r
    }
    printJSON(result)
    exit(0)
}
