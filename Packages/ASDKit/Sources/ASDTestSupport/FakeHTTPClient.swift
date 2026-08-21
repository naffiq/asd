import ASDCore
import Foundation

/// Answers requests from a script instead of the network.
///
/// Matching is on method and path, so a test says what it means — "the search endpoint returns
/// this page" — rather than reconstructing a full URL.
public final class FakeHTTPClient: HTTPClienting, @unchecked Sendable {
    public struct Stub: Sendable {
        var matches: @Sendable (HTTPRequest) -> Bool
        var outcome: Outcome
    }

    public enum Outcome: Sendable {
        case response(HTTPResponse)
        case failure(HTTPTransportError)
    }

    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private var stubs: [Stub] = []

    public init() {}

    public var requests: [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    public func requests(matchingPath path: String) -> [HTTPRequest] {
        requests.filter { $0.url.path.contains(path) }
    }

    // MARK: - Scripting

    /// Matches any request whose path contains `path`.
    public func stub(
        path: String,
        method: HTTPRequest.Method? = nil,
        status: Int = 200,
        headers: [String: String] = [:],
        json: String = "{}"
    ) {
        stub(
            where: { request in
                guard method == nil || request.method == method else { return false }
                return request.url.path.contains(path)
            },
            outcome: .response(
                HTTPResponse(statusCode: status, headers: headers, body: Data(json.utf8))
            )
        )
    }

    public func stub(path: String, failure: HTTPTransportError) {
        stub(where: { $0.url.path.contains(path) }, outcome: .failure(failure))
    }

    public func stub(
        where matches: @escaping @Sendable (HTTPRequest) -> Bool,
        outcome: Outcome
    ) {
        lock.lock(); stubs.append(Stub(matches: matches, outcome: outcome)); lock.unlock()
    }

    // MARK: - Answering

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let outcome = record(request)
        switch outcome {
        case .response(let response): return response
        case .failure(let error): throw error
        }
    }

    /// Synchronous, because `NSLock` cannot be taken from an async context.
    private func record(_ request: HTTPRequest) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        _requests.append(request)
        // Last stub wins, so a test can override a shared setup without unpicking it.
        return stubs.last { $0.matches(request) }?.outcome
            ?? .response(HTTPResponse(statusCode: 404, body: Data(#"{"errorMessages":["not stubbed"]}"#.utf8)))
    }
}
