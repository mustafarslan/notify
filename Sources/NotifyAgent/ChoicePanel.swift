import AppKit
import SwiftUI

/// The checkboxes behind "Choose…": macOS notifications can't draw them, so a multi-select gets a
/// small floating panel. ⌘↩ sends, Esc closes (the question then comes back).
@MainActor
final class ChoicePanel: NSObject, NSWindowDelegate {
    /// Plain ObservableObject, not the @State macro: see SetupView.
    final class Model: ObservableObject {
        @Published var picked: Set<Int> = []
        @Published var other = ""
    }

    private let panel: KeyPanel
    private let model = Model()
    private var done: ((_ picked: [Int], _ other: String) -> Void)?

    init(title: String, subtitle: String?, prompt: String, choices: [String],
         done: @escaping (_ picked: [Int], _ other: String) -> Void) {
        panel = KeyPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        self.done = done
        super.init()
        let view = ChoiceView(model: model, title: title, subtitle: subtitle, prompt: prompt, choices: choices,
                              send: { [weak self] in self?.send() }, cancel: { [weak self] in self?.panel.close() })
        panel.contentViewController = NSHostingController(rootView: view)
        panel.title = "Notify"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
    }

    func present() {
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// The question ended some other way (timeout, --remove, its caller gone): no callback.
    func dismiss() {
        done = nil
        panel.close()
    }

    private func send() {
        let callback = done
        done = nil
        let picked = model.picked.sorted(), other = model.other.trimmingCharacters(in: .whitespacesAndNewlines)
        panel.close()
        callback?(picked, other)
    }

    func windowWillClose(_ notification: Notification) {
        let callback = done
        done = nil
        // After this returns: finishing the question releases this panel.
        if let callback { Task { @MainActor in callback([], "") } }
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct ChoiceView: View {
    @ObservedObject var model: ChoicePanel.Model
    let title: String
    let subtitle: String?
    let prompt: String
    let choices: [String]
    let send: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            Text(prompt).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(choices.enumerated()), id: \.offset) { i, choice in
                Toggle(isOn: Binding(get: { model.picked.contains(i) },
                                     set: { on in if on { model.picked.insert(i) } else { model.picked.remove(i) } })) {
                    Text(choice).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
            }
            TextField("Other…", text: $model.other)
            HStack {
                Spacer()
                Button("Close", action: cancel).keyboardShortcut(.cancelAction)
                Button("Send", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.picked.isEmpty && model.other.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380, alignment: .leading)
    }
}
