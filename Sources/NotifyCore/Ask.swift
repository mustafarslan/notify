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
///
/// With "multi": true the person can pick several options: by number in the reply box ("1,3"), or
/// with checkboxes in the panel behind "Choose…".
public struct AskRequest: Codable, Equatable, Sendable {
    public struct Sender: Codable, Equatable, Sendable {
        public var name: String?
        public var image: String?
        public init(name: String? = nil, image: String? = nil) { self.name = name; self.image = image }
    }

    public struct Session: Codable, Equatable, Sendable {
        public var id: String?
        public var name: String?
        /// Offer "New session": starts claude in this directory, one Claude has worked in before.
        public var newIn: String?
        enum CodingKeys: String, CodingKey { case id, name, newIn = "new_in" }
        public init(id: String? = nil, name: String? = nil, newIn: String? = nil) {
            self.id = id; self.name = name; self.newIn = newIn
        }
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
    public var multi: Bool?

    enum CodingKeys: String, CodingKey {
        case title, message, options, details, timeout, group, sound, level, profile, sender, session, multi
        case allowText = "allow_text", replyPlaceholder = "reply_placeholder", openSession = "open_session"
    }

    public init(title: String? = nil, message: String, options: [String]? = nil, allowText: Bool? = nil,
                replyPlaceholder: String? = nil, details: String? = nil, timeout: Int? = nil, group: String? = nil,
                sound: SoundSetting? = nil, level: String? = nil, profile: String? = nil, sender: Sender? = nil,
                session: Session? = nil, openSession: Bool? = nil, multi: Bool? = nil) {
        self.multi = multi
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
    /// Only for a "multi" request: the picked labels (a text typed under "Other" comes last) and
    /// the 0-based indices of the picked options. `answer` then holds the labels joined with ", ".
    public var answers: [String]?
    public var indices: [Int]?

    public init(_ status: Status, answer: String? = nil, index: Int? = nil, session: String? = nil,
                answers: [String]? = nil, indices: [Int]? = nil) {
        self.answers = answers
        self.indices = indices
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
    public static let chooseLabel = "Choose…"
    public static let resumeLabel = "Resume session"
    public static let newSessionLabel = "New session"

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case badJSON(String), emptyMessage, tooManyOptions(Int), emptyOption, reservedOption(String), badTimeout
        case badLevel, passiveQuestion, badProfile(String), multiWithoutOptions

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
            case .multiWithoutOptions: return "\"multi\" needs \"options\""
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
        var reserved = [detailsLabel, openSessionLabel, backLabel]
        if req.session?.id != nil { reserved.append(resumeLabel) }
        if req.session?.newIn != nil { reserved.append(newSessionLabel) }
        if let r = opts.first(where: { reserved.contains($0) }) {
            throw Problem.reservedOption(r)
        }
        if req.multi == true && opts.isEmpty { throw Problem.multiWithoutOptions }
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

    static func isMulti(_ req: AskRequest) -> Bool { req.multi == true && !(req.options ?? []).isEmpty }

    /// A banner cuts a long body off, so a long list is also offered under Details….
    static func hasDetails(_ req: AskRequest) -> Bool {
        !(req.details ?? "").isEmpty || (isMulti(req) && (req.options ?? []).count > 3)
    }

    static func numbered(_ options: [String]) -> String {
        options.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    /// The buttons, in order: Details… first (a stray keystroke that picks the first item never
    /// answers), then the options, then Open session. A multi-select has no button per option (one
    /// tap would read as a single answer): Choose… opens the checkboxes and never answers by itself.
    public static func buttons(_ req: AskRequest, sessionKnown: Bool) -> [String] {
        var b: [String] = isMulti(req) ? [chooseLabel] : []
        if hasDetails(req) { b.append(detailsLabel) }
        if !isMulti(req) { b += req.options ?? [] }
        if sessionKnown && (req.openSession ?? true) { b.append(openSessionLabel) }
        return b
    }

    /// The summary notification for a request.
    public static func notice(_ req: AskRequest, sessionName: String?, sessionKnown: Bool) -> NoticeRequest {
        let multi = isMulti(req)
        let wantsText = multi || (req.allowText ?? (req.options ?? []).isEmpty)
        var subtitle: String? = nil
        if let n = sessionName, !n.isEmpty { subtitle = "from \(n)" }
        var n = NoticeRequest(title: req.title ?? req.sender?.name ?? "Question", subtitle: subtitle,
                              message: req.message, actions: buttons(req, sessionKnown: sessionKnown),
                              replyPlaceholder: wantsText ? (req.replyPlaceholder ?? (multi ? "Numbers, e.g. 1,3" : "Your answer…")) : nil,
                              timeout: req.timeout ?? 0, group: req.group, sound: req.sound?.enabled ?? true,
                              senderName: req.sender?.name, senderImagePath: req.sender?.image,
                              soundName: req.sound?.name, level: req.level)
        if multi {
            n.message += "\n" + numbered(req.options ?? [])
            n.choices = req.options
            n.prompt = req.message
        }
        return n
    }

    /// The details notification: the details text, the same options, Back and Open session.
    public static func detailsNotice(_ req: AskRequest, sessionName: String?, sessionKnown: Bool) -> NoticeRequest {
        var n = notice(req, sessionName: sessionName, sessionKnown: sessionKnown)
        let open = sessionKnown && (req.openSession ?? true) ? [openSessionLabel] : []
        if isMulti(req) {
            let details = (req.details ?? "").isEmpty ? req.message : req.details!
            n.message = details + "\n" + numbered(req.options ?? [])
            n.actions = [backLabel, chooseLabel] + open
        } else {
            n.message = req.details ?? req.message
            n.actions = [backLabel] + (req.options ?? []) + open
        }
        n.sound = false
        return n
    }

    /// "1,3" or "1 3" as 0-based indices into `count` options, in option order; nil when the text
    /// isn't such a list.
    static func picks(_ text: String, count: Int) -> [Int]? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
        let numbers = parts.compactMap { Int($0) }
        guard !parts.isEmpty, numbers.count == parts.count, numbers.allSatisfy({ (1...count).contains($0) }) else { return nil }
        return Set(numbers.map { $0 - 1 }).sorted()
    }

    /// The answer of a multi-select: the picked options, plus what was typed under "Other".
    static func chosen(_ indices: [Int], other: String?, _ req: AskRequest, session: String?) -> AskResult {
        let options = req.options ?? []
        let picked = Set(indices).filter { options.indices.contains($0) }.sorted()
        let typed = other?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if picked.isEmpty { return AskResult(.typed, answer: typed, session: session) }
        let answers = picked.map { options[$0] } + (typed.isEmpty ? [] : [typed])
        return AskResult(.answered, answer: answers.joined(separator: ", "), session: session,
                         answers: answers, indices: picked)
    }

    /// The asking Claude session, when it is live: its name, and how to bring it forward (true when
    /// something actually came forward).
    public struct LiveSession {
        public let name: String
        public let open: () -> Bool
        public init(name: String, open: @escaping () -> Bool) { self.name = name; self.open = open }
    }

    /// A button that starts Claude: "Resume session" or "New session". `place` is shown in the
    /// notice, so the person sees where it will run before clicking.
    public struct Launcher {
        public let label: String
        public let place: String
        public let open: () -> Bool
        public init(label: String, place: String, open: @escaping () -> Bool) {
            self.label = label; self.place = place; self.open = open
        }
    }

    /// Shows the question (and its Details on request), waits, and returns the answer. `post` hands
    /// one notice over and returns how it ended; `live` is nil when the session can't be brought
    /// forward, and then no Open session button is offered. `opened_session` means something came
    /// forward: when opening fails, the question comes back without the button.
    public static func perform(_ req: AskRequest, sessionID: String?, live: LiveSession?, launchers: [Launcher] = [],
                               post: (NoticeRequest) -> NoticeResult) -> AskResult {
        var live = live
        var launchers = launchers
        let sessionName = req.session?.name ?? live.flatMap { $0.name.isEmpty ? nil : $0.name }
        // A notice whose only button is Open session ("Claude needs you"): a click on its body
        // means the same, as with a message banner. A real question keeps the question up instead.
        let onlyOpens = (req.options ?? []).isEmpty && !(req.allowText ?? true) && (req.details ?? "").isEmpty
            && (req.openSession ?? true)
        var showDetails = false
        var hinted = false
        for _ in 0..<8 {   // summary ⇄ details a few times at most
            var notice = showDetails
                ? detailsNotice(req, sessionName: sessionName, sessionKnown: live != nil)
                : self.notice(req, sessionName: sessionName, sessionKnown: live != nil)
            if hinted {
                notice.message = "Reply with numbers, like 1,3, or pick \(chooseLabel)\n" + notice.message
            }
            for l in launchers {
                notice.actions.append(l.label)
                notice.message += "\n\(l.label): \(l.place)"
            }
            // Starting Claude needs the Mac unlocked.
            if !launchers.isEmpty { notice.protected = launchers.map(\.label) }
            let r = post(notice)
            if r.activationType == .actionClicked, let l = launchers.first(where: { $0.label == r.activationValue }) {
                if l.open() { return AskResult(.openedSession, session: sessionID) }
                launchers.removeAll { $0.label == l.label }   // it failed: ask again without it
                showDetails = false
                continue
            }
            // A notice with nothing to answer (no buttons, no reply box): a click on it dismisses it.
            if r.activationType == .contentsClicked && !notice.isQuestion {
                return AskResult(.closed, session: sessionID)
            }
            var wantsOpen = r.activationType == .contentsClicked && onlyOpens && live != nil
            switch step(r, req, session: sessionID) {
            case .done(let res): return res
            case .unreadable(let res):
                if hinted { return res }   // twice: hand over what was typed rather than lose it
                hinted = true
                showDetails = false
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
    public enum Step: Equatable { case done(AskResult), showDetails, showSummary, openSession, unreadable(AskResult) }

    public static func step(_ r: NoticeResult, _ req: AskRequest, session: String?) -> Step {
        switch r.activationType {
        case .replied:
            let text = r.activationValue ?? ""
            let typed = AskResult(.typed, answer: text, session: session)
            guard isMulti(req) else { return .done(typed) }
            if let i = picks(text, count: (req.options ?? []).count) { return .done(chosen(i, other: nil, req, session: session)) }
            return req.allowText == true ? .done(typed) : .unreadable(typed)
        case .chosen: return .done(chosen(r.indices ?? [], other: r.activationValue, req, session: session))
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
