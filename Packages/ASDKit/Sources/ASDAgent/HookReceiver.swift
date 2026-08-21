import ASDCore
import Foundation
import Network

/// Receives Claude Code's HTTP hooks on the loopback interface.
///
/// Spec §13.1 is the constraint that shapes everything here: a slow hook slows the *agent* down,
/// on every tool call, in every session on the machine. So the response goes out as soon as the
/// body has been read and the work is handed to a queue — nothing the app does can ever be in
/// the agent's way.
public actor HookReceiver {
    public enum StartFailure: Error, Equatable {
        case cannotListen(String)
    }

    /// Where the hooks should be pointed. Nil until the listener is up.
    public private(set) var endpoint: URL?
    /// The shared secret. Regenerated on every start, so a stale settings entry cannot be used.
    public private(set) var secret: String = ""

    public static let path = "/asd/v1/hook"

    private var listener: NWListener?
    private let handler: @Sendable (HookEvent) async -> Void
    private let queue = DispatchQueue(label: "dev.naffiq.asd.hooks")

    public init(handler: @escaping @Sendable (HookEvent) async -> Void) {
        self.handler = handler
    }

    // MARK: - Lifecycle

    /// Starts listening on a free loopback port.
    ///
    /// The port is whatever the system gives us, and it is different every launch — which is why
    /// the settings entry has to be rewritten at every start (spec §13.2).
    @discardableResult
    public func start() async throws -> URL {
        if let endpoint { return endpoint }

        let parameters = NWParameters.tcp
        // Loopback only. Nothing outside this machine has any business reaching the receiver.
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: .any)
        } catch {
            throw StartFailure.cannotListen(error.localizedDescription)
        }

        secret = Self.makeSecret()
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            Task { await self?.read(from: connection) }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let box = ResumeOnce(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume(with: .success(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    box.resume(with: .failure(StartFailure.cannotListen(error.localizedDescription)))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        self.listener = listener
        let endpoint = URL(string: "http://127.0.0.1:\(port)\(Self.path)")!
        self.endpoint = endpoint
        return endpoint
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        endpoint = nil
    }

    // MARK: - Serving

    private func read(from connection: NWConnection) async {
        var buffer = Data()

        // Read until the whole request is in hand, or the peer gives up.
        while true {
            let chunk: Data? = await withCheckedContinuation { continuation in
                let box = ResumeOnce(continuation)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
                    data, _, isComplete, _ in
                    box.resume(with: .success(isComplete && (data?.isEmpty ?? true) ? nil : data))
                }
            }
            guard let chunk, !chunk.isEmpty else { break }
            buffer += chunk

            if let request = HTTPRequestReader.parse(buffer) {
                await respond(to: request, on: connection)
                return
            }
            // A body far larger than any hook payload is a client that will not finish.
            if buffer.count > 4 * 1024 * 1024 { break }
        }

        connection.cancel()
    }

    private func respond(to request: HTTPRequestReader.Request, on connection: NWConnection) async {
        let status = outcome(for: request)
        send(status: status, on: connection)

        // Handed over *after* the response has been written. Spec §13.1: the agent waits for the
        // status line, not for anything the app decides to do about the event.
        guard status == 200, let event = try? HookEvent.parse(request.body) else { return }
        let handler = handler
        Task.detached { await handler(event) }
    }

    private func outcome(for request: HTTPRequestReader.Request) -> Int {
        guard request.method == "POST", request.path == Self.path else { return 404 }
        // Anything on the machine can reach a loopback port, so the shared secret is what makes
        // this the app's endpoint rather than everyone's.
        guard request.header(HookSettingsMerger.secretHeader) == secret else { return 401 }
        guard (try? HookEvent.parse(request.body)) != nil else { return 400 }
        return 200
    }

    private func send(status: Int, on connection: NWConnection) {
        let body = Data(#"{"ok":true}"#.utf8)
        let response = """
            HTTP/1.1 \(status) \(Self.reason(for: status))\r
            Content-Type: application/json\r
            Content-Length: \(body.count)\r
            Connection: close\r
            \r

            """
        connection.send(
            content: Data(response.utf8) + body,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        default: "Not Found"
        }
    }

    static func makeSecret() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
    }
}

/// Just enough HTTP/1.1 to read one request.
///
/// Hooks arrive as small `Content-Length` JSON posts from a client on the same machine, so the
/// parts of HTTP that are genuinely hard — chunked bodies, pipelining, keep-alive — never come
/// up. What it does handle is proven against real requests in the contract tests.
enum HTTPRequestReader {
    struct Request: Equatable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data

        /// Header names are case-insensitive, and nothing guarantees the casing a client sends.
        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    /// Returns nil while the request is still incomplete, so the caller keeps reading.
    static func parse(_ data: Data) -> Request? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }

        let head = String(decoding: data[..<separator.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        lines.removeFirst()

        let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let body = data[separator.upperBound...]
        let expected = headers.first { $0.key.caseInsensitiveCompare("Content-Length") == .orderedSame }
            .flatMap { Int($0.value) } ?? 0

        // Still arriving.
        guard body.count >= expected else { return nil }

        return Request(
            method: parts[0].uppercased(),
            path: String(parts[1].split(separator: "?").first ?? ""),
            headers: headers,
            body: Data(body.prefix(expected))
        )
    }
}

/// `CheckedContinuation` must be resumed exactly once; Network.framework's callbacks do not
/// promise that on their own.
private final class ResumeOnce<T: Sendable, E: Error>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, E>?

    init(_ continuation: CheckedContinuation<T, E>) {
        self.continuation = continuation
    }

    func resume(with result: Result<T, E>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
