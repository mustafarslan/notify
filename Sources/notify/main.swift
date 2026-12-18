// notify — the command. It ships inside Notify.app (Contents/MacOS/notify) and is linked onto PATH
// by `notify install-cli`. It parses alerter-style flags, hands the notification to the Notify
// agent over its local socket, waits for the answer and prints it (as JSON with --json).
import AppKit
import Foundation
import NotifyCore

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write("notify: \(message)\n".data(using: .utf8)!)
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    let data = (try? enc.encode(value)) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

/// This binary's real path, through any symlink (`notify install-cli` links it onto PATH).
func selfPath() -> URL {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size) + 1)
    _ = _NSGetExecutablePath(&buf, &size)
    return URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
}

/// Notify.app: the bundle this command sits in (…/Notify.app/Contents/MacOS/notify), else the
/// usual install places. NOTIFY_APP overrides it.
func notifyApp() -> URL? {
    let fm = FileManager.default
    // NOTIFY_APP counts only when it names an app that exists: opening a missing path makes
    // macOS show Finder's "The file can't be found." dialog (seen live, from the offline checks).
    if let p = ProcessInfo.processInfo.environment["NOTIFY_APP"] {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue, p.hasSuffix(".app") else { return nil }
        return URL(fileURLWithPath: p)
    }
    let inBundle = selfPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var candidates = [inBundle]
    candidates.append(selfPath().deletingLastPathComponent().appendingPathComponent("Notify.app"))   // dist/
    candidates.append(URL(fileURLWithPath: "/Applications/Notify.app"))
    candidates.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Notify.app"))
    return candidates.first {
        $0.pathExtension == "app" && (Bundle(url: $0)?.bundleIdentifier == notifyBundleID)
    }
}

/// Opens Notify.app through LaunchServices (NSWorkspace) — macOS only lets an app post
/// notifications when it was launched that way. Hidden and in the background by default.
func launch(_ app: URL, arguments: [String] = [], activate: Bool = false) -> Bool {
    // Never ask LaunchServices to open something that isn't there: it answers with a Finder dialog.
    guard FileManager.default.fileExists(atPath: app.path) else { return false }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = activate
    config.addsToRecentItems = false
    config.arguments = arguments
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var ok = false
    NSWorkspace.shared.openApplication(at: app, configuration: config) { running, _ in
        ok = running != nil
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
    return ok
}

func isRunning() -> Bool { AgentClient.isRunning() }

/// After an update the old agent may still be running: ask it to quit (or end it through AppKit
/// when it's too old to know "quit"), so this version's agent starts.
func replaceOldAgent() {
    guard case .status(let st)? = try? AgentClient.request(.status, timeout: 3), st.version != notifyVersion else { return }
    _ = try? AgentClient.request(.quit, timeout: 3)
    for _ in 0..<30 where isRunning() { usleep(100_000) }
    if isRunning() {
        for id in [notifyBundleID] + notifyLegacyBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                if !app.terminate() { app.forceTerminate() }
            }
        }
        for _ in 0..<30 where isRunning() { usleep(100_000) }
    }
}

func ensureRunning() {
    replaceOldAgent()
    if isRunning() { return }
    guard let app = notifyApp() else { fail("Notify.app wasn't found (install it in /Applications)", code: 3) }
    guard launch(app) else { fail("couldn't start Notify.app (run `notify doctor`)", code: 3) }
    for _ in 0..<50 where !isRunning() { usleep(100_000) }
    if !isRunning() { fail("Notify.app didn't start (run `notify doctor`)", code: 3) }
}

func ask(_ request: WireRequest, timeout: TimeInterval? = nil) -> WireReply {
    ensureRunning()
    do { return try AgentClient.request(request, timeout: timeout) } catch {
        fail("Notify.app closed without an answer", code: 3)
    }
}

/// Links this command onto PATH. /usr/local/bin needs an administrator: macOS asks for the
/// password in its own dialog. --user links into ~/.local/bin instead, with no password.
func installCLI(user: Bool) {
    let target = selfPath()
    guard target.path.contains(".app/Contents/MacOS/") else {
        fail("run install-cli from the notify inside Notify.app: /Applications/Notify.app/Contents/MacOS/notify install-cli")
    }
    let dir = user ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
                   : URL(fileURLWithPath: "/usr/local/bin")
    let link = dir.appendingPathComponent("notify")
    if user {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        } catch { fail("couldn't link \(link.path): \(error.localizedDescription)") }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        print("linked \(link.path) → \(target.path)")
        if !path.split(separator: ":").contains(Substring(dir.path)) {
            print("add it to PATH: echo 'export PATH=\"$HOME/.local/bin:$PATH\"' >> ~/.zshrc")
        }
        return
    }
    let shell = "mkdir -p /usr/local/bin && ln -sf '\(target.path)' '\(link.path)'"
    let script = "do shell script \"\(shell)\" with prompt \"Notify wants to install the notify command.\" with administrator privileges"
    var err: NSDictionary?
    NSAppleScript(source: script)?.executeAndReturnError(&err)
    if let err { fail("not installed: \(err[NSAppleScript.errorMessage] ?? "cancelled")") }
    print("linked \(link.path) → \(target.path)")
}

// A kill (a caller stops a question it no longer needs) ends this process; the agent sees the
// connection close and takes the notification away. Exit without printing a half answer.
signal(SIGTERM) { _ in exit(143) }
signal(SIGINT) { _ in exit(130) }

let command: Command
do {
    command = try parseArguments(Array(CommandLine.arguments.dropFirst()))
} catch {
    fail("\(error)\n\n\(usage)", code: 2)
}

switch command {
case .help:
    print(usage)
case .version:
    print("notify \(notifyVersion) (api \(notifyAPIVersion))")
case .installCLI(let user):
    installCLI(user: user)
case .mcp:
    MCPServer().run()
case .presence(let tty):
    runPresence(tty: tty)
case .freezeCheck(let action):
    runFreezeCheck(action)
case .ask(let file, let inline):
    runAsk(readAskRequest(file: file, inline: inline))
case .setup:
    replaceOldAgent()
    guard let app = notifyApp() else { fail("Notify.app wasn't found (install it in /Applications)", code: 3) }
    if isRunning() {
        // LaunchServices doesn't pass arguments to a running app, so ask it directly.
        _ = try? AgentClient.request(.showSetup, timeout: 5)
        _ = launch(app, activate: true)
    } else if !launch(app, arguments: ["--setup"], activate: true) {
        fail("couldn't open Notify.app", code: 3)
    }
case .doctor(let json):
    ensureRunning()
    guard case .status(let st)? = try? AgentClient.request(.status, timeout: 5) else {
        if json { print(#"{"agent":false}"#) } else { print("agent: not answering — run `notify setup`") }
        exit(1)
    }
    if json {
        printJSON(st)
    } else {
        print("notify \(st.version) (api \(st.api)) · agent running · \(notifyApp()?.path ?? "?")")
        print("permission: \(st.authorization)\(st.authorization == "authorized" ? "" : " — run `notify setup`")")
        print("style: \(st.alertStyle)\(st.alertStyle == "alert" ? "" : " — questions slide away; pick Alerts in `notify setup`")")
        print("starts at login: \(st.startsAtLogin ? "yes" : "no — turn it on in `notify setup`")")
        print("sender on the left: \(st.senderStyle ? "yes" : "no — needs the Developer ID build; senders lead the title")")
        print("on screen: \(st.showing) · waiting: \(st.waiting)")
    }
case .remove(let group):
    _ = ask(.remove(group: group), timeout: 10)
case .post(let req, let json):
    guard case .result(let res) = ask(.post(req)) else { fail("unexpected reply from the agent", code: 3) }
    if json {
        printJSON(res)
    } else {
        switch res.activationType {
        case .actionClicked, .replied: print(res.activationValue ?? "")
        case .contentsClicked: print("@CONTENTCLICKED")
        case .closed: print("@CLOSED")
        case .timeout: print("@TIMEOUT")
        case .removed: print("@REMOVED")
        case .chosen: print((res.indices ?? []).map(String.init).joined(separator: ","))
        case .error: fail(res.error ?? "error", code: 4)
        }
    }
    if res.activationType == .error { exit(4) }
}
