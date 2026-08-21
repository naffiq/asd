import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDAgent

/// Records what the receiver handed over, and can be made slow on purpose.
private final class RecordedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [HookEvent] = []
    /// How long the handler pretends to take, for the "the response does not wait" test.
    var delay: Duration = .zero

    var events: [HookEvent] {
        lock.lock(); defer { lock.unlock() }
        return _events
    }

    func record(_ event: HookEvent) async {
        if delay > .zero { try? await Task.sleep(for: delay) }
        // `NSLock.lock()` is unavailable from an async context; the append happens in a
        // synchronous helper.
        append(event)
    }

    private func append(_ event: HookEvent) {
        lock.lock(); _events.append(event); lock.unlock()
    }
}

/// Runs against the real listener over a real socket.
///
/// The parser's unit tests assert on bytes this project wrote. These prove the receiver answers
/// requests an actual HTTP client makes — which is the only shape that matters, because the
/// client is Claude Code and it is not going to change to suit us.
@Suite("HookReceiver over real HTTP", .tags(.contract), .serialized)
struct HookReceiverContractTests {

    private struct Server: ~Copyable {
        let receiver: HookReceiver
        let endpoint: URL
        let secret: String
        let recorded: RecordedEvents

        init(recorded: RecordedEvents = RecordedEvents()) async throws {
            self.recorded = recorded
            let receiver = HookReceiver { [recorded] event in await recorded.record(event) }
            self.receiver = receiver
            endpoint = try await receiver.start()
            secret = await receiver.secret
        }

        deinit {
            let receiver = receiver
            Task { await receiver.stop() }
        }
    }

    private func post(
        to url: URL,
        secret: String?,
        json: String,
        method: String = "POST"
    ) async throws -> (status: Int, elapsed: Duration) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = Data(json.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let secret { request.setValue(secret, forHTTPHeaderField: HookSettingsMerger.secretHeader) }

        let started = ContinuousClock.now
        let (_, response) = try await URLSession.shared.data(for: request)
        let elapsed = ContinuousClock.now - started
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, elapsed)
    }

    private static let payload = """
        {"session_id":"abc-123","hook_event_name":"SessionStart","cwd":"/dev/api",
         "transcript_path":"/tmp/abc.jsonl","reason":"startup"}
        """

    @Test("the listener comes up on a loopback port")
    func startsOnLoopback() async throws {
        let server = try await Server()

        #expect(server.endpoint.host == "127.0.0.1")
        #expect((server.endpoint.port ?? 0) > 0)
        #expect(server.endpoint.path == HookReceiver.path)
        #expect(!server.secret.isEmpty)
    }

    @Test("a well-formed hook is accepted and handed over")
    func acceptsHook() async throws {
        let server = try await Server()

        let result = try await post(to: server.endpoint, secret: server.secret, json: Self.payload)

        #expect(result.status == 200)
        for _ in 0..<100 where server.recorded.events.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let event = try #require(server.recorded.events.first)
        #expect(event.sessionID == "abc-123")
        #expect(event.event == .sessionStart)
        #expect(event.cwd == "/dev/api")
    }

    // Spec §13.1, the constraint the whole design turns on: a slow hook slows the *agent* down,
    // on every tool call, in every session on the machine.
    @Test("the response does not wait for the app to do anything with the event")
    func respondsBeforeHandling() async throws {
        let recorded = RecordedEvents()
        recorded.delay = .seconds(2)
        let server = try await Server(recorded: recorded)

        let result = try await post(to: server.endpoint, secret: server.secret, json: Self.payload)

        #expect(result.status == 200)
        #expect(result.elapsed < .milliseconds(500), "the agent waited \(result.elapsed)")
    }

    // A loopback port is reachable by anything on the machine, so the secret is what makes this
    // the app's endpoint rather than everyone's.
    @Test("a request without the secret is refused")
    func refusesMissingSecret() async throws {
        let server = try await Server()

        let result = try await post(to: server.endpoint, secret: nil, json: Self.payload)

        #expect(result.status == 401)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(server.recorded.events.isEmpty)
    }

    @Test("a request with the wrong secret is refused")
    func refusesWrongSecret() async throws {
        let server = try await Server()

        let result = try await post(to: server.endpoint, secret: "not-it", json: Self.payload)

        #expect(result.status == 401)
    }

    @Test("a body that is not a hook payload is refused, and nothing is handed over")
    func refusesMalformedPayload() async throws {
        let server = try await Server()

        let result = try await post(to: server.endpoint, secret: server.secret, json: "<html>")

        #expect(result.status == 400)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(server.recorded.events.isEmpty)
    }

    @Test("another path on the same port is not the hook endpoint")
    func refusesOtherPaths() async throws {
        let server = try await Server()
        let other = server.endpoint.deletingLastPathComponent().appendingPathComponent("other")

        let result = try await post(to: other, secret: server.secret, json: Self.payload)

        #expect(result.status == 404)
    }

    @Test("a GET is not a hook")
    func refusesGet() async throws {
        let server = try await Server()

        let result = try await post(
            to: server.endpoint, secret: server.secret, json: "", method: "GET"
        )

        #expect(result.status == 404)
    }

    // PostToolUse fires on every tool call, so several hooks land in quick succession.
    @Test("a burst of hooks is all accepted")
    func handlesABurst() async throws {
        let server = try await Server()

        for index in 0..<20 {
            let result = try await post(
                to: server.endpoint,
                secret: server.secret,
                json: """
                    {"session_id":"s-\(index)","hook_event_name":"PostToolUse","tool_name":"Bash"}
                    """
            )
            #expect(result.status == 200)
        }

        for _ in 0..<200 where server.recorded.events.count < 20 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.recorded.events.count == 20)
    }

    // A payload with a long description in it is ordinary; the reader must not cut it short.
    @Test("a large payload arrives whole")
    func handlesLargePayload() async throws {
        let server = try await Server()
        let long = String(repeating: "a", count: 200_000)

        let result = try await post(
            to: server.endpoint,
            secret: server.secret,
            json: #"{"session_id":"big","hook_event_name":"Stop","note":"\#(long)"}"#
        )

        #expect(result.status == 200)
        for _ in 0..<200 where server.recorded.events.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.recorded.events.first?.raw?.count ?? 0 > 200_000)
    }

    // The port is different every launch, which is exactly why the settings entry is rewritten
    // at every start (spec §13.2).
    @Test("two listeners get two different ports")
    func portsDiffer() async throws {
        let first = try await Server()
        let second = try await Server()

        #expect(first.endpoint.port != second.endpoint.port)
        #expect(first.secret != second.secret, "and a fresh secret each time")
    }
}
