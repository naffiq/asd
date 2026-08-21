import Foundation

/// Email plus API token, the only auth Jira's REST API takes for a personal account.
///
/// The token is never stored in this struct's `description`, never logged and never written to
/// the database — it lives in the Keychain and is fetched when a request is about to be made
/// (spec §9).
public struct JiraCredentials: Sendable, Equatable, CustomStringConvertible {
    public var email: String
    public var apiToken: String

    public init(email: String, apiToken: String) {
        // Tokens pasted from a browser routinely carry whitespace, and Jira rejects them without
        // saying why.
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var basicAuthorizationHeader: String {
        let pair = "\(email):\(apiToken)"
        return "Basic \(Data(pair.utf8).base64EncodedString())"
    }

    /// Deliberately redacted. A struct that prints its own secret ends up in a log eventually.
    public var description: String {
        "JiraCredentials(email: \(email), apiToken: <redacted>)"
    }

    public var isComplete: Bool {
        !email.isEmpty && !apiToken.isEmpty
    }
}

/// Where tokens live.
public protocol JiraCredentialStoring: Sendable {
    func credentials(reference: String) throws -> JiraCredentials?
    func save(_ credentials: JiraCredentials, reference: String) throws
    func delete(reference: String) throws
}

public enum KeychainError: Error, Equatable {
    case unexpectedStatus(OSStatus)
    case malformedItem
}

/// Keychain-backed storage, one generic-password item per connection.
public struct KeychainCredentialStore: JiraCredentialStoring {
    private let service: String

    public init(service: String = "dev.naffiq.asd.jira") {
        self.service = service
    }

    public func credentials(reference: String) throws -> JiraCredentials? {
        var query = baseQuery(reference: reference)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard
            let data = item as? Data,
            let stored = try? JSONDecoder().decode(StoredCredentials.self, from: data)
        else { throw KeychainError.malformedItem }

        return JiraCredentials(email: stored.email, apiToken: stored.apiToken)
    }

    public func save(_ credentials: JiraCredentials, reference: String) throws {
        let data = try JSONEncoder().encode(
            StoredCredentials(email: credentials.email, apiToken: credentials.apiToken)
        )

        // Update if it is there, add if it is not: `SecItemAdd` on an existing item fails.
        let query = baseQuery(reference: reference)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)

        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    public func delete(reference: String) throws {
        let status = SecItemDelete(baseQuery(reference: reference) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func baseQuery(reference: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: reference,
        ]
    }

    private struct StoredCredentials: Codable {
        var email: String
        var apiToken: String
    }
}

/// An in-memory store for tests and previews.
public final class InMemoryCredentialStore: JiraCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: JiraCredentials] = [:]

    public init() {}

    public func credentials(reference: String) throws -> JiraCredentials? {
        lock.lock(); defer { lock.unlock() }
        return items[reference]
    }

    public func save(_ credentials: JiraCredentials, reference: String) throws {
        lock.lock(); items[reference] = credentials; lock.unlock()
    }

    public func delete(reference: String) throws {
        lock.lock(); items[reference] = nil; lock.unlock()
    }
}
