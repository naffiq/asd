import ASDCore
import Foundation
import GRDB

public struct JiraConnectionStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    public func all() async throws -> [JiraConnection] {
        try await database.reader.read {
            try JiraConnection.order(JiraConnection.CodingKeys.label).fetchAll($0)
        }
    }

    public func connection(id: String) async throws -> JiraConnection? {
        try await database.reader.read { try JiraConnection.fetchOne($0, key: id) }
    }

    /// Spec §9: a second board on a site the user is already signed into must offer the existing
    /// connection rather than asking for the token again.
    public func connection(siteURL: String, email: String) async throws -> JiraConnection? {
        try await database.reader.read { db in
            try JiraConnection
                .filter(JiraConnection.CodingKeys.siteUrl == siteURL)
                .filter(JiraConnection.CodingKeys.accountEmail == email)
                .fetchOne(db)
        }
    }

    public func observeAll() -> AsyncValueObservation<[JiraConnection]> {
        ValueObservation
            .tracking { try JiraConnection.order(JiraConnection.CodingKeys.label).fetchAll($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    @discardableResult
    public func create(_ connection: JiraConnection) async throws -> JiraConnection {
        try await database.writer.write { try connection.insert($0) }
        return connection
    }

    public func update(_ connection: JiraConnection) async throws {
        try await database.writer.write { try connection.update($0) }
    }

    /// Records the outcome of a check, so a revoked token shows on the connection rather than on
    /// every board that uses it.
    public func recordStatus(
        _ status: JiraConnection.Status,
        for connectionID: String,
        account: (id: String?, displayName: String?, avatarURL: String?)? = nil
    ) async throws {
        try await database.writer.write { db in
            guard var connection = try JiraConnection.fetchOne(db, key: connectionID) else { return }
            connection.status = status
            connection.lastCheckedAt = .storableNow
            if let account {
                connection.accountId = account.id ?? connection.accountId
                connection.displayName = account.displayName ?? connection.displayName
                connection.avatarUrl = account.avatarURL ?? connection.avatarUrl
            }
            try connection.update(db)
        }
    }

    /// Boards that would be affected by removing this connection (spec §10).
    public func boards(usingConnection connectionID: String) async throws -> [Board] {
        try await database.reader.read { db in
            try Board
                .filter(Board.CodingKeys.connectionId == connectionID)
                .order(Board.CodingKeys.position)
                .fetchAll(db)
        }
    }

    /// Removes the connection. Its boards and their tasks survive — the tasks carry sessions,
    /// which are the valuable history (spec §10).
    public func delete(id: String) async throws {
        try await database.writer.write { _ = try JiraConnection.deleteOne($0, key: id) }
    }
}
