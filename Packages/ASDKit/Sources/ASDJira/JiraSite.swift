import Foundation

/// Which flavour of Jira a connection talks to. The two differ enough in their search API that
/// the distinction has to be made once, up front, and then never again.
public enum JiraDeployment: String, Sendable, Codable, CaseIterable {
    case cloud
    case server
}

/// A normalised Jira site address.
public struct JiraSite: Sendable, Equatable {
    public var baseURL: URL
    public var deployment: JiraDeployment

    public init(baseURL: URL, deployment: JiraDeployment) {
        self.baseURL = baseURL
        self.deployment = deployment
    }

    public var host: String { baseURL.host ?? baseURL.absoluteString }
}

/// Turns whatever the user pasted into a base URL.
///
/// Spec §9, step 1: accept anything — a bare host, a full board URL, a trailing slash — and work
/// it out rather than asking the user to trim it themselves.
public enum JiraSiteNormalizer {
    public enum Failure: Error, Equatable {
        case empty
        case notAValidAddress(String)
    }

    public static func normalize(_ input: String) throws -> JiraSite {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }

        // A bare host has no scheme; assume the secure one rather than refusing.
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"

        guard
            var components = URLComponents(string: withScheme),
            let host = components.host?.lowercased(),
            host.contains("."),
            !host.hasPrefix("."),
            !host.hasSuffix(".")
        else {
            throw Failure.notAValidAddress(trimmed)
        }

        // Everything after the host is a path into the UI — `/jira/software/projects/...` — and
        // never part of the API's base address.
        components.scheme = components.scheme?.lowercased() == "http" ? "http" : "https"
        components.host = host
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil

        guard let url = components.url else { throw Failure.notAValidAddress(trimmed) }

        return JiraSite(baseURL: url, deployment: deployment(forHost: host))
    }

    /// `*.atlassian.net` is always Cloud. Anything else is assumed to be Server/DC, which the
    /// wizard confirms by asking the site itself.
    public static func deployment(forHost host: String) -> JiraDeployment {
        host.hasSuffix(".atlassian.net") || host.hasSuffix(".jira.com") ? .cloud : .server
    }
}
