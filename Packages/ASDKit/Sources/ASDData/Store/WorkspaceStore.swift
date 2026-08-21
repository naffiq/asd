import ASDCore
import Foundation
import GRDB

public struct WorkspaceStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    public func all() async throws -> [Workspace] {
        try await database.reader.read { try Self.ordered.fetchAll($0) }
    }

    public func workspace(id: String) async throws -> Workspace? {
        try await database.reader.read { try Workspace.fetchOne($0, key: id) }
    }

    public func observeAll() -> AsyncValueObservation<[Workspace]> {
        ValueObservation
            .tracking { try Self.ordered.fetchAll($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    @discardableResult
    public func create(_ workspace: Workspace) async throws -> Workspace {
        try await database.writer.write { try workspace.insert($0) }
        return workspace
    }

    public func update(_ workspace: Workspace) async throws {
        try await database.writer.write { try workspace.update($0) }
    }

    /// Boards and tasks pointing here keep existing; their reference is nulled by the schema, so
    /// they simply fall through to the next rung of the working-directory chain.
    public func delete(id: String) async throws {
        try await database.writer.write { db in
            _ = try Workspace.deleteOne(db, key: id)
            try db.execute(
                sql: "DELETE FROM app_setting WHERE key = ? AND value = ?",
                arguments: [SettingKey.defaultWorkspaceID.rawValue, id]
            )
        }
    }

    /// The shape the working-directory resolver takes, so callers never hand it a whole record.
    public func reference(id: String?) async throws -> WorkspaceReference? {
        guard let id, let workspace = try await workspace(id: id) else { return nil }
        return WorkspaceReference(
            id: workspace.id,
            name: workspace.name,
            repoPath: workspace.repoPath
        )
    }

    private static var ordered: QueryInterfaceRequest<Workspace> {
        Workspace.order(Workspace.CodingKeys.name)
    }
}
