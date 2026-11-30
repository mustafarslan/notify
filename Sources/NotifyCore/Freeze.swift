import Foundation

/// The frozen-banner counter. A question banner sometimes stays on screen with no buttons and never
/// goes (seen with alerter). While `notify ask` waits, it looks at its own
/// banner through the Accessibility API and records whether its buttons are there.
///
/// Opt-in: `notify freeze-check on` (the file ~/.config/notify/freeze-check.on). It needs the
/// Accessibility permission of the app that runs `notify ask` (Terminal, iTerm, Aero…); it never
/// asks for it. Without it every check is `not-permitted`.
///
/// Privacy: only Notify's own banners are looked at. A notification is matched by its title and
/// message (`isOurs`); the static texts of other notifications are compared and dropped, never kept
/// or logged. Nothing is written while the counter is off.
/// The log holds the verdict, the expected button labels and the action names seen on Notify's
/// banner, never a title or message text.
///
/// Unvalidated: the detector has never seen a real frozen banner. Run `notify freeze-check now`
/// on one to check what it sees.
public enum Freeze {
    public enum Verdict: String, Codable, Sendable {
        /// The banner is up and shows all of its buttons.
        case ok
        /// The banner is up and shows some of its buttons, not all.
        case partial
        /// The banner is up but none of its buttons are there (rechecked once before counting).
        case frozen
        /// Not on screen as a banner: locked, Focus, moved into Notification Center, Banners style.
        case notOnScreen = "not-on-screen"
        /// The app running `notify ask` has no Accessibility permission.
        case notPermitted = "not-permitted"
    }

    /// The verdict for a banner with these expected buttons, from the action names seen on it
    /// (nil: no banner with its title was found).
    public static func verdict(expected: [String], seen: [String]?) -> Verdict {
        guard let seen else { return .notOnScreen }
        if expected.isEmpty { return .ok }
        let shown = expected.filter { seen.contains($0) }.count
        return shown == expected.count ? .ok : shown == 0 ? .frozen : .partial
    }

    /// Several banners with the same title and message (a stack): the best one decides.
    public static func verdict(expected: [String], seenOnEach: [[String]]) -> Verdict {
        if seenOnEach.isEmpty { return .notOnScreen }
        let all = seenOnEach.map { verdict(expected: expected, seen: $0) }
        for v in [Verdict.ok, .partial, .frozen] where all.contains(v) { return v }
        return .frozen
    }

    /// Whether a notification showing these texts is Notify's banner with this title and message:
    /// one text is the title (or ends with ": title", the sender prefix), and another is the start
    /// of the message (it may be cut off with "…"). Both must match, so another app's notice that
    /// merely shares the title is not taken for Notify's.
    public static func isOurs(texts: [String], title: String, message: String) -> Bool {
        func flat(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        guard let ti = texts.firstIndex(where: { $0 == title || $0.hasSuffix(": " + title) }) else { return false }
        let body = flat(message)
        guard !body.isEmpty else { return false }
        return texts.indices.contains { i in
            guard i != ti else { return false }
            var t = flat(texts[i])
            if t.hasSuffix("…") { t.removeLast() }
            t = t.trimmingCharacters(in: .whitespaces)
            return t.count >= min(10, body.count) && body.hasPrefix(t)
        }
    }

    /// An Accessibility action name as Notification Center reports it: either the label itself,
    /// or "Name:<label>\nTarget:…\nSelector:…" for a custom action.
    public static func actionLabel(_ raw: String) -> String {
        guard raw.hasPrefix("Name:") else { return raw }
        let first = raw.dropFirst(5).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return String(first)
    }

    /// One check, one line of the log.
    public struct Record: Codable, Equatable, Sendable {
        public var time: String
        public var notice: String
        public var trigger: String
        public var verdict: Verdict
        public var expected: [String]
        public var seen: [String]?
        public init(time: String, notice: String, trigger: String, verdict: Verdict, expected: [String], seen: [String]?) {
            self.time = time; self.notice = notice; self.trigger = trigger
            self.verdict = verdict; self.expected = expected; self.seen = seen
        }
    }

    /// Counts per verdict, plus the number of distinct notices found frozen.
    public struct Report: Equatable, Sendable {
        public var checks = 0
        public var counts: [Verdict: Int] = [:]
        public var frozenNotices = 0
        public var since: String?
    }

    public static func report(_ lines: [String]) -> Report {
        var r = Report()
        var frozen = Set<String>()
        let dec = JSONDecoder()
        for l in lines {
            guard let rec = try? dec.decode(Record.self, from: Data(l.utf8)) else { continue }
            r.checks += 1
            r.counts[rec.verdict, default: 0] += 1
            if rec.verdict == .frozen { frozen.insert(rec.notice) }
            if r.since == nil { r.since = rec.time }
        }
        r.frozenNotices = frozen.count
        return r
    }

    public static var configDir: URL {
        if let d = ProcessInfo.processInfo.environment["NOTIFY_CONFIG_DIR"] { return URL(fileURLWithPath: d) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/notify")
    }
    public static var switchFile: URL { configDir.appendingPathComponent("freeze-check.on") }
    public static var logFile: URL { configDir.appendingPathComponent("freeze.log") }
    public static var enabled: Bool { FileManager.default.fileExists(atPath: switchFile.path) }
}
