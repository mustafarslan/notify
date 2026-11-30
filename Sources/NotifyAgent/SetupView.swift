import AppKit
import NotifyCore
import SwiftUI

/// `notify setup`: one small window that gets a Mac ready — permission, the Alerts style (only
/// the person can pick it, in System Settings), and a test notification.
/// Plain property wrappers, not the @State macro: Command Line Tools ship SwiftUI without its
/// macro plugins, and notify must build without Xcode.
@MainActor
final class SetupModel: ObservableObject {
    @Published var status: AgentStatus?
    @Published var testResult = ""
}

struct SetupView: View {
    @StateObject private var model = SetupModel()

    private var status: AgentStatus? { model.status }
    private var testResult: String { model.testResult }
    private var ready: Bool { status?.authorization == "authorized" && status?.alertStyle == "alert" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("\(Agent.displayName) notifications", systemImage: "bell.badge")
                .font(.title2.weight(.semibold))

            step(done: status?.authorization == "authorized",
                 title: "Allow notifications",
                 detail: status.map { "Now: \($0.authorization)" } ?? "Checking…") {
                Button("Allow") { Task { _ = await Agent.shared.requestPermission(); await refresh() } }
            }

            step(done: status?.alertStyle == "alert",
                 title: "Keep them on screen until answered",
                 detail: "System Settings → Notifications → \(Agent.displayName) → Alerts. Now: \(status?.alertStyle ?? "…")") {
                Button("Open Settings") {
                    let id = Bundle.main.bundleIdentifier ?? ""
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
                }
            }

            step(done: status?.startsAtLogin == true,
                 title: "Start at login",
                 detail: "So questions reach you after a restart. Shown under System Settings → General → Login Items.") {
                Button("Turn on") { Agent.shared.setStartsAtLogin(true); Task { await refresh() } }
            }

            HStack {
                Button("Send a test") { Task { await sendTest() } }
                Text(testResult).foregroundStyle(.secondary)
                Spacer()
                Button("Check again") { Task { await refresh() } }
                Button("Done") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
        .padding(24)
        .frame(width: 480)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    @ViewBuilder
    private func step<B: View>(done: Bool, title: String, detail: String, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !done { button() }
        }
    }

    private func refresh() async {
        model.status = await Agent.shared.currentStatus()
    }

    /// Posts through the agent's own socket, exactly as a script would.
    private func sendTest() async {
        model.testResult = "Look at the top right…"
        let result = await Task.detached { () -> String in
            let req = NoticeRequest(title: "Test", message: "Pick an answer, or close it.",
                                    actions: ["Looks good", "Something's off"], timeout: 120, sound: true)
            guard case .result(let r)? = try? AgentClient.request(.post(req), at: Agent.socketURL, timeout: 130) else {
                return "no answer"
            }
            return "\(r.activationType.rawValue)\(r.activationValue.map { ": \($0)" } ?? "")"
        }.value
        model.testResult = result
    }
}
