import Foundation
import Network

/// One connection between the command and the agent, over a Unix-domain socket, using Apple's
/// Network framework. Each message is one JSON object on one line. All state is touched only on
/// the channel's serial queue.
public final class LineChannel: @unchecked Sendable {
    public let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var lineHandler: (@Sendable (Data) -> Void)?
    private var closeHandler: (@Sendable () -> Void)?
    private var closed = false

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    /// Starts reading. onLine gets each line (without the newline); onClose runs once when the
    /// other side goes away or the connection fails.
    func start(onReady: (@Sendable () -> Void)? = nil, onLine: @escaping @Sendable (Data) -> Void,
               onClose: @escaping @Sendable () -> Void) {
        lineHandler = onLine
        closeHandler = onClose
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: onReady?()
            case .waiting, .failed, .cancelled: self?.finish()
            default: break
            }
        }
        if connection.state == .setup { connection.start(queue: queue) }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            while let nl = self.buffer.firstIndex(of: 0x0A) {
                let line = Data(self.buffer[self.buffer.startIndex..<nl])
                self.buffer.removeSubrange(self.buffer.startIndex...nl)
                self.lineHandler?(line)
            }
            if isComplete || error != nil { self.finish() } else { self.receive() }
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        closeHandler?()
    }

    public func send<T: Encodable>(_ value: T) {
        guard let data = try? Wire.encode(value) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    public func close() {
        queue.async { self.finish() }
    }
}

/// The agent's listener. Each command that connects gets its own LineChannel.
public final class AgentServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "notify.server")

    /// Listens at url (replacing a stale socket file). Only this user can connect (0600).
    public init(at url: URL,
                onRequest: @escaping @Sendable (WireRequest, LineChannel) -> Void,
                onClose: @escaping @Sendable (LineChannel) -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(url.path)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: url.path)
        listener = try NWListener(using: params)
        let queue = self.queue
        listener.newConnectionHandler = { conn in
            let channel = LineChannel(conn, queue: queue)
            channel.start(onLine: { line in
                if let req = try? Wire.decode(WireRequest.self, line: line) { onRequest(req, channel) }
            }, onClose: { onClose(channel) })
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state { chmod(url.path, 0o600) }
        }
        listener.start(queue: queue)
    }

    public func stop() { listener.cancel() }
}

/// The command's side: one request, one reply, blocking. Built for a short-lived process.
public enum AgentClient {
    public enum Failure: Error, Equatable { case notRunning, closed }

    /// Sends request and waits for one reply. Throws notRunning when nothing listens at url, and
    /// closed when the agent goes away before it answers. timeout nil = wait as long as it takes.
    public static func request(_ request: WireRequest, at url: URL = Paths.socket,
                               timeout: TimeInterval? = nil) throws -> WireReply {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notRunning }
        let queue = DispatchQueue(label: "notify.client")
        let conn = NWConnection(to: .unix(path: url.path), using: .tcp)
        let box = ReplyBox()
        let done = DispatchSemaphore(value: 0)
        let channel = LineChannel(conn, queue: queue)

        channel.start(onReady: { channel.send(request) }, onLine: { line in
            box.set(Result { try Wire.decode(WireReply.self, line: line) })
            done.signal()
        }, onClose: {
            box.set(.failure(box.hasReply ? Failure.closed : Failure.notRunning))
            done.signal()
        })

        let deadline: DispatchTime = timeout.map { .now() + $0 } ?? .distantFuture
        if done.wait(timeout: deadline) == .timedOut {
            conn.cancel()
            throw Failure.closed
        }
        conn.cancel()
        return try box.get()
    }

    /// Whether an agent answers on url.
    public static func isRunning(at url: URL = Paths.socket) -> Bool {
        (try? request(.status, at: url, timeout: 2)) != nil
    }
}

/// The first result wins; later ones (a close after the reply) are ignored.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<WireReply, Error>?

    func set(_ v: Result<WireReply, Error>) {
        lock.lock(); defer { lock.unlock() }
        if value == nil { value = v }
    }

    var hasReply: Bool {
        lock.lock(); defer { lock.unlock() }
        return value != nil
    }

    func get() throws -> WireReply {
        lock.lock(); defer { lock.unlock() }
        guard let value else { throw AgentClient.Failure.closed }
        return try value.get()
    }
}
