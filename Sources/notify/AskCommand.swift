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
    let cwd: String
}

enum Sessions {
    /// The running sessions; nil when `claude` can't say (so nothing is assumed to have ended).
    static func list() -> [ClaudeSession]? {
        guard let out = run("/usr/bin/env", ["claude", "agents", "--json"], timeout: 15),
              let list = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [[String: Any]] else { return nil }
        return list.compactMap { s in
            guard let id = s["sessionId"] as? String else { return nil }
            return ClaudeSession(id: id, name: (s["name"] as? String) ?? "", pid: (s["pid"] as? Int) ?? 0,
                                 background: (s["kind"] as? String) == "background", cwd: (s["cwd"] as? String) ?? "")
        }
    }

    /// Brings the session forward, wherever it runs: its Terminal tab (matched by tty), its VS Code
    /// window, or else the app that hosts it. A background session gets a new Terminal window
    /// attached to it. Runs from this command, not from Notify.app, so the person's existing
    /// Terminal permissions apply and Notify needs no extra permission.
    static func open(_ s: ClaudeSession) -> Bool {
        if s.background {
            return terminal("\"claude attach \" & quoted form of \(literal(String(s.id.prefix(8))))")
        }
        let host = hostApp(of: s.pid)
        let id = host?.bundleIdentifier ?? ""
        if let host, id.hasPrefix("com.microsoft.VSCode"), let app = host.bundleURL, !s.cwd.isEmpty {
            // Raises the window that has this folder open, or opens one. Never --reuse-window: that
            // puts the folder into whichever window was used last. One terminal inside can't be picked.
            let code = app.appendingPathComponent("Contents/Resources/app/bin/code").path
            _ = run(code, [s.cwd], timeout: 10)
            return AppActivation.activate(host)
        }
        if host == nil || id == "com.apple.Terminal", selectTab(of: s.pid) { return true }
        return host.map(AppActivation.activate) ?? false
    }

    /// Runs claude in a new Terminal window in `directory`: `claude`, or `claude --resume <id>`.
    static func launch(in directory: String, resume id: String?) -> Bool {
        let tail = id.map { " & \" --resume \" & quoted form of \(literal($0))" } ?? ""
        return terminal("\"cd \" & quoted form of \(literal(directory)) & \" && claude\"" + tail)
    }

    /// The app a process runs under: the nearest ancestor inside a .app that is a regular running app.
    static func hostApp(of pid: Int) -> NSRunningApplication? {
        guard let out = run("/bin/ps", ["-axo", "pid=,ppid="], timeout: 5) else { return nil }
        var parents: [Int: Int] = [:]
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ").compactMap { Int($0) }
            if f.count == 2 { parents[f[0]] = f[1] }
        }
        var p = pid
        for _ in 0..<20 {
            guard p > 1 else { return nil }
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(Int32(p), &buf, UInt32(buf.count)) > 0,
               let bundle = HostApp.bundlePath(of: String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)),
               let app = NSWorkspace.shared.runningApplications.first(where: {
                   $0.activationPolicy == .regular && $0.bundleURL?.path == bundle
               }) {
                return app
            }
            p = parents[p] ?? 0
        }
        return nil
    }

    private static func selectTab(of pid: Int) -> Bool {
        guard let tty = run("/bin/ps", ["-o", "tty=", "-p", String(pid)], timeout: 5)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !tty.isEmpty, tty != "??" else { return false }
        return osa("""
        tell application id "com.apple.Terminal"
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

    /// `command` is an AppleScript expression; anything variable in it goes through `quoted form of`.
    private static func terminal(_ command: String) -> Bool {
        osa("""
        tell application id "com.apple.Terminal"
          activate
          do script (\(command))
        end tell
        return "ok"
        """) == "ok"
    }

    private static func literal(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func osa(_ script: String) -> String {
        var err: NSDictionary?
        let out = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue
        if let err { FileHandle.standardError.write(Data("notify: AppleScript failed: \(err)\n".utf8)) }
        return out ?? ""
    }

    /// The tool's output when it ends well within `timeout`. Into a file, not a pipe: a child it
    /// leaves behind would hold a pipe open, and a long output would fill it.
    static func run(_ tool: String, _ args: [String], timeout: TimeInterval) -> String? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notify-run-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: url) else { return nil }
        defer { try? out.close(); try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); return nil }
        guard p.terminationStatus == 0, let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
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
/// - inside Aero (Aero.inAeroTerminal): that Aero comes forward and, when the row gave its own link (Aero.rowLink), selects the
///   asking row. Its sessions live in Aero's own terminals, so no Terminal tab or `claude attach` window.
/// - otherwise: the session found in `claude agents`, in its Terminal tab, its app or a new attached
///   window (Sessions.open).
/// "Resume session" is offered for a session the request names that has ended, never for the one
/// this command runs in; "New session" for `session.new_in`.
func performAsk(_ req: AskRequest, post: (NoticeRequest) -> NoticeResult) -> AskResult {
    let own = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"]
    let sessionID = req.session?.id ?? own
    let offered = req.openSession ?? true
    var live: Ask.LiveSession?
    var launchers: [Ask.Launcher] = []
    if Aero.inAeroTerminal() {
        // The Aero that owns this terminal, still running and still an Aero (pid reuse); else no button.
        // Aero has no name for the row outside itself: its worktree folder (<repo>-<name>) reads well.
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
        // With the row's own link (AERO_ROW_URL) the click selects the asking row in that Aero; without one Aero only comes forward.
        let link = Aero.rowLink()
        live = sessionID == nil ? nil : AeroApp.owner().map { app in
            Ask.LiveSession(name: folder, open: { onMain {
                if let link, Aero.rowLink(link, fits: app.bundleIdentifier) { return AppActivation.open(link, in: app) }
                return AppActivation.activate(app)
            } })
        }
    } else if let id = sessionID, let running = Sessions.list() {
        if let s = running.first(where: { $0.id == id }) {
            live = Ask.LiveSession(name: s.name, open: { onMain { Sessions.open(s) } })
        } else if offered, id != own, let dir = ClaudeHistory.directory(ofSession: id) {
            launchers.append(Ask.Launcher(label: Ask.resumeLabel, place: (dir as NSString).abbreviatingWithTildeInPath) {
                onMain {
                    // Resumed elsewhere while the question waited: show that one, don't start a second.
                    if let s = Sessions.list()?.first(where: { $0.id == id }) { return Sessions.open(s) }
                    return Sessions.launch(in: dir, resume: id)
                }
            })
        }
    }
    if let wanted = req.session?.newIn, let dir = ClaudeHistory.knownDirectory(wanted) {
        launchers.append(Ask.Launcher(label: Ask.newSessionLabel, place: (dir as NSString).abbreviatingWithTildeInPath) {
            onMain { Sessions.launch(in: dir, resume: nil) }
        })
    }
    return Ask.perform(req, sessionID: sessionID, live: live, launchers: launchers, post: post)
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
}

enum AppActivation {
    /// Brings a running app forward through LaunchServices: NSRunningApplication.activate() is
    /// cooperative since macOS 14, and a background command woken by a notification click may be
    /// refused. It is running, so this starts nothing. True only when that same app came forward.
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

    /// Opens `link` in that same running app's bundle (so another Aero, a test copy for one, isn't asked) and brings it forward; Aero
    /// selects the row the link names, and only that. True only when that same app took it. Only when LaunchServices refused the link
    /// outright is the app brought forward as `activate` instead: after a timeout or when another process took it nothing more is
    /// tried, so nothing comes forward twice. (A link Aero itself refuses, past its rate limit, still reads as opened.)
    static func open(_ link: URL, in target: NSRunningApplication) -> Bool {
        guard let url = target.bundleURL, !target.isTerminated else { return false }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        nonisolated(unsafe) var refused = false
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([link], withApplicationAt: url, configuration: config) { app, error in
            ok = error == nil && app?.processIdentifier == target.processIdentifier
            refused = error != nil
            done.signal()
        }
        guard done.wait(timeout: .now() + 10) == .success else { return false }
        return ok || (refused && activate(target))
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
