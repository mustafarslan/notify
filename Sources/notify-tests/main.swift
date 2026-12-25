// swift run notify-tests — checks for NotifyCore. Exits non-zero on the first failed check group.
import Foundation
import NotifyCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func expect(_ ok: @autoclosure () throws -> Bool, _ what: String, line: Int = #line) {
    checks += 1
    let passed = (try? ok()) ?? false
    if !passed {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

func expectThrows(_ what: String, line: Int = #line, _ body: () throws -> Void) {
    checks += 1
    do {
        try body()
        failures += 1
        print("FAIL line \(line): expected an error: \(what)")
    } catch {}
}

func post(_ args: [String]) -> (NoticeRequest, Bool)? {
    if case .post(let r, let json)? = try? parseArguments(args) { return (r, json) }
    return nil
}

// A full alerter-style call parses unchanged.
if let (r, json) = post(["--title", "pr-pulse", "--subtitle", "o/r#1 · merge", "--close-label", "Later",
                         "--group", "pr-pulse-question", "--json", "--timeout", "300", "--app-icon", "/x.png",
                         "--sound", "default", "--message", "Merge now?",
                         "--actions", "Details…,Merge,Not yet,Open session", "--dropdown-label", "Answer"]) {
    expect(json, "--json")
    expect(r.title == "pr-pulse" && r.subtitle == "o/r#1 · merge", "title/subtitle")
    expect(r.actions == ["Details…", "Merge", "Not yet", "Open session"], "actions in order")
    expect(r.closeLabel == "Later" && r.group == "pr-pulse-question", "close label, group")
    expect(r.timeout == 300 && r.sound && r.isQuestion, "timeout, sound, question")
    expect(r.imagePath == "/x.png", "--app-icon becomes the thumbnail image")
} else { expect(false, "pr-pulse question parses") }

if let (r, _) = post(["--message", "q", "--reply", "Your answer…"]) {
    expect(r.replyPlaceholder == "Your answer…" && r.actions.isEmpty && r.isQuestion, "reply-only question")
} else { expect(false, "reply-only parses") }

if let (r, json) = post(["--title", "pr-pulse", "--message", "hi", "--timeout", "30"]) {
    expect(!r.isQuestion && !json && !r.sound, "plain notice: not a question, no json, silent")
} else { expect(false, "plain notice parses") }

if let (r, _) = post(["--message", "m", "--sound", "none"]) { expect(!r.sound, "--sound none is silent") }
if let (r, _) = post(["--message", "m", "--image", "~/logo.png"]) { expect(r.imagePath == "~/logo.png", "--image") }

expect(try parseArguments(["--remove", "g"]) == .remove(group: "g"), "--remove")
expect(try parseArguments(["--version"]) == .version, "--version")
expect(try parseArguments(["doctor", "--json"]) == .doctor(json: true), "doctor --json")
expect(try parseArguments(["setup"]) == .setup, "setup")
expect(try parseArguments([]) == .help, "no args: help")

// Both directions: bad input is refused.
expectThrows("no --message") { _ = try parseArguments(["--title", "t"]) }
expectThrows("unknown flag") { _ = try parseArguments(["--message", "m", "--bogus"]) }
expectThrows("negative timeout") { _ = try parseArguments(["--message", "m", "--timeout", "-1"]) }
expectThrows("flag without value") { _ = try parseArguments(["--message"]) }
expectThrows("empty remove group") { _ = try parseArguments(["--remove", ""]) }

// Sender: who the notice is from.
if let (r, _) = post(["--message", "m", "--sender-name", "pr-pulse", "--sender-image", "/l.png"]) {
    expect(r.senderName == "pr-pulse" && r.senderImagePath == "/l.png", "sender name and image")
} else { expect(false, "sender flags parse") }
expect(try parseArguments(["install-cli"]) == .installCLI(user: false), "install-cli")
expect(try parseArguments(["install-cli", "--user"]) == .installCLI(user: true), "install-cli --user")
expect(notifyBundleID == "me.mustafarslan.notify", "bundle id is fixed")
expect(notifyLegacyBundleIDs == ["com.example.notify"], "the earlier id is still replaced on update")

// The answer JSON has alerter's field names.
if let data = try? JSONEncoder().encode(NoticeResult(.actionClicked, value: "Merge", index: 1)),
   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
    expect(obj["activationType"] as? String == "actionClicked", "activationType")
    expect(obj["activationValue"] as? String == "Merge", "activationValue")
    expect(obj["activationValueIndex"] as? Int == 1, "activationValueIndex")
} else { expect(false, "result encodes") }

// Wire lines round-trip, one JSON object per line.
let req = WireRequest.post(NoticeRequest(title: "t", message: "m", actions: ["a"], timeout: 5, group: "g"))
if let line = try? Wire.encode(req) {
    expect(line.last == 0x0A, "line ends with a newline")
    expect(try Wire.decode(WireRequest.self, line: line.dropLast()) == req, "request round-trips")
}

// The Network-framework channel: a request gets its reply, the server sees the command leave,
// and a missing agent reads as notRunning.
do {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nt-\(getpid()).sock")
    let closed = DispatchSemaphore(value: 0)
    let server = try AgentServer(at: url, onRequest: { req, channel in
        if req == .status { channel.send(WireReply.removed(count: 2)) }
    }, onClose: { _ in closed.signal() })
    defer { server.stop(); unlink(url.path) }
    usleep(200_000)
    expect(try AgentClient.request(.status, at: url, timeout: 5) == .removed(count: 2), "request gets its reply")
    expect(closed.wait(timeout: .now() + 3) == .success, "server sees the command leave")
    expect(AgentClient.isRunning(at: url), "isRunning sees a live agent")
    expectThrows("no agent at a missing path") {
        _ = try AgentClient.request(.status, at: URL(fileURLWithPath: "/tmp/none-\(getpid()).sock"), timeout: 2)
    }
    expect(!AgentClient.isRunning(at: URL(fileURLWithPath: "/tmp/none-\(getpid()).sock")), "isRunning: nothing there")
} catch {
    expect(false, "server setup: \(error)")
}

// notify ask: requests are checked both ways; buttons and answers map as documented.
func askReq(_ json: String) throws -> AskRequest { try Ask.parse(Data(json.utf8)) }
if let r = try? askReq(#"{"message":"Merge?","options":["Merge","Not yet"],"details":"d","timeout":300,"sender":{"name":"pr-pulse"}}"#) {
    expect(Ask.buttons(r, sessionKnown: true) == ["Details…", "Merge", "Not yet", "Open session"], "buttons: Details first, Open session last")
    expect(Ask.buttons(r, sessionKnown: false) == ["Details…", "Merge", "Not yet"], "no Open session without a live session")
    let n = Ask.notice(r, sessionName: "reviews", sessionKnown: true)
    expect(n.title == "pr-pulse" && n.subtitle == "from reviews" && n.replyPlaceholder == nil && n.timeout == 300, "summary notice")
    let d = Ask.detailsNotice(r, sessionName: nil, sessionKnown: false)
    expect(d.message == "d" && d.actions == ["Back", "Merge", "Not yet"], "details notice")
    expect(Ask.step(NoticeResult(.actionClicked, value: "Not yet", index: 2), r, session: "s") ==
           .done(AskResult(.answered, answer: "Not yet", index: 1, session: "s")), "index is into the request's options")
    expect(Ask.step(NoticeResult(.actionClicked, value: "Details…"), r, session: nil) == .showDetails, "Details…")
    expect(Ask.step(NoticeResult(.actionClicked, value: "Back"), r, session: nil) == .showSummary, "Back")
    expect(Ask.step(NoticeResult(.actionClicked, value: "Open session"), r, session: nil) == .openSession, "Open session")
    expect(Ask.step(NoticeResult(.replied, value: "hi"), r, session: nil) == .done(AskResult(.typed, answer: "hi")), "typed")
    expect(Ask.step(NoticeResult(.timeout), r, session: nil) == .done(AskResult(.timeout)), "timeout")
    expect(Ask.step(NoticeResult(.closed), r, session: nil) == .done(AskResult(.closed)), "closed")
    expect(Ask.step(NoticeResult(.contentsClicked), r, session: nil) == .showSummary, "body click keeps the question")
} else { expect(false, "a valid ask parses") }
if let r = try? askReq(#"{"message":"Name?"}"#) {
    expect(Ask.notice(r, sessionName: nil, sessionKnown: false).replyPlaceholder == "Your answer…", "no options: a reply box")
}
expectThrows("no message") { _ = try askReq(#"{"options":["a"]}"#) }
expectThrows("empty message") { _ = try askReq(#"{"message":"  "}"#) }
expectThrows("11 options") { _ = try askReq(#"{"message":"m","options":["1","2","3","4","5","6","7","8","9","10","11"]}"#) }
expectThrows("empty option") { _ = try askReq(#"{"message":"m","options":["a",""]}"#) }
expectThrows("reserved label") { _ = try askReq(#"{"message":"m","options":["Open session"]}"#) }
expectThrows("negative timeout") { _ = try askReq(#"{"message":"m","timeout":-1}"#) }
expectThrows("not JSON") { _ = try askReq("merge?") }
expect((try? askReq(#"{"message":"m","options":["1","2","3","4","5","6","7","8","9","10"]}"#)) != nil, "10 options are fine")
expect((try? askReq(#"{"message":"m","options":["a, with comma"]}"#))?.options == ["a, with comma"], "commas survive")
if let d = try? JSONEncoder().encode(AskResult(.openedSession)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    expect(o["status"] as? String == "opened_session", "status names are snake_case")
}
expect(try parseArguments(["ask"]) == .ask(file: nil, inline: nil), "ask: stdin")
expect(try parseArguments(["ask", "--file", "r.json"]) == .ask(file: "r.json", inline: nil), "ask --file")
expect(try parseArguments(["ask", "{}"]) == .ask(file: nil, inline: "{}"), "ask inline")
expectThrows("ask with two args") { _ = try parseArguments(["ask", "a", "b"]) }

// Ask.perform: the whole question flow with a scripted person, so no notification is posted.
// `script` is how each posted notice ends, in order; returns the result, the notices and the opens.
func perform(_ json: String, live: Bool, opens openOK: Bool = true, _ script: [NoticeResult]) -> (AskResult, [NoticeRequest], Int)? {
    guard let r = try? askReq(json) else { expect(false, "request parses: \(json)"); return nil }
    var posted: [NoticeRequest] = [], opens = 0, next = script.makeIterator()
    let s = live ? Ask.LiveSession(name: "reviews", open: { opens += 1; return openOK }) : nil
    let res = Ask.perform(r, sessionID: "sid-1", live: s) { n in
        posted.append(n); return next.next() ?? NoticeResult(.timeout)
    }
    return (res, posted, opens)
}
// The shape plugin/scripts/needs-you.sh sends: no options, no reply box, Open session only.
let hookAsk = #"{"title":"Claude needs your approval","message":"Bash\nproj","options":[],"allow_text":false,"timeout":3600,"group":"needs-you-sid1","sound":true,"session":{"id":"sid-1"},"open_session":true}"#
if let (res, posted, opens) = perform(hookAsk, live: true, [NoticeResult(.actionClicked, value: "Open session", index: 0)]) {
    expect(posted.count == 1 && posted[0].actions == ["Open session"] && posted[0].replyPlaceholder == nil,
           "hook notice: only Open session, no reply box")
    expect(posted[0].group == "needs-you-sid1" && posted[0].timeout == 3600 && posted[0].subtitle == "from reviews",
           "hook notice: group, timeout, session name")
    expect(res == AskResult(.openedSession, session: "sid-1") && opens == 1, "Open session opens it once and says so")
} else { expect(false, "hook request parses") }
if let (res, posted, opens) = perform(hookAsk, live: false, [NoticeResult(.timeout)]) {
    expect(posted.count == 1 && posted[0].actions.isEmpty && !posted[0].isQuestion,
           "hook notice, session gone: a plain notice with no dead Open session button")
    expect(res == AskResult(.timeout, session: "sid-1") && opens == 0, "session gone: nothing opened")
}
if let (res, _, opens) = perform(hookAsk, live: true, [NoticeResult(.removed)]) {
    expect(res == AskResult(.removed, session: "sid-1") && opens == 0, "hook notice taken away (approved): removed, nothing opened")
}
if let (res, posted, opens) = perform(hookAsk, live: true, [NoticeResult(.contentsClicked)]) {
    expect(posted.count == 1 && res == AskResult(.openedSession, session: "sid-1") && opens == 1,
           "hook notice: a body click opens the session, like a message banner")
}
if let (res, posted, opens) = perform(hookAsk, live: false, [NoticeResult(.contentsClicked), NoticeResult(.timeout)]) {
    expect(posted.count == 1 && res == AskResult(.closed, session: "sid-1") && opens == 0,
           "hook notice, session gone: a body click dismisses it (no re-post, nothing opened)")
}
if let (res, posted, opens) = perform(#"{"message":"Merge?","options":["Merge"]}"#, live: true,
                                      [NoticeResult(.contentsClicked)]) {
    expect(posted.count == 1 && res.status == .openedSession && opens == 1, "a question: a body click opens its session")
}
if let (res, posted, opens) = perform(#"{"message":"Merge?","options":["Merge"]}"#, live: false,
                                      [NoticeResult(.contentsClicked), NoticeResult(.closed)]) {
    expect(posted.count == 2 && res.status == .closed && opens == 0, "a question with no session: a body click keeps it up")
}
if let (res, posted, _) = perform(#"{"message":"Merge?","options":["Merge"]}"#, live: false,
                                  Array(repeating: NoticeResult(.contentsClicked), count: 20)) {
    expect(posted.count == 8 && res.status == .closed, "endless body clicks stop after 8 notices")
}
// Multi-select: no button per option, a numbered body, numbers or checkboxes give the same answer.
let multiAsk = #"{"message":"Which?","options":["Lint","Test","Deploy","Docs"],"multi":true}"#
if let r = try? askReq(multiAsk) {
    let n = Ask.notice(r, sessionName: nil, sessionKnown: true)
    expect(n.actions == ["Choose…", "Details…", "Open session"], "multi: Choose…, Details… for a long list, no option buttons")
    expect(n.message == "Which?\n1. Lint\n2. Test\n3. Deploy\n4. Docs" && n.replyPlaceholder == "Numbers, e.g. 1,3",
           "multi: numbered body and a reply box")
    expect(n.choices == ["Lint", "Test", "Deploy", "Docs"], "multi: the panel gets the options")
    expect(Ask.detailsNotice(r, sessionName: nil, sessionKnown: false).actions == ["Back", "Choose…"], "multi details buttons")
    let both = AskResult(.answered, answer: "Lint, Deploy", answers: ["Lint", "Deploy"], indices: [0, 2])
    for typed in ["1,3", "3 1", " 1, 3, 3 "] {
        expect(Ask.step(NoticeResult(.replied, value: typed), r, session: nil) == .done(both), "typed \(typed)")
    }
    expect(Ask.step(NoticeResult(.chosen, indices: [2, 0]), r, session: nil) == .done(both), "the panel gives the same answer")
    expect(Ask.step(NoticeResult(.chosen, value: "also this", indices: [1]), r, session: nil) ==
           .done(AskResult(.answered, answer: "Test, also this", answers: ["Test", "also this"], indices: [1])), "Other comes last")
    expect(Ask.step(NoticeResult(.chosen, value: "none of them", indices: []), r, session: nil) ==
           .done(AskResult(.typed, answer: "none of them")), "only Other: typed")
    for bad in ["5", "0", "lint", ""] {
        expect(Ask.step(NoticeResult(.replied, value: bad), r, session: nil) == .unreadable(AskResult(.typed, answer: bad)),
               "unreadable: \(bad)")
    }
} else { expect(false, "a multi ask parses") }
if let (res, posted, _) = perform(multiAsk, live: false, [NoticeResult(.replied, value: "nine"), NoticeResult(.replied, value: "2")]) {
    expect(posted.count == 2 && posted[1].message.hasPrefix("Reply with numbers") && res.indices == [1], "one hint, then the answer")
}
if let (res, posted, _) = perform(multiAsk, live: false, [NoticeResult(.replied, value: "x"), NoticeResult(.replied, value: "y")]) {
    expect(posted.count == 2 && res == AskResult(.typed, answer: "y", session: "sid-1"), "unreadable twice: the text is handed over")
}
expectThrows("multi without options") { _ = try askReq(#"{"message":"m","multi":true}"#) }
// Resume and New session: a launcher button, shown with its directory and locked behind unlock.
func performLaunch(_ openOK: Bool, _ script: [NoticeResult]) -> (AskResult, [NoticeRequest], Int) {
    var posted: [NoticeRequest] = [], opened = 0, next = script.makeIterator()
    let l = Ask.Launcher(label: Ask.resumeLabel, place: "~/p", open: { opened += 1; return openOK })
    let res = Ask.perform(try! askReq(#"{"message":"Done.","options":["ok"]}"#), sessionID: "s", live: nil, launchers: [l]) {
        posted.append($0); return next.next() ?? NoticeResult(.timeout)
    }
    return (res, posted, opened)
}
do {
    let (res, posted, opened) = performLaunch(true, [NoticeResult(.actionClicked, value: "Resume session")])
    expect(posted[0].actions == ["ok", "Resume session"] && posted[0].message == "Done.\nResume session: ~/p", "launcher shown with its place")
    expect(posted[0].protected == ["Resume session"], "launching needs an unlocked Mac")
    expect(res.status == .openedSession && opened == 1, "Resume session launches once")
    let (res2, posted2, _) = performLaunch(false, [NoticeResult(.actionClicked, value: "Resume session"), NoticeResult(.actionClicked, value: "ok")])
    expect(posted2.count == 2 && posted2[1].actions == ["ok"] && res2.answer == "ok", "a failed launch asks again without the button")
}
expectThrows("reserved Resume label") { _ = try askReq(#"{"message":"m","options":["Resume session"],"session":{"id":"x"}}"#) }

// What a launch button may run: a UUID session, in a directory Claude has worked in.
do {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("nt-history-\(getpid())")
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("my project").standardizedFileURL.path
    let other = root.appendingPathComponent("other").standardizedFileURL.path
    let history = root.appendingPathComponent("config/projects/\(ClaudeHistory.projectKey(project))")
    let id = "0b0f5f3e-1111-2222-3333-444455556666"
    for dir in [project, other, history.path] { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let lines = #"{"type":"mode"}"# + "\n" + "{\"cwd\":\"\(project)\"}\n"
    try Data(lines.utf8).write(to: history.appendingPathComponent("\(id).jsonl"))
    let config = root.appendingPathComponent("config")
    expect(ClaudeHistory.directory(ofSession: id, config: config) == project, "a session's directory comes from its transcript")
    expect(ClaudeHistory.directory(ofSession: "../\(id)", config: config) == nil, "only a UUID is looked up")
    expect(ClaudeHistory.knownDirectory(project, config: config) == project, "a directory with history")
    let twin = root.appendingPathComponent("my-project").path
    try FileManager.default.createDirectory(atPath: twin, withIntermediateDirectories: true)
    expect(ClaudeHistory.knownDirectory(twin, config: config) == nil, "same folder name, no transcript there: not offered")
    expect(ClaudeHistory.knownDirectory(other, config: config) == nil, "no history: not offered")
    expect(ClaudeHistory.knownDirectory("my project", config: config) == nil, "relative paths: not offered")
} catch { expect(false, "history setup: \(error)") }
expect(HostApp.bundlePath(of: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper")
       == "/Applications/Visual Studio Code.app", "a helper belongs to the outermost app")
expect(HostApp.bundlePath(of: "/bin/zsh") == nil, "no app")

let detailAsk = #"{"message":"Merge?","options":["Merge","Not yet"],"details":"3 files"}"#
if let (res, posted, _) = perform(detailAsk, live: true, [NoticeResult(.actionClicked, value: "Details…"),
        NoticeResult(.actionClicked, value: "Back"), NoticeResult(.actionClicked, value: "Merge")]) {
    expect(posted.map(\.message) == ["Merge?", "3 files", "Merge?"], "Details… then Back: summary, details, summary")
    expect(posted[1].actions == ["Back", "Merge", "Not yet", "Open session"] && !posted[1].sound, "details notice: Back, silent")
    expect(res == AskResult(.answered, answer: "Merge", index: 0, session: "sid-1"), "answer after Back")
}
if let (res, _, opens) = perform(detailAsk, live: true, [NoticeResult(.actionClicked, value: "Details…"),
        NoticeResult(.actionClicked, value: "Open session")]) {
    expect(res.status == .openedSession && opens == 1, "Open session from the details notice")
}

// Opening can fail (no Terminal tab, Aero gone): never claim opened_session then; ask again without the button.
if let (res, posted, opens) = perform(hookAsk, live: true, opens: false,
        [NoticeResult(.actionClicked, value: "Open session"), NoticeResult(.timeout)]) {
    expect(opens == 1 && posted.count == 2 && posted[1].actions.isEmpty, "failed open: shown again, without Open session")
    expect(res == AskResult(.timeout, session: "sid-1"), "failed open: not reported as opened_session")
}
if let (res, posted, opens) = perform(detailAsk, live: true, opens: false, [NoticeResult(.actionClicked, value: "Details…"),
        NoticeResult(.actionClicked, value: "Open session"), NoticeResult(.actionClicked, value: "Merge")]) {
    expect(opens == 1 && posted.count == 3 && posted[2].message == "Merge?" && posted[2].actions == ["Details…", "Merge", "Not yet"],
           "failed open from details: back to the summary, without Open session")
    expect(res.status == .answered && res.answer == "Merge", "failed open: the question still gets its answer")
}
if let (res, posted, opens) = perform(hookAsk, live: true, opens: false, [NoticeResult(.contentsClicked), NoticeResult(.timeout)]) {
    expect(opens == 1 && posted.count == 2 && posted[1].actions.isEmpty && res.status == .timeout,
           "failed open on a body click: shown again without the button, not reported as opened")
}

// Aero's terminals (for Open session): AERO_WORKTREE_ID set, AERO_HOOK_SOCKET a live socket. The
// hook's skip also needs Aero's own launch (AERO_SESSION=1); this test must not.
do {
    let dir = NSTemporaryDirectory() + "aero-\(getpid())"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let sock = dir + "/h.sock", plain = dir + "/plain"
    FileManager.default.createFile(atPath: plain, contents: nil)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in sock.utf8.prefix(buf.count - 1).enumerated() { buf[i] = b }
    }
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    expect(bound == 0, "test socket bound")
    expect(Aero.inAeroTerminal(["AERO_WORKTREE_ID": "wt1", "AERO_HOOK_SOCKET": sock]), "Aero: worktree id and a live socket")
    expect(!Aero.inAeroTerminal([:]), "Aero: plain session")
    expect(!Aero.inAeroTerminal(["AERO_WORKTREE_ID": "wt1", "AERO_HOOK_SOCKET": dir + "/gone.sock"]), "Aero: stale socket path")
    expect(!Aero.inAeroTerminal(["AERO_WORKTREE_ID": "wt1", "AERO_HOOK_SOCKET": plain]), "Aero: not a socket")
    expect(!Aero.inAeroTerminal(["AERO_HOOK_SOCKET": sock]), "Aero: no worktree id")
    expect(!Aero.inAeroTerminal(["AERO_WORKTREE_ID": "", "AERO_HOOK_SOCKET": sock]), "Aero: empty worktree id")
    // The app a session runs in (presence): Aero first, else an exact TERM_PROGRAM.
    let aeroShell = ["AERO_WORKTREE_ID": "wt1", "AERO_HOOK_SOCKET": sock]
    for (term, id) in [("Apple_Terminal", "com.apple.Terminal"), ("iTerm.app", "com.googlecode.iterm2"),
                       ("ghostty", "com.mitchellh.ghostty"), ("WezTerm", "com.github.wez.wezterm")] {
        expect(SessionHome.app(env: ["TERM_PROGRAM": term]) == .terminal(id), "home: \(term)")
    }
    for term in ["tmux", "vscode", "iterm.app", "Apple_Terminal ", ""] {
        expect(SessionHome.app(env: ["TERM_PROGRAM": term]) == nil, "home: unknown for \(term.debugDescription)")
    }
    expect(SessionHome.app(env: [:]) == nil, "home: unknown with no TERM_PROGRAM")
    expect(SessionHome.app(env: aeroShell) == .aero, "home: an Aero shell")
    expect(SessionHome.app(env: aeroShell.merging(["TERM_PROGRAM": "Apple_Terminal"]) { a, _ in a }) == .aero,
           "home: Aero goes before an inherited TERM_PROGRAM")
    expect(SessionHome.app(env: ["AERO_WORKTREE_ID": "wt1", "AERO_HOOK_SOCKET": dir + "/gone.sock", "TERM_PROGRAM": "iTerm.app"])
           == .terminal("com.googlecode.iterm2"), "home: a stale Aero export doesn't make it Aero")

    func look(_ env: [String: String], front: String?, tty: String? = "/dev/ttys003", tab: String? = nil) -> Presence {
        Presence(locked: false, idleSeconds: 9, frontApp: front, home: SessionHome.app(env: env), tty: tty) { tab }
    }
    let terminal = ["TERM_PROGRAM": "Apple_Terminal"], iterm = ["TERM_PROGRAM": "iTerm.app"]
    let aeroApp = "me.mustafarslan.aero", terminalApp = "com.apple.Terminal"
    expect(look(terminal, front: aeroApp).verdict == .elsewhere, "a Terminal session, Aero in front: elsewhere")
    expect(look(terminal, front: aeroApp, tty: nil).verdict == .elsewhere, "the same with no tty: elsewhere")
    expect(look(iterm, front: "com.microsoft.VSCode").verdict == .elsewhere, "an iTerm session, VS Code in front: elsewhere")
    expect(look(iterm, front: terminalApp, tab: "/dev/ttys003").verdict == .elsewhere, "an iTerm session, Terminal in front: elsewhere")
    expect(look(aeroShell, front: terminalApp, tab: "/dev/ttys003").verdict == .elsewhere, "an Aero session, Terminal in front: elsewhere")
    for env in [["TERM_PROGRAM": "tmux"], ["TERM_PROGRAM": "vscode"], [:]] {
        let p = look(env, front: aeroApp)
        expect(p.verdict == .watching && p.watching == nil && p.unsure == nil, "unknown home \(env): as before")
    }
    for front in [aeroApp, "me.mustafarslan.aero.dev"] {
        let p = look(aeroShell, front: front)
        expect(p.verdict == .watching && p.watching == nil && p.unsure == true, "an Aero session, \(front) in front: watching, unsure")
    }
    let inIterm = look(iterm, front: "com.googlecode.iterm2")
    expect(inIterm.verdict == .watching && inIterm.unsure == nil, "its own unreadable terminal in front: watching")
    expect(look(terminal, front: terminalApp, tab: "/dev/ttys003").watching == true, "Terminal's own tab in front: watching")
    expect(look(terminal, front: terminalApp, tab: "/dev/ttys004").watching == false, "another Terminal tab in front: not watching")
    expect(look(terminal, front: terminalApp).verdict == .watching, "Terminal's tab unreadable: watching")
    expect(look([:], front: terminalApp, tab: "/dev/ttys004").watching == false, "unknown home: Terminal's tab check as before")
    expect(look(terminal, front: nil).watching == nil, "front app unknown: can't tell")
    // A multiplexer can carry another terminal's TERM_PROGRAM: the home is unknown.
    for mux in ["TMUX", "STY"] {
        let env = terminal.merging([mux: "x"]) { a, _ in a }
        expect(SessionHome.app(env: env) == nil, "home: unknown under \(mux)")
        let p = look(env, front: aeroApp)
        expect(p.verdict == .watching && p.unsure == nil, "under \(mux), Aero in front: as an unknown home")
        expect(SessionHome.app(env: terminal.merging([mux: ""]) { a, _ in a }) == .terminal(terminalApp), "home: an empty \(mux)")
        expect(SessionHome.app(env: aeroShell.merging([mux: "x"]) { a, _ in a }) == .aero, "home: an Aero shell goes before \(mux)")
    }
    // Another app in front of a known home. Elsewhere only when a session running in that app would say so.
    let marking = [terminalApp, "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.github.wez.wezterm",
                   "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", aeroApp, "me.mustafarslan.aero.dev"]
    let silent = Presence.terminalApps.subtracting(marking).sorted() + ["com.jetbrains.goland"]
    expect(["net.kovidgoyal.kitty", "org.alacritty"].allSatisfy(silent.contains), "kitty and Alacritty don't mark their sessions")
    for (env, own) in [(terminal, terminalApp), (iterm, "com.googlecode.iterm2"), (aeroShell, aeroApp)] {
        let home = SessionHome.app(env: env)!
        expect(look(env, front: "com.apple.Safari").verdict == .elsewhere, "\(home), not a terminal in front: elsewhere")
        for front in marking where !home.isApp(front) {
            let p = look(env, front: front, tab: "/dev/ttys003")
            expect(p.watching == false && p.verdict == .elsewhere && p.unsure == nil, "\(home), \(front) in front: elsewhere")
        }
        for front in silent {
            let p = look(env, front: front)
            expect(p.watching == nil && p.verdict == .watching && p.unsure == true, "\(home), \(front) in front: unsure")
        }
        expect(!home.isApp(own) || look(env, front: own).unsure == (home == .aero ? true : nil), "\(home), its own app: unsure only for Aero")
    }
    // JetBrains, kitty and Alacritty with a TERM_PROGRAM inherited from Terminal: never a hold while one is in front.
    for front in ["com.jetbrains.goland", "net.kovidgoyal.kitty", "org.alacritty"] {
        for tty in ["/dev/ttys003", nil] {
            expect(look(terminal, front: front, tty: tty).verdict != .elsewhere, "inherited Apple_Terminal, \(front): not elsewhere")
        }
    }
    // What `notify presence` prints.
    let unsureJSON = look(aeroShell, front: aeroApp).json
    expect(unsureJSON["unsure"] as? Bool == true && unsureJSON["verdict"] as? String == "watching"
           && unsureJSON["watching"] == nil, "json: unsure")
    let sureJSON = look(terminal, front: aeroApp).json
    expect(sureJSON["unsure"] == nil && sureJSON["watching"] as? Bool == false && sureJSON["verdict"] as? String == "elsewhere"
           && sureJSON["frontApp"] as? String == aeroApp && sureJSON["idleSeconds"] as? Int == 9
           && sureJSON["locked"] as? Bool == false, "json: every other key, no unsure")
    close(fd)
    try? FileManager.default.removeItem(atPath: dir)
    expect(Aero.ownerPID(["AERO_HOOK_PID": "4242"]) == 4242, "Aero: owner pid read")
    expect(Aero.ownerPID([:]) == nil && Aero.ownerPID(["AERO_HOOK_PID": "x"]) == nil
           && Aero.ownerPID(["AERO_HOOK_PID": "1"]) == nil, "Aero: no, bad or launchd owner pid")
    expect(Aero.isAeroBundle("me.mustafarslan.aero") && Aero.isAeroBundle("me.mustafarslan.aero.dev")
           && Aero.isAeroBundle("me.mustafarslan.aero.selftest"), "Aero: the new ids")
    expect(!Aero.isAeroBundle("me.mustafarslan.aerosmith") && !Aero.isAeroBundle("me.mustafarslan.notify"), "Aero: new-id lookalikes")
    expect(Aero.isAeroBundle("com.mustafarslan.aero") && Aero.isAeroBundle("com.mustafarslan.aero.dev"),
           "Aero: release and dev bundle ids")
    expect(!Aero.isAeroBundle("com.mustafarslan.aerosmith") && !Aero.isAeroBundle("com.apple.Terminal")
           && !Aero.isAeroBundle(nil), "Aero: a reused pid with another app is not Aero")
    // The row link (AERO_ROW_URL): exactly Aero's form, for this terminal's own row.
    let row = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    expect(Aero.rowLink(["AERO_WORKTREE_ID": row, "AERO_ROW_URL": "aero://row/" + row])?.absoluteString == "aero://row/" + row,
           "Aero: the row link, prod")
    expect(Aero.rowLink(["AERO_WORKTREE_ID": row, "AERO_ROW_URL": "aero-dev://row/" + row])?.absoluteString == "aero-dev://row/" + row,
           "Aero: the row link, Debug")
    expect(Aero.rowLink(["AERO_WORKTREE_ID": row]) == nil, "Aero: no row link (an older Aero, a lane, a run)")
    expect(Aero.rowLink(["AERO_ROW_URL": "aero://row/" + row]) == nil, "Aero: a row link with no worktree id")
    expect(Aero.rowLink(["AERO_WORKTREE_ID": row, "AERO_ROW_URL": "aero://row/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"]) == nil,
           "Aero: a row link for another row")
    expect(Aero.rowLink(["AERO_WORKTREE_ID": row.uppercased(), "AERO_ROW_URL": "aero://row/" + row.uppercased()]) == nil,
           "Aero: an uppercase id (Aero refuses it)")
    for bad in ["https://row/" + row, "aero://row/" + row + "/", "aero://row/" + row + "?x=1", " aero://row/" + row,
                "aero://row/" + row + "\n", "aero://ROW/" + row, "javascript://row/" + row] {
        expect(Aero.rowLink(["AERO_WORKTREE_ID": row, "AERO_ROW_URL": bad]) == nil, "Aero: refuses the row link \(bad.debugDescription)")
    }
    expect(Aero.rowLink(["AERO_WORKTREE_ID": "wt1", "AERO_ROW_URL": "aero://row/wt1"]) == nil, "Aero: a worktree id that isn't a UUID")
    // The scheme the owning Aero registers: a Debug Aero (.dev, .selftest) takes aero-dev, a release Aero aero; the other is refused there.
    expect(Aero.rowLinkScheme(forBundle: "me.mustafarslan.aero") == "aero" && Aero.rowLinkScheme(forBundle: "com.mustafarslan.aero") == "aero",
           "Aero: a release Aero's scheme")
    expect(Aero.rowLinkScheme(forBundle: "me.mustafarslan.aero.dev") == "aero-dev"
           && Aero.rowLinkScheme(forBundle: "me.mustafarslan.aero.selftest") == "aero-dev", "Aero: a Debug Aero's scheme")
    expect(Aero.rowLinkScheme(forBundle: "me.mustafarslan.aerosmith") == nil && Aero.rowLinkScheme(forBundle: nil) == nil,
           "Aero: no scheme for another app")
    let prodLink = Aero.rowLink(["AERO_WORKTREE_ID": row, "AERO_ROW_URL": "aero://row/" + row])!
    expect(Aero.rowLink(prodLink, fits: "me.mustafarslan.aero") && !Aero.rowLink(prodLink, fits: "me.mustafarslan.aero.dev"),
           "Aero: a release link goes only to a release Aero")
} catch { expect(false, "aero setup: \(error)") }

// Presence: whether an approval banner may hold Claude's prompt back.
expect(Presence(locked: true, idleSeconds: 0, frontApp: "com.apple.Safari", watching: false).verdict == .away, "locked: away")
// tmux or screen shown in a Terminal tab: the pane's tty is never the tab's, so no banner may hold its prompt.
let pane = Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Terminal", home: nil, tty: "/dev/ttys009", multiplexed: true) { "/dev/ttys001" }
expect(pane.verdict == .watching && pane.unsure == true, "a multiplexer's pane, Terminal in front: unsure, no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Safari", home: nil, tty: "/dev/ttys009", multiplexed: true) { nil }.verdict == .elsewhere, "a multiplexer's pane, another app in front: elsewhere")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Terminal", home: nil, tty: "/dev/ttys009") { "/dev/ttys001" }.verdict == .elsewhere, "no multiplexer, another tab in front: elsewhere")
expect(SessionHome.isMultiplexed(["TMUX": "/tmp/t,1,0"]) && SessionHome.isMultiplexed(["STY": "1.x"]) && !SessionHome.isMultiplexed(["TMUX": ""]) && !SessionHome.isMultiplexed([:]), "TMUX or STY: multiplexed")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Terminal", watching: true).verdict == .watching, "this tab in front: watching")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Terminal", watching: false).verdict == .elsewhere, "another Terminal tab: elsewhere")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.googlecode.iterm2", watching: nil).verdict == .watching, "a terminal Notify can't read: no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.apple.Safari", watching: false).verdict == .elsewhere, "another app: elsewhere")
expect(Presence(locked: false, idleSeconds: 9, frontApp: nil, watching: nil).verdict == .elsewhere, "nothing known: elsewhere")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.jetbrains.goland", watching: nil).verdict == .watching, "an IDE's terminal: no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.microsoft.VSCode", watching: nil).verdict == .watching, "VS Code: no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.mustafarslan.aero.selftest", watching: nil).verdict == .watching, "any Aero build: no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "me.mustafarslan.aero", watching: nil).verdict == .watching, "Aero's new id: no hold")
expect(Presence(locked: false, idleSeconds: 9, frontApp: "com.mustafarslan.aerosmith", watching: nil).verdict == .elsewhere, "not Aero: a lookalike id")
expect(try parseArguments(["presence"]) == .presence(tty: nil), "presence")
expect(try parseArguments(["presence", "--tty", "/dev/ttys003"]) == .presence(tty: "/dev/ttys003"), "presence --tty")
expectThrows("presence with a stray arg") { _ = try parseArguments(["presence", "x"]) }

// The frozen-banner counter: verdicts, action names, the report, and the command.
expect(Freeze.verdict(expected: ["Yes", "No"], seen: ["AXPress", "Show Details", "No", "Yes", "Close"]) == .ok, "freeze: buttons there")
expect(Freeze.verdict(expected: ["Yes", "No"], seen: ["AXPress"]) == .frozen, "freeze: no buttons")
expect(Freeze.verdict(expected: ["Yes", "No", "Open session"], seen: ["Open session"]) == .partial, "freeze: options gone, Open session left = partial, not ok")
expect(Freeze.verdict(expected: ["Yes"], seenOnEach: [["AXPress"], ["Yes"]]) == .ok, "freeze: a stack, one fine banner decides")
expect(Freeze.verdict(expected: ["Yes"], seenOnEach: []) == .notOnScreen, "freeze: none found")
expect(Freeze.isOurs(texts: ["Ship it?", "Build 12 passed all checks and is ready"], title: "Ship it?", message: "Build 12 passed all checks and is ready"), "freeze: own banner matched")
expect(Freeze.isOurs(texts: ["pr-pulse: Ship it?", "Build 12 passed all…"], title: "Ship it?", message: "Build 12 passed all checks\nand is ready"), "freeze: sender prefix, cut-off message")
expect(!Freeze.isOurs(texts: ["Ship it?", "Something else entirely"], title: "Ship it?", message: "Build 12 passed"), "freeze: same title, other message: not ours")
expect(!Freeze.isOurs(texts: ["Ship it?"], title: "Ship it?", message: "Build 12 passed"), "freeze: title alone is not enough")
expect(!Freeze.isOurs(texts: ["Ship it?", "B…"], title: "Ship it?", message: "Build 12 passed"), "freeze: a too-short prefix is not enough")
expect(Freeze.verdict(expected: ["Yes", "No"], seen: []) == .frozen, "freeze: no actions at all")
expect(Freeze.verdict(expected: ["Yes"], seen: nil) == .notOnScreen, "freeze: not on screen is not frozen")
expect(Freeze.verdict(expected: [], seen: ["AXPress"]) == .ok, "freeze: a plain notice has nothing to miss")
expect(Freeze.actionLabel("Name:Open session\nTarget:0x0\nSelector:(null)") == "Open session", "freeze: Name: prefix")
expect(Freeze.actionLabel("AXPress") == "AXPress", "freeze: plain action name")
do {
    let lines = [
        #"{"time":"t1","notice":"a","trigger":"shown","verdict":"ok","expected":["Yes"],"seen":["Yes"]}"#,
        #"{"time":"t2","notice":"b","trigger":"shown","verdict":"frozen","expected":["Yes"],"seen":[]}"#,
        #"{"time":"t3","notice":"b","trigger":"manual","verdict":"frozen","expected":["Yes"],"seen":[]}"#,
        #"{"time":"t4","notice":"c","trigger":"shown","verdict":"not-on-screen","expected":["Yes"]}"#,
        "not json",
    ]
    let r = Freeze.report(lines)
    expect(r.checks == 4 && r.counts[.frozen] == 2 && r.frozenNotices == 1 && r.counts[.notOnScreen] == 1
           && r.since == "t1", "freeze: report counts")
    let enc = String(data: try! JSONEncoder().encode(Freeze.Record(time: "t", notice: "n", trigger: "shown",
                     verdict: .ok, expected: ["Yes"], seen: ["Yes"])), encoding: .utf8)!
    expect(!enc.contains("title") && !enc.contains("message"), "freeze: a record holds no title or message")
}
expect(try parseArguments(["freeze-check"]) == .freezeCheck("status"), "freeze-check defaults to status")
expect(try parseArguments(["freeze-check", "now"]) == .freezeCheck("now"), "freeze-check now")
expectThrows("freeze-check bad action") { _ = try parseArguments(["freeze-check", "x"]) }

// Customization: sound names, level, profiles (explicit flags win), an older agent's status.
if let (r, _) = post(["--message", "m", "--sound", "Glass"]) { expect(r.sound && r.soundName == "Glass", "--sound NAME") }
if let (r, _) = post(["--message", "m", "--sound", "default"]) { expect(r.sound && r.soundName == nil, "--sound default") }
if let (r, _) = post(["--message", "m", "--level", "time-sensitive"]) { expect(r.level == "timeSensitive", "--level time-sensitive") }
if let (r, _) = post(["--message", "m", "--level", "passive"]) { expect(r.level == "passive", "a plain notice may be passive") }
expectThrows("passive question") { _ = try parseArguments(["--message", "m", "--actions", "a", "--level", "passive"]) }
expectThrows("bad level") { _ = try parseArguments(["--message", "m", "--level", "loud"]) }
do {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("np-\(getpid())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(#"{"sender":{"name":"pr-pulse","image":"/l.png"},"sound":"Glass","level":"active","timeout":300}"#.utf8)
        .write(to: dir.appendingPathComponent("pp.json"))
    setenv("NOTIFY_PROFILES", dir.path, 1)
    if let (r, _) = post(["--message", "m", "--profile", "pp"]) {
        expect(r.senderName == "pr-pulse" && r.senderImagePath == "/l.png" && r.soundName == "Glass"
               && r.level == "active" && r.timeout == 300, "profile fills the gaps")
    } else { expect(false, "profile post parses") }
    if let (r, _) = post(["--message", "m", "--profile", "pp", "--sender-name", "me", "--timeout", "5", "--sound", "none"]) {
        expect(r.senderName == "me" && r.timeout == 5 && !r.sound, "explicit flags beat the profile")
    }
    expectThrows("unknown profile") { _ = try parseArguments(["--message", "m", "--profile", "nope"]) }
    expectThrows("bad profile id") { _ = try parseArguments(["--message", "m", "--profile", "../x"]) }
    if let a = try? askReq(#"{"message":"q","profile":"pp","sender":{"name":"me"}}"#) {
        expect(a.sender?.name == "me" && a.sender?.image == "/l.png" && a.timeout == 300 && a.sound?.name == "Glass",
               "ask: request beats profile, profile fills the rest")
        let n = Ask.notice(a, sessionName: nil, sessionKnown: false)
        expect(n.soundName == "Glass" && n.sound, "ask: profile sound reaches the notice")
    } else { expect(false, "ask with profile parses") }
    expectThrows("ask passive") { _ = try askReq(#"{"message":"q","level":"passive"}"#) }
    expect((try? askReq(#"{"message":"q","sound":false}"#))?.sound == .on(false), "ask: sound false")
    unsetenv("NOTIFY_PROFILES")
} catch { expect(false, "profile setup: \(error)") }
// A 0.3/0.4 agent's status (no newer fields) still decodes, so the command can replace that agent.
let oldStatus = #"{"authorization":"authorized","alertStyle":"alert","version":"0.3.0","api":1,"showing":0,"waiting":0}"#
expect((try? JSONDecoder().decode(AgentStatus.self, from: Data(oldStatus.utf8)))?.version == "0.3.0", "older agent status decodes")

// An answer to a question that has ended: the person is told, a stray click isn't reported.
do {
    let reply = LateAnswer.notice(wasQuestion: true, action: .reply(" ship it\n"), title: "Deploy?")
    expect(reply?.title == "Your answer was not sent", "late reply: told it wasn't sent")
    expect(reply?.body == "“Deploy?” had already ended.\nYou wrote: ship it", "late reply: the typed text comes back")
    expect(LateAnswer.notice(wasQuestion: true, action: .reply("  "), title: "Deploy?")?.body
           == "“Deploy?” had already ended.", "late empty reply: no 'You wrote'")
    expect(LateAnswer.notice(wasQuestion: true, action: .button, title: "Deploy?")?.body
           == "“Deploy?” had already ended.", "late button: told")
    expect(LateAnswer.notice(wasQuestion: true, action: .bannerClick, title: "Deploy?") == nil, "late banner click: silent")
    expect(LateAnswer.notice(wasQuestion: true, action: .dismiss, title: "Deploy?") == nil, "late Close: silent")
    expect(LateAnswer.notice(wasQuestion: false, action: .reply("x"), title: "Done") == nil, "plain notice: silent")
    expect(LateAnswer.notice(wasQuestion: false, action: .button, title: "Done") == nil, "plain notice button: silent")
}

print(failures == 0 ? "ok: \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
