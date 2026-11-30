// The frozen-banner counter's screen side: reads Notify's own banner through the Accessibility
// API (no System Events, no permission prompt), and `notify freeze-check`. See Freeze in
// NotifyCore for what is counted and what is never read or kept.
import AppKit
import ApplicationServices
import Foundation
import NotifyCore

enum BannerAX {
    /// Accessibility permission of this process (inherited from the app that started it). Never prompts.
    static var permitted: Bool { AXIsProcessTrusted() }

    private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// The action names on each on-screen notification that is Notify's banner with this title
    /// and message (several when stacked). Other notifications' texts are compared and dropped.
    static func actions(title: String, message: String) -> [[String]] {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
        else { return [] }
        var queue: [(AXUIElement, Int)] = [(AXUIElementCreateApplication(nc.processIdentifier), 0)]
        var next = 0, found: [[String]] = []
        while next < queue.count && next < 3000 {
            let (e, depth) = queue[next]
            next += 1
            let kids = (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            if (attr(e, kAXRoleAttribute) as? String) == kAXGroupRole as String {
                let texts: [String] = kids.compactMap { k in
                    (attr(k, kAXRoleAttribute) as? String) == kAXStaticTextRole as String ? attr(k, kAXValueAttribute) as? String : nil
                }
                if Freeze.isOurs(texts: texts, title: title, message: message) {
                    var names: CFArray?
                    let list = AXUIElementCopyActionNames(e, &names) == .success ? (names as? [String]) ?? [] : []
                    found.append(list.map(Freeze.actionLabel))
                    continue   // its children are part of the same banner
                }
            }
            if depth < 15 { queue += kids.map { ($0, depth + 1) } }
        }
        return found
    }

    /// One check, with one recheck 2 s later before a banner counts as frozen or partial (it may be
    /// mid-animation). `seen` is the action list behind the verdict.
    static func check(title: String, message: String, expected: [String]) -> (Freeze.Verdict, [String]?) {
        guard permitted else { return (.notPermitted, nil) }
        func once() -> (Freeze.Verdict, [String]?) {
            let each = actions(title: title, message: message)
            let v = Freeze.verdict(expected: expected, seenOnEach: each)
            return (v, each.first { Freeze.verdict(expected: expected, seen: $0) == v })
        }
        var r = once()
        if r.0 == .frozen || r.0 == .partial {
            Thread.sleep(forTimeInterval: 2)
            r = once()
        }
        return r
    }
}

enum FreezeLog {
    static let queue = DispatchQueue(label: "notify.freeze-log")
    static func append(_ r: Freeze.Record) {
        queue.sync {
            guard var data = try? JSONEncoder().encode(r) else { return }
            data.append(0x0A)
            let url = Freeze.logFile
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}

/// Watches one question banner while `notify ask` waits for it. Writes a small runtime file (its
/// title and buttons, so `notify freeze-check now` can find it), removed when the wait ends.
/// When the counter is on, checks 4 s after showing and then every minute, logging the first
/// verdict and every change.
final class FreezeWatch: @unchecked Sendable {
    private let title: String
    private let message: String
    private let expected: [String]
    private let id = String(UUID().uuidString.prefix(8)).lowercased()
    private let lock = NSLock()
    private var stopped = false
    private let runtime: URL

    static var runtimeDir: URL { Paths.supportDir.appendingPathComponent("freeze") }

    init(_ notice: NoticeRequest) {
        title = notice.title
        message = notice.message
        expected = notice.actions
        runtime = FreezeWatch.runtimeDir.appendingPathComponent("\(getpid())-\(id).json")
    }

    func start() {
        guard !expected.isEmpty, Freeze.enabled else { return }   // opt-in: nothing written while off
        FreezeWatch.sweep()
        try? FileManager.default.createDirectory(at: FreezeWatch.runtimeDir, withIntermediateDirectories: true)
        let info: [String: Any] = ["pid": Int(getpid()), "notice": id, "title": title, "message": message, "expected": expected]
        if let d = try? JSONSerialization.data(withJSONObject: info) {
            try? d.write(to: runtime, options: .atomic)
            chmod(runtime.path, 0o600)
        }
        FreezeWatch.registerCleanup()
        Thread.detachNewThread { [self] in
            var last: Freeze.Verdict?
            var wait: TimeInterval = 4
            while true {
                Thread.sleep(forTimeInterval: wait)
                wait = 60
                if isStopped { return }
                let (v, seen) = BannerAX.check(title: title, message: message, expected: expected)
                if isStopped { return }
                if v != last {
                    FreezeLog.append(.init(time: FreezeLog.now(), notice: id, trigger: last == nil ? "shown" : "periodic",
                                           verdict: v, expected: expected, seen: seen))
                    last = v
                }
                if v == .notPermitted { return }
            }
        }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        try? FileManager.default.removeItem(at: runtime)
    }

    /// Runtime files of processes that are gone (killed, crashed) are removed.
    static func sweep() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: runtimeDir, includingPropertiesForKeys: nil)) ?? [] {
            guard let pid = Int32(f.lastPathComponent.split(separator: "-").first ?? "") else { continue }
            if kill(pid, 0) != 0 && errno == ESRCH { try? fm.removeItem(at: f) }
        }
    }

    /// exit() (a failure, the caller gone, NOTIFY_PARENT_PID) skips `defer`: remove this
    /// process's runtime files at exit too.
    private static let cleanupOnce: Void = {
        atexit {
            let fm = FileManager.default
            let mine = "\(getpid())-"
            for f in (try? fm.contentsOfDirectory(at: FreezeWatch.runtimeDir, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent.hasPrefix(mine) { try? fm.removeItem(at: f) }
        }
    }()
    static func registerCleanup() { _ = cleanupOnce }
}

/// notify freeze-check on | off | status | report | now
func runFreezeCheck(_ action: String) -> Never {
    let fm = FileManager.default
    switch action {
    case "on":
        try? fm.createDirectory(at: Freeze.configDir, withIntermediateDirectories: true)
        fm.createFile(atPath: Freeze.switchFile.path, contents: Data())
        print("freeze counter on" + (BannerAX.permitted ? "" : " — but this terminal app has no Accessibility permission, so checks from it log not-permitted (System Settings › Privacy & Security › Accessibility)"))
    case "off":
        try? fm.removeItem(at: Freeze.switchFile)
        print("freeze counter off")
    case "status":
        print("freeze counter: \(Freeze.enabled ? "on" : "off") · Accessibility for this app: \(BannerAX.permitted ? "yes" : "no") · log: \(Freeze.logFile.path)")
    case "report":
        let text = (try? String(contentsOf: Freeze.logFile, encoding: .utf8)) ?? ""
        let r = Freeze.report(text.split(separator: "\n").map(String.init))
        func n(_ v: Freeze.Verdict) -> Int { r.counts[v] ?? 0 }
        print("since \(r.since ?? "—"): \(r.checks) logged checks · frozen \(n(.frozen)) (\(r.frozenNotices) notices) · partial \(n(.partial)) · ok \(n(.ok)) · not on screen \(n(.notOnScreen)) · not permitted \(n(.notPermitted))")
        print("unvalidated: the detector has not yet seen a real frozen banner (run `notify freeze-check now` on one)")
    case "now":
        let files = (try? fm.contentsOfDirectory(at: FreezeWatch.runtimeDir, includingPropertiesForKeys: nil)) ?? []
        var any = false
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = o["pid"] as? Int, let title = o["title"] as? String, let message = o["message"] as? String,
                  let expected = o["expected"] as? [String], let notice = o["notice"] as? String else { continue }
            if kill(Int32(pid), 0) != 0 && errno == ESRCH { try? fm.removeItem(at: f); continue }
            any = true
            let (v, seen) = BannerAX.check(title: title, message: message, expected: expected)
            FreezeLog.append(.init(time: FreezeLog.now(), notice: notice, trigger: "manual", verdict: v, expected: expected, seen: seen))
            print("\(notice): \(v.rawValue) · expected \(expected.joined(separator: ", ")) · seen \(seen.map { $0.joined(separator: ", ") } ?? "—")")
        }
        if !any { print(Freeze.enabled ? "no Notify question is waiting" : "the counter is off: turn it on (notify freeze-check on) before the next question") }
    default:
        fail("usage: notify freeze-check on | off | status | report | now", code: 2)
    }
    exit(0)
}
