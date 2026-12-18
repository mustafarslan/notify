// Notify.app — the resident agent. Runs without a Dock icon, listens on its local socket, and
// shows a SwiftUI setup window when opened with --setup (or opened by hand from Finder).
import AppKit
import NotifyCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Agent.shared.start()
        if CommandLine.arguments.contains("--setup") { showSetup() }
    }

    /// Opening Notify.app again (Finder, `notify setup` while it runs) shows the setup window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A click on a notification reopens the app too, and that isn't a request for the setup window.
        // The click can arrive just after the reopen, so wait a moment for it before deciding.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if Agent.shared.isChoosing || Date().timeIntervalSince(Agent.shared.lastClick) < 2 { return }
            showSetup()
        }
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) { showSetup() }

    func showSetup() {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView()))
            w.title = "\(Agent.displayName) — notification setup"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
            }
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Agent.shared.removeOwnQuestions()
    }

    /// The agent keeps running when the setup window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
