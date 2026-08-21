import Foundation
import GRDB

/// Minimal row inserts for tests that care about one column and need the other NOT NULLs filled in.
///
/// Deliberately raw SQL rather than the record types: these fixtures are also what the schema
/// tests use to prove the schema, and going through records would test the records instead.
public enum Fixtures {
    /// A `Date` rather than a string so GRDB writes its own canonical format — mixing
    /// hand-written ISO strings with GRDB-encoded dates makes comparisons quietly wrong.
    public static let referenceDate = Date(timeIntervalSince1970: 1_787_000_000)

    public static func insertConnection(
        _ db: Database,
        id: String,
        site: String = "https://acme.atlassian.net",
        email: String = "someone@example.com"
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO jira_connection
                  (id, label, site_url, deployment, account_email, keychain_ref, status, created_at)
                VALUES (?, ?, ?, 'cloud', ?, ?, 'ok', ?)
                """,
            arguments: [id, "Acme", site, email, "keychain-\(id)", referenceDate]
        )
    }

    public static func insertWorkspace(
        _ db: Database,
        id: String,
        name: String = "Workspace",
        repoPath: String = "/tmp/repo"
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO workspace (id, name, repo_path, created_at)
                VALUES (?, ?, ?, ?)
                """,
            arguments: [id, name, repoPath, referenceDate]
        )
    }

    public static func insertBoard(
        _ db: Database,
        id: String,
        title: String = "Board",
        kind: String = "local",
        position: Int = 0
    ) throws {
        try db.execute(
            sql: "INSERT INTO board (id, title, kind, position, created_at) VALUES (?, ?, ?, ?, ?)",
            arguments: [id, title, kind, position, referenceDate]
        )
    }

    public static func insertProject(
        _ db: Database,
        id: String,
        title: String = "Project",
        position: Int = 0
    ) throws {
        try db.execute(
            sql: "INSERT INTO project (id, title, position, created_at) VALUES (?, ?, ?, ?)",
            arguments: [id, title, position, referenceDate]
        )
    }

    public static func insertNote(
        _ db: Database,
        id: String,
        projectID: String,
        parentID: String? = nil,
        title: String = "Note",
        position: Int = 0
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO note (id, project_id, parent_id, title, position, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [id, projectID, parentID, title, position, referenceDate, referenceDate]
        )
    }

    public static func insertTask(
        _ db: Database,
        id: String,
        title: String = "Task",
        source: String = "local",
        connectionID: String? = nil,
        key: String? = nil
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO task (id, source, connection_id, external_key, title, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [id, source, connectionID, key, title, referenceDate]
        )
    }

    public static func insertSession(
        _ db: Database,
        id: String,
        taskID: String?,
        state: String = "running",
        origin: String = "tracker"
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO session (id, task_id, state, origin, started_at)
                VALUES (?, ?, ?, ?, ?)
                """,
            arguments: [id, taskID, state, origin, referenceDate]
        )
    }
}
