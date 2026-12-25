import Foundation

/// An answer to a question that has already ended (timed out, removed, or its command went away).
/// macOS keeps a banner on screen while its reply box is open, even after Notify removed it, so a
/// person can still press Send there. Nobody is waiting for that answer: it never reaches the
/// caller, and the person is told so.
public enum LateAnswer {
    public enum Action: Equatable, Sendable {
        case button, reply(String), bannerClick, dismiss
    }

    /// The notice for the person, or nil when there is nothing to tell: a plain notice, or a click
    /// on the banner or its Close button, which isn't an answer.
    public static func notice(wasQuestion: Bool, action: Action, title: String) -> (title: String, body: String)? {
        guard wasQuestion else { return nil }
        let ended = "“\(title)” had already ended."
        switch action {
        case .bannerClick, .dismiss: return nil
        case .button: return ("Your answer was not sent", ended)
        case .reply(let text):
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ("Your answer was not sent", typed.isEmpty ? ended : "\(ended)\nYou wrote: \(typed)")
        }
    }
}
