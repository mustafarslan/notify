import Foundation

/// `notify ask`: the agent-native way to ask the person something. One JSON request in (stdin, a
/// file, or one argument), one JSON answer out, and exit 0 for every human outcome, so a caller
/// running it in the background is woken with the answer instead of a "failed" notice.
///
///   {"title": "Merge #123?", "message": "Approved, CI green.",
///    "options": ["Merge", "Not yet"], "allow_text": true, "details": "…",
///    "timeout": 300, "group": "q", "sound": true,
///    "sender": {"name": "pr-pulse", "image": "/path/logo.png"},
///    "session": {"id": "…", "name": "…"}, "open_session": true}
public struct AskRequest: Codable, Equatable, Sendable {
    public struct Sender: Codable, Equatable, Sendable {
        public var name: String?
        public var image: String?
        public init(name: String? = nil, image: String? = nil) { self.name = name; self.image = image }
    }

    public struct Session: Codable, Equatable, Sendable {
        public var id: String?
        public var name: String?
        public init(id: String? = nil, name: String? = nil) { self.id = id; self.name = name }
    }

    public var title: String?
    public var message: String
    public var options: [String]?
    public var allowText: Bool?
    public var replyPlaceholder: String?
    public var details: String?
    public var timeout: Int?
    public var group: String?
    public var sound: SoundSetting?
    public var level: String?
    public var profile: String?
    public var sender: Sender?
    public var session: Session?
    public var openSession: Bool?

    enum CodingKeys: String, CodingKey {
        case title, message, options, details, timeout, group, sound, level, profile, sender, session
        case allowText = "allow_text", replyPlaceholder = "reply_placeholder", openSession = "open_session"
    }

    public init(title: String? = nil, message: String, options: [String]? = nil, allowText: Bool? = nil,
                replyPlaceholder: String? = nil, details: String? = nil, timeout: Int? = nil, group: String? = nil,
                sound: SoundSetting? = nil, level: String? = nil, profile: String? = nil, sender: Sender? = nil,
                session: Session? = nil, openSession: Bool? = nil) {
        self.level = level
        self.profile = profile
        self.title = title
        self.message = message
        self.options = options
        self.allowText = allowText
        self.replyPlaceholder = replyPlaceholder
        self.details = details
        self.timeout = timeout
        self.group = group
        self.sound = sound
        self.sender = sender
        self.session = session
        self.openSession = openSession
    }
}

/// The answer `notify ask` prints.
public struct AskResult: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// picked an option: `answer` and `index` (0-based, into the request's options)
        case answered
        /// typed a reply: `answer`
        case typed
        /// closed the notification without answering
        case closed
        /// no answer within `timeout` seconds
        case timeout
        /// clicked "Open session": the asking session was brought forward; ask again or wait
        case openedSession = "opened_session"
        /// taken away by `notify --remove` or a newer notice in the same group
        case removed
    }

    public var status: Status
    public var answer: String?
    public var index: Int?
    public var session: String?

    public init(_ status: Status, answer: String? = nil, index: Int? = nil, session: String? = nil) {
        self.status = status
        self.answer = answer
        self.index = index
        self.session = session
    }
}

public enum Ask {
    public static let maxOptions = 10           // macOS showed all 10 in full (tested 2026-11-14)
    public static let detailsLabel = "Details…"
    public static let openSessionLabel = "Open session"
    public static let backLabel = "Back"

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case badJSON(String), emptyMessage, tooManyOptions(Int), emptyOption, reservedOption(String), badTimeout
        case badLevel, passiveQuestion, badProfile(String)

        public var description: String {
            switch self {
            case .badJSON(let why): return "the request isn't valid JSON: \(why)"
            case .emptyMessage: return "\"message\" is required"
            case .tooManyOptions(let n): return "at most \(Ask.maxOptions) options (got \(n))"
            case .emptyOption: return "an option is empty"
            case .reservedOption(let o): return "\"\(o)\" is reserved; pick another label"
            case .badTimeout: return "\"timeout\" must be 0 (none) or more seconds"
            case .badLevel: return "\"level\" is passive, active or timeSensitive"
            case .passiveQuestion: return "a question can't be passive: it would arrive without sound or a screen wake"
            case .badProfile(let why): return why
            }
        }
    }

    /// Decodes and checks a request. Refuses rather than truncates: a caller must know.
    public static func parse(_ data: Data) throws -> AskRequest {
        let req: AskRequest
        do { req = try JSONDecoder().decode(AskRequest.self, from: data) } catch {
            throw Problem.badJSON(String(describing: error).prefix(160).description)
        }
        if req.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Problem.emptyMessage }
        let opts = req.options ?? []
        if opts.count > maxOptions { throw Problem.tooManyOptions(opts.count) }
        if opts.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { throw Problem.emptyOption }
        if let r = opts.first(where: { [detailsLabel, openSessionLabel, backLabel].contains($0) }) {
            throw Problem.reservedOption(r)
        }
        if let t = req.timeout, t < 0 { throw Problem.badTimeout }
        if let l = req.level {
            guard NoticeRequest.levels.contains(l) else { throw Problem.badLevel }
            if l == "passive" { throw Problem.passiveQuestion }   // every ask is a question
        }
        if let id = req.profile {
            do { return merge(req, try Profiles.load(id)) } catch { throw Problem.badProfile("\(error)") }
        }
        return req
    }

    /// Profile values fill only what the request left out.
    static func merge(_ req: AskRequest, _ p: Profile) -> AskRequest {
        var r = req
        if r.sender == nil, let s = p.sender { r.sender = AskRequest.Sender(name: s.name, image: s.image) }
        else if var s = r.sender {
            if s.name == nil { s.name = p.sender?.name }
            if s.image == nil { s.image = p.sender?.image }
            r.sender = s
        }
        if r.sound == nil { r.sound = p.sound }
        if r.level == nil, let l = p.level, l != "passive" { r.level = l }
        if r.timeout == nil { r.timeout = p.timeout }
        return r
    }

    /// The buttons, in order: Details… first (a stray keystroke that picks the first item never
    /// answers), then the options, then Open session.
    public static func buttons(_ req: AskRequest, sessionKnown: Bool) -> [String] {
        var b: [String] = []
        if let d = req.details, !d.isEmpty { b.append(detailsLabel) }
        b += req.options ?? []
        if sessionKnown && (req.openSession ?? true) { b.append(openSessionLabel) }
        return b
    }

    /// The summary notification for a request.
    public static func notice(_ req: AskRequest, sessionName: String?, sessionKnown: Bool) -> NoticeRequest {
        let wantsText = req.allowText ?? (req.options ?? []).isEmpty
        var subtitle: String? = nil
        if let n = sessionName, !n.isEmpty { subtitle = "from \(n)" }
        return NoticeRequest(title: req.title ?? req.sender?.name ?? "Question", subtitle: subtitle,
                             message: req.message, actions: buttons(req, sessionKnown: sessionKnown),
                             replyPlaceholder: wantsText ? (req.replyPlaceholder ?? "Your answer…") : nil,
                             timeout: req.timeout ?? 0, group: req.group, sound: req.sound?.enabled ?? true,
                             senderName: req.sender?.name, senderImagePath: req.sender?.image,
                             soundName: req.sound?.name, level: req.level)
    }

    /// The details notification: the details text, the same options, Back and Open session.
    public static func detailsNotice(_ req: AskRequest, sessionName: String?, sessionKnown: Bool) -> NoticeRequest {
        var n = notice(req, sessionName: sessionName, sessionKnown: sessionKnown)
        n.message = req.details ?? req.message
        n.actions = [backLabel] + (req.options ?? []) + (sessionKnown && (req.openSession ?? true) ? [openSessionLabel] : [])
        n.sound = false
        return n
    }

    /// The asking Claude session, when it is live: its name, and how to bring it forward (true when
    /// something actually came forward).
    public struct LiveSession {
        public let name: String
        public let open: () -> Bool
        public init(name: String, open: @escaping () -> Bool) { self.name = name; self.open = open }
    }

    /// Shows the question (and its Details on request), waits, and returns the answer. `post` hands
    /// one notice over and returns how it ended; `live` is nil when the session can't be brought
    /// forward, and then no Open session button is offered. `opened_session` means something came
    /// forward: when opening fails, the question comes back without the button.
    public static func perform(_ req: AskRequest, sessionID: String?, live: LiveSession?,
                               post: (NoticeRequest) -> NoticeResult) -> AskResult {
        var live = live
        let sessionName = req.session?.name ?? live.flatMap { $0.name.isEmpty ? nil : $0.name }
        // A notice whose only button is Open session ("Claude needs you"): a click on its body
        // means the same, as with a message banner. A real question keeps the question up instead.
        let onlyOpens = (req.options ?? []).isEmpty && !(req.allowText ?? true) && (req.details ?? "").isEmpty
            && (req.openSession ?? true)
        var showDetails = false
        for _ in 0..<8 {   // summary ⇄ details a few times at most
            let notice = showDetails
                ? detailsNotice(req, sessionName: sessionName, sessionKnown: live != nil)
                : self.notice(req, sessionName: sessionName, sessionKnown: live != nil)
            let r = post(notice)
            // A notice with nothing to answer (no buttons, no reply box): a click on it dismisses it.
            if r.activationType == .contentsClicked && !notice.isQuestion {
                return AskResult(.closed, session: sessionID)
            }
            var wantsOpen = r.activationType == .contentsClicked && onlyOpens && live != nil
            switch step(r, req, session: sessionID) {
            case .done(let res): return res
            case .showDetails: showDetails = true
            case .showSummary: showDetails = false
            case .openSession: wantsOpen = true
            }
            if wantsOpen {
                if live?.open() == true { return AskResult(.openedSession, session: sessionID) }
                live = nil   // it couldn't be brought forward: ask again, without the button
                showDetails = false
            }
        }
        return AskResult(.closed, session: sessionID)
    }

    /// Maps a notification's ending to the ask answer. nil: show the summary again (Back).
    public enum Step: Equatable { case done(AskResult), showDetails, showSummary, openSession }

    public static func step(_ r: NoticeResult, _ req: AskRequest, session: String?) -> Step {
        switch r.activationType {
        case .replied: return .done(AskResult(.typed, answer: r.activationValue ?? "", session: session))
        case .closed: return .done(AskResult(.closed, session: session))
        case .contentsClicked: return .showSummary   // a click on the body: keep the question up
        case .timeout: return .done(AskResult(.timeout, session: session))
        case .removed: return .done(AskResult(.removed, session: session))
        case .error: return .done(AskResult(.closed, session: session))
        case .actionClicked:
            let v = r.activationValue ?? ""
            if v == detailsLabel { return .showDetails }
            if v == backLabel { return .showSummary }
            if v == openSessionLabel { return .openSession }
            if let i = (req.options ?? []).firstIndex(of: v) {
                return .done(AskResult(.answered, answer: v, index: i, session: session))
            }
            return .done(AskResult(.answered, answer: v, session: session))
        }
    }
}
