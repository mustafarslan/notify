import Foundation

/// The thread macOS files a notification under. Notification Center keeps one on-screen group per
/// thread, and a group made while a reply box is open can get stuck: it accepts banners but never
/// shows them again. So a question, its ended entry and a late-answer notice each stay out of every
/// thread that other banners use.
public enum NoticeThread {
    /// For notices without a group: a named thread rather than the app's default one, which 0.8.1
    /// and 0.8.2 could leave stuck.
    public static let plain = "notify.plain"

    /// A question gets a thread of its own, also when it has a group: `--remove` finds it by
    /// `userInfo`, not by thread. Its ended entry has the same request id, so the same thread.
    public static func question(_ id: String) -> String { "notify.question.\(id)" }

    public static func lateAnswer(_ id: String) -> String { "notify.late.\(id)" }

    public static func of(isQuestion: Bool, group: String?, id: String) -> String {
        if isQuestion { return question(id) }
        guard let group, !group.isEmpty else { return plain }
        return group
    }
}
