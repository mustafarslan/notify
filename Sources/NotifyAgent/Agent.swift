import AppKit
import CryptoKit
import Foundation
import Intents
import NotifyCore
import OSLog
import Security
import ServiceManagement
@preconcurrency import UserNotifications

/// Unified logging: `log show --predicate 'subsystem == "me.mustafarslan.notify"' --last 1h`.
let logger = Logger(subsystem: notifyBundleID, category: "agent")

/// The resident side of notify. It owns every notification it shows: it posts them, waits for
/// the click, answers the command that asked, takes them away on timeout, and replaces or
/// removes them by group. A command that goes away (killed, Ctrl-C) takes its notification with it.
@MainActor
final class Agent: NSObject {
    static let shared = Agent()

    private let center = UNUserNotificationCenter.current()
    private var categories: [String: UNNotificationCategory] = [:]

    private struct Pending {
        let request: NoticeRequest
        let client: LineChannel
        /// The title on the banner (with the sender's name, when it leads the title).
        let title: String
        var timeoutTask: Task<Void, Never>?
        /// The multi-select panel, while "Choose…" has it open.
        var panel: ChoicePanel?
    }

    /// Notifications on screen (or in Notification Center), by request id.
    private var pending: [String: Pending] = [:]
    /// Exclusive notifications waiting for the one on screen to end, oldest first.
    private var waiting: [(id: String, request: NoticeRequest, client: LineChannel)] = []

    /// Questions answered in time, newest last: if macOS reports a click twice, the second one must
    /// not say that the answer wasn't sent.
    private var answered: [String] = []

    private var server: AgentServer?

    nonisolated static var socketURL: URL { Paths.socket }
    nonisolated static var displayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Notify"
    }

    /// Whether this copy is signed with Apple's communication-notification permission (a Developer
    /// ID build). Only then does macOS show a sender's name and image on the left; without it the
    /// sender path posts fine but macOS ignores the sender, so it is skipped.
    nonisolated static let senderStyle: Bool = entitled("com.apple.developer.usernotifications.communication")

    /// Time Sensitive (breaks through Focus) needs its own permission, also Developer ID only.
    nonisolated static let timeSensitive: Bool = entitled("com.apple.developer.usernotifications.time-sensitive")

    nonisolated static func entitled(_ key: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool) == true
    }

    func start() {
        center.delegate = self
        do {
            server = try AgentServer(at: Agent.socketURL, onRequest: { req, channel in
                Task { @MainActor in await Agent.shared.handle(req, client: channel) }
            }, onClose: { channel in
                // The command went away (answered, killed, Ctrl-C): anything it still waited on goes.
                Task { @MainActor in Agent.shared.clientGone(channel) }
            })
            logger.info("listening on \(Agent.socketURL.path, privacy: .public)")
            refreshLoginItem()
            Task { await self.clearLeftoverQuestions() }
        } catch {
            logger.fault("can't listen on \(Agent.socketURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            exit(1)
        }
    }

    /// Questions from an earlier run of the agent have nobody waiting for them: their buttons
    /// would do nothing, which looks exactly like a frozen banner. Take them away at start.
    func clearLeftoverQuestions() async {
        let stale = await center.deliveredNotifications()
            .filter { ($0.request.content.userInfo["notify.question"] as? Bool) == true && pending[$0.request.identifier] == nil }
            .map { $0.request.identifier }
        if !stale.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: stale)
            logger.info("removed \(stale.count) leftover question(s)")
        }
    }

    /// On quit: the questions this agent shows can't be answered any more, so they go too.
    func removeOwnQuestions() {
        let ids = pending.filter { $0.value.request.isQuestion }.map(\.key)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    // MARK: start at login (native login item, System Settings → General → Login Items)

    var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// The person's choice, kept apart from the login item itself: after `brew upgrade` the item
    /// may point at a removed version's folder, and refreshLoginItem() puts it back on this one.
    private let wantsLoginKey = "startAtLogin"

    func setStartsAtLogin(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: wantsLoginKey)
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            logger.error("login item: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// On every start: when the person turned start-at-login on, register this copy of the app,
    /// so the login item follows upgrades instead of pointing at an old folder.
    func refreshLoginItem() {
        let wants = UserDefaults.standard.object(forKey: wantsLoginKey) as? Bool ?? startsAtLogin
        guard wants else { return }
        UserDefaults.standard.set(true, forKey: wantsLoginKey)
        do { try SMAppService.mainApp.register() } catch {
            logger.error("login item refresh: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func handle(_ req: WireRequest, client: LineChannel) async {
        switch req {
        case .status:
            client.send(WireReply.status(await currentStatus()))
        case .requestPermission:
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            client.send(WireReply.status(await currentStatus()))
        case .remove(let group):
            let n = await remove(group: group)
            client.send(WireReply.removed(count: n))
        case .post(let notice):
            await post(notice, client: client)
        case .quit:
            logger.info("quitting: a notify command of another version asked")
            client.send(WireReply.status(await currentStatus()))
            removeOwnQuestions()   // exit() skips applicationWillTerminate
            try? await Task.sleep(for: .milliseconds(200))
            exit(0)
        case .showSetup:
            (NSApp.delegate as? AppDelegate)?.showSetup()
            client.send(WireReply.status(await currentStatus()))
        }
    }

    // MARK: posting

    private func post(_ notice: NoticeRequest, client: LineChannel) async {
        let id = UUID().uuidString
        if let g = notice.group { _ = await remove(group: g) }   // same group: the new one replaces it
        if notice.exclusive, pending.values.contains(where: { $0.request.exclusive }) {
            waiting.append((id, notice, client))
            return
        }
        await show(id: id, notice: notice, client: client)
    }

    private func show(id: String, notice: NoticeRequest, client: LineChannel) async {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        if let s = notice.subtitle, !s.isEmpty { content.subtitle = s }
        content.body = notice.message
        if notice.sound {
            if let name = notice.soundName, !name.isEmpty {
                content.sound = UNNotificationSound(named: UNNotificationSoundName(name))
            } else {
                content.sound = .default
            }
        }
        switch notice.level {
        case "passive": content.interruptionLevel = .passive
        case "timeSensitive": content.interruptionLevel = Agent.timeSensitive ? .timeSensitive : .active
        default: content.interruptionLevel = .active
        }
        content.threadIdentifier = NoticeThread.of(isQuestion: notice.isQuestion, group: notice.group, id: id)
        content.categoryIdentifier = category(for: notice)
        let thumb = notice.imagePath ?? (Agent.senderStyle ? nil : notice.senderImagePath)
        if let path = thumb, let att = attachment(path) { content.attachments = [att] }
        if let name = notice.senderName, !name.isEmpty, !Agent.senderStyle, !content.title.hasPrefix(name) {
            content.title = notice.title == "notify" ? name : "\(name) · \(notice.title)"
        }
        // Before the copy: a sender-style notice is a copy of `content`, and `--remove` finds notices by these keys.
        content.userInfo = ["notify.group": notice.group ?? "", "notify.question": notice.isQuestion]
        var final: UNNotificationContent = content
        if Agent.senderStyle, let name = notice.senderName, !name.isEmpty {
            final = await fromSender(content, name: name, imagePath: notice.senderImagePath,
                                     conversation: notice.isQuestion ? content.threadIdentifier : notice.group)
        }

        pending[id] = Pending(request: notice, client: client, title: content.title, timeoutTask: nil)
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: final, trigger: nil))
        } catch {
            finish(id, NoticeResult(.error, error: "macOS refused the notification: \(error.localizedDescription) (run `notify setup`)"))
            return
        }
        if notice.timeout > 0 {
            pending[id]?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(notice.timeout))
                guard !Task.isCancelled else { return }
                // A question nobody answered in time goes away, so a stale one can't be answered
                // later. A plain notice stays in Notification Center, like any app's.
                if notice.isQuestion { self?.takeAway([id]) }
                self?.finish(id, NoticeResult(.timeout))
            }
        }
    }

    /// A communication notification "from" the sender: macOS draws the sender's name and image on
    /// the left (Developer ID builds with the communication permission only). Falls back to the
    /// plain content if macOS refuses.
    private func fromSender(_ content: UNMutableNotificationContent, name: String, imagePath: String?,
                            conversation: String?) async -> UNNotificationContent {
        let data = imagePath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) }
        let sender = INPerson(personHandle: INPersonHandle(value: name, type: .unknown), nameComponents: nil,
                              displayName: name, image: data.map { INImage(imageData: $0) },
                              contactIdentifier: nil, customIdentifier: "notify.sender." + name)
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText,
                                         content: content.body, speakableGroupName: nil,
                                         conversationIdentifier: conversation ?? name, serviceName: nil,
                                         sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()
        do {
            return try content.updating(from: intent)
        } catch {
            logger.error("sender style refused: \(error.localizedDescription, privacy: .public)")
            return content
        }
    }

    /// The caller's image as a thumbnail. macOS moves attachment files into its own store, so it
    /// gets a copy; the caller's file stays where it is. A missing or unreadable image is skipped.
    private func attachment(_ path: String) -> UNNotificationAttachment? {
        let src = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.isReadableFile(atPath: src.path) else { return nil }
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("notify-\(UUID().uuidString)").appendingPathExtension(src.pathExtension)
        do {
            try FileManager.default.copyItem(at: src, to: copy)
            return try UNNotificationAttachment(identifier: "image", url: copy, options: nil)
        } catch {
            logger.error("image \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// One category per set of buttons. customDismissAction makes macOS tell us about Close.
    private func category(for notice: NoticeRequest) -> String {
        var key = notice.actions.joined(separator: "\u{1F}")
        if let r = notice.replyPlaceholder { key += "\u{1E}reply:" + r }
        if notice.choices != nil { key += "\u{1E}choose" }
        if let p = notice.protected { key += "\u{1E}protected:" + p.joined(separator: "\u{1F}") }
        // A stable digest: Swift's hashValue changes every launch, which would pile up categories.
        let id = "notify." + SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        if categories[id] == nil {
            var actions: [UNNotificationAction] = notice.actions.enumerated().map {
                // Choose… opens a window, so it brings the app forward.
                var options: UNNotificationActionOptions = []
                if notice.choices != nil && $0.element == Ask.chooseLabel { options.insert(.foreground) }
                if notice.protected?.contains($0.element) == true { options.insert(.authenticationRequired) }
                return UNNotificationAction(identifier: "a\($0.offset)", title: $0.element, options: options)
            }
            if let ph = notice.replyPlaceholder {
                actions.append(UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                             textInputButtonTitle: "Send", textInputPlaceholder: ph))
            }
            categories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [],
                                                    options: [.customDismissAction])
            center.setNotificationCategories(Set(categories.values))
        }
        return id
    }

    // MARK: ending

    /// Answers the command that asked, forgets the notification, and shows the next waiting one.
    private func finish(_ id: String, _ result: NoticeResult) {
        guard let p = pending.removeValue(forKey: id) else { return }
        p.timeoutTask?.cancel()
        p.panel?.dismiss()
        p.client.send(WireReply.result(result))
        switch result.activationType {
        case .timeout, .removed, .error: break
        default: answered = answered.suffix(99) + [id]
        }
        if p.request.exclusive { showNextWaiting() }
    }

    /// How long macOS keeps a record of an ended question, so a late reply still reaches Notify.
    private static let lateReplyWindow: Duration = .seconds(600)

    /// Takes the notifications of these pending requests off the screen; call it before `finish`.
    /// macOS leaves a banner up while its reply box is open, and drops what is sent from it when
    /// Notify has no notification with that id any more. So a question with a reply box is
    /// replaced by a silent entry with the same id, which goes away after `lateReplyWindow`.
    private func takeAway(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        for id in ids {
            guard let p = pending[id], p.request.isQuestion, p.request.replyPlaceholder != nil else { continue }
            let content = UNMutableNotificationContent()
            content.title = p.title
            content.body = "This question has ended."
            content.threadIdentifier = NoticeThread.question(id)
            content.interruptionLevel = .passive
            content.userInfo = ["notify.group": "", "notify.question": true]
            Task {
                do {
                    try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
                } catch {
                    logger.error("ended question: \(error.localizedDescription, privacy: .public)")
                }
                try? await Task.sleep(for: Agent.lateReplyWindow)
                center.removeDeliveredNotifications(withIdentifiers: [id])
            }
        }
    }

    private func showNextWaiting() {
        guard !waiting.isEmpty, !pending.values.contains(where: { $0.request.exclusive }) else { return }
        let next = waiting.removeFirst()
        Task { await show(id: next.id, notice: next.request, client: next.client) }
    }

    private func remove(group: String) async -> Int {
        let ids = pending.filter { $0.value.request.group == group }.map(\.key)
        let delivered = await center.deliveredNotifications()
            .filter { ($0.request.content.userInfo["notify.group"] as? String) == group }
            .map { $0.request.identifier }
        let all = Array(Set(ids + delivered))
        center.removeDeliveredNotifications(withIdentifiers: all.filter { pending[$0] == nil })
        takeAway(ids)
        for id in ids { finish(id, NoticeResult(.removed)) }
        let queued = waiting.filter { $0.request.group == group }
        waiting.removeAll { $0.request.group == group }
        for q in queued { q.client.send(WireReply.result(NoticeResult(.removed))) }
        return all.count + queued.count
    }

    private func clientGone(_ client: LineChannel) {
        let ids = pending.filter { $0.value.client === client }.map(\.key)
        // Questions leave with the command that asked them; plain notices stay in the list.
        let questions = ids.filter { pending[$0]?.request.isQuestion == true }
        takeAway(questions)
        for id in ids {
            let p = pending.removeValue(forKey: id)
            p?.timeoutTask?.cancel()
            p?.panel?.dismiss()
            if p?.request.exclusive == true { showNextWaiting() }
        }
        waiting.removeAll { $0.client === client }
    }

    // MARK: status

    func currentStatus() async -> AgentStatus {
        let s = await center.notificationSettings()
        let auth: String = switch s.authorizationStatus {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .authorized: "authorized"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
        let style: String = switch s.alertStyle {
        case .none: "none"
        case .banner: "banner"
        case .alert: "alert"
        @unknown default: "unknown"
        }
        return AgentStatus(authorization: auth, alertStyle: style, showing: pending.count, waiting: waiting.count,
                           startsAtLogin: startsAtLogin, senderStyle: Agent.senderStyle)
    }

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Checkboxes for a multi-select. The notification is gone once its button was clicked; the
    /// question stays pending, with its timeout, until the panel submits or closes.
    private func choose(_ id: String) {
        guard let p = pending[id], let choices = p.request.choices else { return }
        if let open = p.panel { open.present(); return }
        let panel = ChoicePanel(title: p.request.title, subtitle: p.request.subtitle,
                                prompt: p.request.prompt ?? p.request.message, choices: choices) { [weak self] picked, other in
            // Closed without a choice: ask again.
            let result = picked.isEmpty && other.isEmpty
                ? NoticeResult(.actionClicked, value: Ask.backLabel)
                : NoticeResult(.chosen, value: other, indices: picked)
            self?.finish(id, result)
        }
        pending[id]?.panel = panel
        panel.present()
    }

    /// When a notification was last clicked, answered or dismissed: a reopen around then is that click.
    private(set) var lastClick = Date.distantPast

    /// A multi-select is waiting: the reopen that "Choose…" causes can arrive before the click does,
    /// and must not bring the setup window up. (`notify setup` asks for it over the socket.)
    var isChoosing: Bool { pending.values.contains { $0.request.choices != nil } }

    fileprivate func received(id: String, action: String, text: String?, wasQuestion: Bool, title: String) async {
        lastClick = Date()   // before the guard: a click on an old notification counts too
        guard let p = pending[id] else {   // already answered, timed out or removed
            await answeredLate(id: id, action: action, text: text, wasQuestion: wasQuestion, title: title)
            return
        }
        let result: NoticeResult
        switch action {
        case UNNotificationDefaultActionIdentifier: result = NoticeResult(.contentsClicked)
        case UNNotificationDismissActionIdentifier: result = NoticeResult(.closed, value: p.request.closeLabel)
        case "reply": result = NoticeResult(.replied, value: text ?? "")
        default:
            if let i = Int(action.dropFirst()), action.hasPrefix("a"), i < p.request.actions.count {
                if p.request.choices != nil, p.request.actions[i] == Ask.chooseLabel { choose(id); return }
                result = NoticeResult(.actionClicked, value: p.request.actions[i], index: i)
            } else {
                result = NoticeResult(.actionClicked, value: action)
            }
        }
        logger.info("answer \(id, privacy: .public): \(result.activationType.rawValue, privacy: .public)")
        finish(id, result)
    }

    /// Tells the person that their answer reached nobody, and gives a typed reply back. Posting this
    /// also clears the ended question's banner, which macOS keeps up while its reply box is open.
    /// The answer never goes to the caller, and the typed text isn't logged.
    private func answeredLate(id: String, action: String, text: String?, wasQuestion: Bool, title: String) async {
        guard !answered.contains(id) else { return }
        let what: LateAnswer.Action = switch action {
        case UNNotificationDefaultActionIdentifier: .bannerClick
        case UNNotificationDismissActionIdentifier: .dismiss
        case "reply": .reply(text ?? "")
        default: .button
        }
        guard let notice = LateAnswer.notice(wasQuestion: wasQuestion, action: what, title: title) else { return }
        logger.info("late answer \(id, privacy: .public): the question had ended")
        center.removeDeliveredNotifications(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        let noticeID = UUID().uuidString
        content.threadIdentifier = NoticeThread.lateAnswer(noticeID)
        content.userInfo = ["notify.group": "", "notify.question": false]
        do {
            try await center.add(UNNotificationRequest(identifier: noticeID, content: content, trigger: nil))
        } catch {
            logger.error("late-answer notice: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension Agent: UNUserNotificationCenterDelegate {
    /// Show our notifications even while Notify is the frontmost app (the setup window).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        // From the notification itself, so it also works for a question an earlier run of the agent posted.
        let content = response.notification.request.content
        let wasQuestion = (content.userInfo["notify.question"] as? Bool) == true
        let title = content.title
        await Agent.shared.received(id: id, action: action, text: text, wasQuestion: wasQuestion, title: title)
    }
}

