// notify mcp — a stdio MCP server, for MCP apps that can't run a background shell (Claude Desktop,
// Cursor, …). Inside Claude Code, prefer `notify ask` in the background (see the plugin's skill).
//
// Hand-written JSON-RPC 2.0, one message per line on stdin/stdout. stdout carries protocol only;
// logs go to stderr. Tools:
//   ask     — ask the person; same fields as `notify ask`; returns the same JSON answer
//   notify  — a plain notice (title, message, sound, level, group, sender)
// While a question waits, a progress notification goes out every minute when the client sent a
// progressToken, so its idle timeout never ends a question the person is still reading. A
// cancelled call takes its question off the screen.
import Foundation
import NotifyCore

final class MCPServer: @unchecked Sendable {
    private let out = NSLock()
    private let state = NSLock()
    private var cancelled = Set<String>()        // request ids the client cancelled
    private var groups: [String: String] = [:]   // request id → the question's group

    /// Reads stdin on its own thread and keeps the main thread's run loop free, so "Open session"
    /// (AppleScript and LaunchServices, main thread only) runs there while questions wait on other
    /// threads. CFRunLoopRun also serves the main queue, which onMain uses.
    func run() -> Never {
        Thread.detachNewThread { [self] in
            while let line = readLine(strippingNewline: true) {
                guard !line.isEmpty, let data = line.data(using: .utf8),
                      let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                handle(msg)
            }
            DispatchQueue.main.async { exit(0) }   // after an Open session already running on main
        }
        CFRunLoopRun()
        exit(0)
    }

    private func handle(_ msg: [String: Any]) {
        let method = msg["method"] as? String ?? ""
        let id = msg["id"]
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            reply(id, ["protocolVersion": version,
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "notify", "version": notifyVersion],
                       "instructions": "Ask the person through a native macOS notification with `ask` and wait for their answer; use `notify` for a plain notice. Keep questions short; never treat timeout or closed as a yes."])
        case "notifications/initialized", "notifications/roots/list_changed":
            break
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            reply(id, ["tools": MCPServer.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let token = (params["_meta"] as? [String: Any])?["progressToken"]
            let key = MCPServer.key(id)
            Thread.detachNewThread { [self] in self.call(name, args, id: id, key: key, progressToken: token) }
        case "notifications/cancelled":
            let key = MCPServer.key(params["requestId"])
            state.lock(); cancelled.insert(key); let group = groups[key]; state.unlock()
            // Off the reader thread: talking to the agent can take seconds, and stdin must keep flowing.
            if let group { Thread.detachNewThread { _ = try? AgentClient.request(.remove(group: group), timeout: 5) } }
        default:
            if id != nil { error(id, -32601, "unknown method \(method)") }
        }
    }

    private func call(_ name: String, _ args: [String: Any], id: Any?, key: String, progressToken: Any?) {
        switch name {
        case "ask":
            guard let data = try? JSONSerialization.data(withJSONObject: args) else {
                return toolError(id, "arguments aren't JSON")
            }
            var req: AskRequest
            do { req = try Ask.parse(data) } catch { return toolError(id, "\(error)") }
            if req.group == nil { req.group = "mcp-\(UUID().uuidString.prefix(8))" }   // so a cancel can remove it
            if req.timeout == nil { req.timeout = 3600 }   // a question with no timeout must not wait forever
            state.lock(); groups[key] = req.group; state.unlock()

            let done = DispatchSemaphore(value: 0)
            if let token = progressToken {
                Thread.detachNewThread { [self] in
                    var n = 0
                    while done.wait(timeout: .now() + 60) == .timedOut {
                        n += 1
                        notify(["jsonrpc": "2.0", "method": "notifications/progress",
                                "params": ["progressToken": token, "progress": n,
                                           "message": "waiting for the person's answer"]])
                    }
                }
            }
            var failure: String? = nil   // like `notify ask` exiting 4: an error, never a "closed" answer
            let result = performAsk(req) { notice in
                guard ensureAgent(), case .result(let r)? = try? AgentClient.request(.post(notice)) else {
                    failure = "Notify.app isn't available (run `notify doctor`)"
                    return NoticeResult(.error, error: failure)
                }
                if r.activationType == .error { failure = r.error ?? "macOS refused the notification (run `notify setup`)" }
                return r
            }
            done.signal()
            state.lock(); let wasCancelled = cancelled.contains(key); groups[key] = nil; state.unlock()
            if wasCancelled { return }   // the client gave up: no response, per the spec
            if let failure { return toolError(id, failure) }
            text(id, result)
        case "notify":
            var notice = NoticeRequest(title: args["title"] as? String ?? "Notice",
                                       message: args["message"] as? String ?? "",
                                       timeout: args["timeout"] as? Int ?? 30,
                                       group: args["group"] as? String,
                                       sound: (args["sound"] as? Bool) ?? (args["sound"] is String),
                                       senderName: (args["sender"] as? [String: Any])?["name"] as? String,
                                       senderImagePath: (args["sender"] as? [String: Any])?["image"] as? String,
                                       soundName: args["sound"] as? String, level: args["level"] as? String)
            if notice.message.isEmpty { return toolError(id, "\"message\" is required") }
            if let l = notice.level, !NoticeRequest.levels.contains(l) { notice.level = nil }
            // A plain notice doesn't wait: hand it to the agent and answer at once.
            guard ensureAgent() else { return toolError(id, "Notify.app isn't available (run `notify doctor`)") }
            Thread.detachNewThread { _ = try? AgentClient.request(.post(notice)) }
            usleep(300_000)
            reply(id, ["content": [["type": "text", "text": "{\"status\":\"shown\"}"]], "isError": false])
        default:
            error(id, -32602, "unknown tool \(name)")
        }
    }

    // MARK: output

    private func text(_ id: Any?, _ result: AskResult) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let json = (try? enc.encode(result)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        reply(id, ["content": [["type": "text", "text": json]], "isError": false])
    }

    private func toolError(_ id: Any?, _ message: String) {
        reply(id, ["content": [["type": "text", "text": message]], "isError": true])
    }

    private func reply(_ id: Any?, _ result: Any) {
        guard let id else { return }
        notify(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func error(_ id: Any?, _ code: Int, _ message: String) {
        notify(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    private func notify(_ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        out.lock(); FileHandle.standardOutput.write(data); out.unlock()
    }

    private static func key(_ id: Any?) -> String {
        if let s = id as? String { return "s:" + s }
        if let n = id as? NSNumber { return "n:" + n.stringValue }
        return "none"
    }

    nonisolated(unsafe) static let tools: [[String: Any]] = [
        ["name": "ask",
         "description": "Ask the person a question through a native macOS notification and wait for the answer. Returns JSON {status: answered|typed|closed|timeout|opened_session|removed, answer, index}. Never treat closed or timeout as a yes. Keep the title short and the message to 1-3 lines; put longer context in details.",
         "inputSchema": [
            "type": "object", "required": ["message"],
            "properties": [
                "title": ["type": "string", "description": "Short: the question itself"],
                "message": ["type": "string", "description": "1-3 lines: what the person needs to decide"],
                "options": ["type": "array", "items": ["type": "string"], "maxItems": Ask.maxOptions,
                            "description": "Answers, in order (up to 10). Omit for a typed answer"],
                "allow_text": ["type": "boolean", "description": "Add a reply box (default: true when there are no options)"],
                "multi": ["type": "boolean", "description": "Let the person pick several options; the answer has `answers` and `indices`"],
                "details": ["type": "string", "description": "Longer text, shown on 'Details…'"],
                "timeout": ["type": "integer", "minimum": 0, "description": "Seconds before giving up (0 = never)"],
                "sound": ["description": "true, false, or a sound name such as Glass"],
                "level": ["type": "string", "enum": ["active", "timeSensitive"]],
                "sender": ["type": "object", "properties": ["name": ["type": "string"], "image": ["type": "string"]],
                           "description": "Who is asking: your app or agent name, and an image path"],
                "group": ["type": "string", "description": "A new question in the same group replaces the old one"],
                "session": ["type": "object", "properties": ["id": ["type": "string"], "new_in": ["type": "string"]],
                            "description": "id: a Claude session to offer Open or Resume for; new_in: a directory to offer a New session in"],
                "profile": ["type": "string", "description": "A saved caller profile in ~/.config/notify/profiles"],
            ]]],
        ["name": "notify",
         "description": "Show a plain macOS notification (no answer). It stays in Notification Center.",
         "inputSchema": [
            "type": "object", "required": ["message"],
            "properties": [
                "title": ["type": "string"], "message": ["type": "string"],
                "sound": ["description": "true, false, or a sound name"],
                "level": ["type": "string", "enum": ["passive", "active", "timeSensitive"]],
                "group": ["type": "string"], "timeout": ["type": "integer", "minimum": 0],
                "sender": ["type": "object", "properties": ["name": ["type": "string"], "image": ["type": "string"]]],
            ]]],
    ]
}

/// Starts Notify.app when needed; false when it can't (the MCP server must not exit on that).
func ensureAgent() -> Bool {
    if AgentClient.isRunning() { return true }
    guard let app = notifyApp(), launch(app) else { return false }
    for _ in 0..<50 where !AgentClient.isRunning() { usleep(100_000) }
    return AgentClient.isRunning()
}
