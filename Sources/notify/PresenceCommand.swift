// notify presence [--tty /dev/ttysNNN] — prints where the person is, as JSON (Presence plus its
// verdict), for the approval banner's hold. Reads nothing private and posts nothing.
import AppKit
import CoreGraphics
import Foundation
import NotifyCore

func currentPresence(tty: String?) -> Presence {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    let locked = (session["CGSSessionScreenIsLocked"] as? Bool ?? false)
        || !(session[kCGSessionOnConsoleKey as String] as? Bool ?? true)
    let anyInput = CGEventType(rawValue: ~0) ?? .null
    let idle = Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    return Presence(locked: locked, idleSeconds: idle, frontApp: front, home: SessionHome.app(), tty: tty,
                    multiplexed: SessionHome.isMultiplexed()) {
        // The selected tab of Terminal's front window: is it this session's?
        var err: NSDictionary?
        let script = #"tell application "Terminal" to get tty of selected tab of front window"#
        let out = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue
        return err == nil ? out : nil
    }
}

func runPresence(tty: String?) -> Never {
    let obj = currentPresence(tty: tty).json
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}
