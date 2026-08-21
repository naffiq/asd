import ASDCore
import Foundation

/// What went wrong, in terms the user can act on.
///
/// Spec §9 step 3 is explicit that these must be told apart: a wrong token, a permissions
/// problem, an unreachable site and "this is not a Jira" each need a different next step, and
/// collapsing them into one message makes the wizard useless.
public enum JiraError: Error, Equatable, LocalizedError {
    /// 401 — the token is wrong, or has been revoked.
    case invalidCredentials
    /// 403 — the account is fine but is not allowed to do this.
    case notPermitted(detail: String?)
    /// 404 on an API path — probably not a Jira at all.
    case notJira
    /// The named resource is gone. A board whose filter was deleted, say.
    case notFound(resource: String)
    /// 429, with however long the server asked us to wait.
    case rateLimited(retryAfter: TimeInterval?)
    case serverError(status: Int, detail: String?)
    /// DNS, no route, VPN not connected.
    case unreachable(detail: String)
    case timedOut
    /// The JQL itself is wrong; the message is Jira's own.
    case invalidQuery(message: String)
    case malformedResponse(detail: String)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            "The API token is wrong or has been revoked."
        case .notPermitted(let detail):
            detail ?? "This account does not have permission for that."
        case .notJira:
            "That address answered, but it does not look like a Jira."
        case .notFound(let resource):
            "\(resource) no longer exists."
        case .rateLimited(let retryAfter):
            retryAfter.map { "Jira is rate limiting us. Retrying in \(Int($0))s." }
                ?? "Jira is rate limiting us."
        case .serverError(let status, let detail):
            detail ?? "Jira returned an error (\(status))."
        case .unreachable(let detail):
            "The site could not be reached. Check the address, or whether you need a VPN. \(detail)"
        case .timedOut:
            "The site did not answer in time."
        case .invalidQuery(let message):
            message
        case .malformedResponse(let detail):
            "Jira's answer could not be read: \(detail)"
        }
    }

    /// Whether retrying the same request could plausibly work.
    public var isTransient: Bool {
        switch self {
        case .rateLimited, .timedOut, .unreachable, .serverError: true
        default: false
        }
    }

    /// Whether the problem is with the connection's credentials rather than with one request.
    ///
    /// Spec §9: a revoked token breaks every board at once, so the error belongs on the
    /// connection and is fixed in one place — not repeated on each board.
    public var isConnectionLevel: Bool {
        switch self {
        case .invalidCredentials, .unreachable, .notJira: true
        default: false
        }
    }
}

public enum JiraErrorMapper {
    /// Turns a response into an error, or nil when it succeeded.
    public static func error(for response: HTTPResponse, resource: String) -> JiraError? {
        guard !response.isSuccess else { return nil }

        let messages = errorMessages(in: response.body)

        switch response.statusCode {
        case 400:
            return .invalidQuery(message: messages ?? "The query was rejected by Jira.")
        case 401:
            return .invalidCredentials
        case 403:
            return .notPermitted(detail: messages)
        case 404:
            // A 404 on a resource means that thing is gone; a 404 on the API root means the
            // address is not a Jira at all.
            return resource.isEmpty ? .notJira : .notFound(resource: resource)
        case 429:
            return .rateLimited(retryAfter: retryAfter(from: response))
        default:
            return .serverError(status: response.statusCode, detail: messages)
        }
    }

    public static func error(for transport: HTTPTransportError) -> JiraError {
        switch transport {
        case .cannotReachHost(let detail): .unreachable(detail: detail)
        case .timedOut: .timedOut
        case .cancelled: .timedOut
        case .other(let detail): .unreachable(detail: detail)
        }
    }

    /// Jira puts its own explanation in `errorMessages` or `errors`, and it is almost always
    /// more useful than anything we could write — a JQL syntax error even names the position.
    static func errorMessages(in body: Data) -> String? {
        guard
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return nil }

        if let messages = json["errorMessages"] as? [String], !messages.isEmpty {
            return messages.joined(separator: " ")
        }
        if let errors = json["errors"] as? [String: String], !errors.isEmpty {
            return errors.map { "\($0.key): \($0.value)" }.sorted().joined(separator: " ")
        }
        if let message = json["message"] as? String { return message }
        return nil
    }

    static func retryAfter(from response: HTTPResponse) -> TimeInterval? {
        guard let value = response.header("Retry-After") else { return nil }
        return TimeInterval(value.trimmingCharacters(in: .whitespaces))
    }
}
