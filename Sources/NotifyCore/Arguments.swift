import Foundation

/// What the command line asks for.
public enum Command: Equatable, Sendable {
    case post(NoticeRequest, json: Bool)
    case remove(group: String)
    case version
    case doctor(json: Bool)
    case setup
    /// Put the `notify` command on PATH (a link to the copy inside Notify.app). user: ~/.local/bin
    /// instead of /usr/local/bin (which asks for an administrator password).
    case installCLI(user: Bool)
    /// notify ask: a JSON request from stdin (nil), a file, or one inline argument.
    case ask(file: String?, inline: String?)
    /// notify mcp: a stdio MCP server (tools ask and notify) for MCP apps.
    case mcp
    /// notify presence [--tty PATH]: where the person is (locked, idle, front app, watching that tty).
    case presence(tty: String?)
    /// notify freeze-check on|off|status|report|now: the frozen-banner counter.
    case freezeCheck(String)
    case help
}

public struct ArgumentError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Parses alerter-compatible flags, so a script written for alerter only changes the binary name.
///
///   notify --title T [--subtitle S] --message M [--actions a,b,c] [--dropdown-label L]
///          [--reply placeholder] [--close-label L] [--timeout N] [--group G] [--sound default]
///          [--app-icon PATH] [--exclusive] [--json]
///   notify --remove G
///   notify --version | doctor [--json] | setup | help
public func parseArguments(_ args: [String]) throws -> Command {
    if args.isEmpty { return .help }
    switch args[0] {
    case "--version", "-v", "version": return .version
    case "doctor": return .doctor(json: args.contains("--json"))
    case "setup": return .setup
    case "install-cli": return .installCLI(user: args.contains("--user"))
    case "mcp": return .mcp
    case "presence":
        let rest = Array(args.dropFirst())
        if rest.isEmpty { return .presence(tty: nil) }
        guard rest.count == 2, rest[0] == "--tty" else { throw ArgumentError("presence takes --tty PATH or nothing") }
        return .presence(tty: rest[1])
    case "freeze-check":
        let rest = Array(args.dropFirst())
        let action = rest.first ?? "status"
        guard rest.count <= 1, ["on", "off", "status", "report", "now"].contains(action) else {
            throw ArgumentError("freeze-check takes on, off, status, report or now")
        }
        return .freezeCheck(action)
    case "ask":
        let rest = Array(args.dropFirst())
        if rest.isEmpty { return .ask(file: nil, inline: nil) }
        if rest[0] == "--file" {
            guard rest.count == 2 else { throw ArgumentError("ask --file needs one path") }
            return .ask(file: rest[1], inline: nil)
        }
        guard rest.count == 1 else { throw ArgumentError("ask takes one JSON argument, --file PATH, or JSON on stdin") }
        return .ask(file: nil, inline: rest[0])
    case "help", "--help", "-h", "-help": return .help
    default: break
    }

    var req = NoticeRequest()
    var json = false
    var remove: String?
    var profile: String?
    var sawMessage = false
    var i = 0

    func value(_ flag: String) throws -> String {
        guard i + 1 < args.count else { throw ArgumentError("\(flag) needs a value") }
        i += 1
        return args[i]
    }

    while i < args.count {
        let flag = args[i]
        switch flag {
        case "--title", "-title": req.title = try value(flag)
        case "--subtitle", "-subtitle": req.subtitle = try value(flag)
        case "--message", "-message":
            req.message = try value(flag)
            sawMessage = true
        case "--actions", "-actions":
            req.actions = try value(flag).split(separator: ",", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        case "--reply", "-reply": req.replyPlaceholder = try value(flag)
        case "--close-label", "-closeLabel": req.closeLabel = try value(flag)
        case "--timeout", "-timeout":
            let raw = try value(flag)
            guard let n = Int(raw), n >= 0 else { throw ArgumentError("--timeout must be a whole number of seconds") }
            req.timeout = n
        case "--group", "-group": req.group = try value(flag)
        case "--sound", "-sound":
            let v = try value(flag)
            switch v.lowercased() {
            case "none", "off", "false": req.sound = false
            case "default", "on", "true": req.sound = true
            default: req.sound = true; req.soundName = v
            }
        case "--level":
            let v = try value(flag)
            let norm = v == "time-sensitive" ? "timeSensitive" : v
            guard NoticeRequest.levels.contains(norm) else { throw ArgumentError("--level is passive, active or time-sensitive") }
            req.level = norm
        case "--profile": profile = try value(flag)
        case "--remove", "-remove": remove = try value(flag)
        case "--json", "-json": json = true
        case "--exclusive": req.exclusive = true
        // alerter's --app-icon becomes the thumbnail image (macOS keeps the app icon per app).
        case "--image", "--app-icon", "-appIcon", "--content-image", "-contentImage": req.imagePath = try value(flag)
        case "--sender-name": req.senderName = try value(flag)
        case "--sender-image": req.senderImagePath = try value(flag)
        // Accepted for alerter compatibility; macOS draws its own Options menu.
        case "--dropdown-label", "-dropdownLabel", "--sender", "-sender":
            _ = try value(flag)
        default:
            throw ArgumentError("unknown option \(flag)")
        }
        i += 1
    }

    if let g = remove {
        guard !g.isEmpty else { throw ArgumentError("--remove needs a group") }
        return .remove(group: g)
    }
    guard sawMessage else { throw ArgumentError("--message is required") }
    if req.level == "passive" && req.isQuestion {
        throw ArgumentError("a question can't be passive: it would arrive without sound or a screen wake")
    }
    if let profile { req = try Profiles.apply(profile, to: req, explicit: Set(args)) }
    return .post(req, json: json)
}

public let usage = """
notify \(notifyVersion) (api \(notifyAPIVersion)) — macOS notifications with buttons, for scripts

  notify --title T --message M [--subtitle S] [--actions a,b,c] [--reply placeholder]
         [--timeout seconds] [--group G] [--sound default] [--image PATH] [--exclusive] [--json]
         [--sender-name NAME] [--sender-image PATH] [--sound NAME] [--level passive|active|time-sensitive]
         [--profile ID]
      Shows a notification and waits for the answer. With --json it prints
      {"activationType": actionClicked|replied|closed|timeout|contentsClicked, "activationValue": …}
  notify --remove G         take away the notification in group G
  notify doctor [--json]    permission, notification style, agent
  notify setup              allow notifications and pick the Alerts style
  notify install-cli [--user]   link this command into /usr/local/bin (or ~/.local/bin)

For agents — ask the person and get a JSON answer (exit 0 for every human outcome):
  notify ask '{"message": "Merge #123?", "options": ["Merge", "Not yet"], "timeout": 300}'
  notify ask --file request.json        echo '{…}' | notify ask
  Prints {"status": answered|typed|closed|timeout|opened_session|removed, "answer": …, "index": …}.
  notify mcp     a stdio MCP server with the tools ask and notify (for Claude Desktop, Cursor, …)
  Fields: title, message, options (≤10), multi (pick several), allow_text, reply_placeholder, details, timeout, group,
  sound, sender {name, image}, session {id, name, new_in} (default: this Claude Code session), open_session.

--sender-name / --sender-image say who the notice is from (your plugin, skill or agent). A
Developer ID build shows them on the left of the notification; otherwise the name leads the
title and the image is the thumbnail. --image sets the thumbnail (alerter's --app-icon too).
Also accepted for alerter compatibility: --dropdown-label, --close-label, --sender.
"""
