import Foundation
import GRDB
import Testing
import ASDTestSupport
@testable import ASDData

@Suite("Schema migrations")
struct MigrationTests {

    @Test("creates every table the app depends on")
    func createsAllTables() throws {
        let db = try AppDatabase.inMemory()
        let tables = try db.reader.read { try Self.tableNames(in: $0) }
        let expected: Set<String> = [
            "board", "jira_connection", "task", "board_task",
            "workspace", "session", "session_event", "app_setting",
            "project", "project_board", "note",
        ]
        #expect(expected.isSubset(of: tables), "missing: \(expected.subtracting(tables).sorted())")
    }

    @Test("creates the indices that keep session lookups off full scans")
    func createsIndices() throws {
        let db = try AppDatabase.inMemory()
        let indices = try db.reader.read { database in
            try String.fetchSet(
                database,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'"
            )
        }
        #expect(indices.contains("idx_session_task"))
        #expect(indices.contains("idx_session_state"))
        #expect(indices.contains("idx_event_session"))
        #expect(indices.contains("idx_note_project"))
        #expect(indices.contains("idx_project_board_project"))
    }

    @Test("migrating an already-migrated database is a no-op")
    func isIdempotent() throws {
        let db = try AppDatabase.inMemory()
        let before = try db.reader.read { try Self.tableNames(in: $0) }

        try AppDatabase.migrator.migrate(db.writer)   // second run, same database

        let after = try db.reader.read { try Self.tableNames(in: $0) }
        #expect(before == after)
    }

    @Test("records every migration it applied, so future versions can be added safely")
    func recordsAppliedMigrations() throws {
        let db = try AppDatabase.inMemory()
        let applied = try db.reader.read { try AppDatabase.migrator.appliedIdentifiers($0) }
        #expect(applied.contains("v1"))
        #expect(applied.contains("v3"))
        let complete = try db.reader.read { try AppDatabase.migrator.hasCompletedMigrations($0) }
        #expect(complete)
    }

    @Test("foreign keys are enforced, not merely declared")
    func enforcesForeignKeys() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: DatabaseError.self) {
            try db.writer.write { database in
                try database.execute(
                    sql: "INSERT INTO board_task (board_id, task_id) VALUES ('ghost', 'ghost')"
                )
            }
        }
    }

    // A board is a view onto tasks, never their owner. Deleting the board must not take the
    // tasks — and their sessions, which are the valuable history — down with it.
    @Test("deleting a board unlinks its tasks but does not delete them")
    func deletingBoardKeepsTasks() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertBoard(database, id: "b1")
            try Fixtures.insertTask(database, id: "t1")
            try database.execute(
                sql: "INSERT INTO board_task (board_id, task_id, position) VALUES ('b1', 't1', 0)")
            try database.execute(sql: "DELETE FROM board WHERE id = 'b1'")
        }
        let tasks = try db.reader.read { try Self.count(of: "task", in: $0) }
        let links = try db.reader.read { try Self.count(of: "board_task", in: $0) }
        #expect(tasks == 1)
        #expect(links == 0)
    }

    @Test("deleting a task orphans its sessions instead of destroying them")
    func deletingTaskKeepsSessions() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertTask(database, id: "t1")
            try Fixtures.insertSession(database, id: "s1", taskID: "t1")
            try database.execute(sql: "DELETE FROM task WHERE id = 't1'")
        }
        let taskID = try db.reader.read { database in
            try Optional<String>.fetchOne(database, sql: "SELECT task_id FROM session WHERE id = 's1'")
        }
        #expect(taskID == .some(nil), "session must survive with a null task_id")
    }

    @Test("deleting a session takes its event log with it")
    func deletingSessionCascadesEvents() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertSession(database, id: "s1", taskID: nil)
            try database.execute(sql: """
                INSERT INTO session_event (session_id, kind, name, created_at)
                VALUES ('s1', 'hook', 'SessionStart', '2026-08-21T10:00:00Z')
                """)
            try database.execute(sql: "DELETE FROM session WHERE id = 's1'")
        }
        let events = try db.reader.read { try Self.count(of: "session_event", in: $0) }
        #expect(events == 0)
    }

    // Spec §13.12: PROJ-1 on two different Jira sites are two different tasks.
    @Test("the same issue key on two connections is two distinct tasks")
    func sameKeyOnTwoConnectionsCoexists() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertConnection(database, id: "c1", site: "https://acme.atlassian.net")
            try Fixtures.insertConnection(database, id: "c2", site: "https://other.atlassian.net")
            try Fixtures.insertTask(database, id: "t1", source: "jira", connectionID: "c1", key: "PROJ-1")
            try Fixtures.insertTask(database, id: "t2", source: "jira", connectionID: "c2", key: "PROJ-1")
        }
        let tasks = try db.reader.read { try Self.count(of: "task", in: $0) }
        #expect(tasks == 2)
    }

    @Test("the same issue key twice on one connection is rejected")
    func duplicateKeyOnOneConnectionIsRejected() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertConnection(database, id: "c1", site: "https://acme.atlassian.net")
            try Fixtures.insertTask(database, id: "t1", source: "jira", connectionID: "c1", key: "PROJ-1")
        }
        #expect(throws: DatabaseError.self) {
            try db.writer.write { database in
                try Fixtures.insertTask(database, id: "t2", source: "jira", connectionID: "c1", key: "PROJ-1")
            }
        }
    }

    // Local tasks all carry NULL connection_id and NULL external_key. SQLite treats NULLs as
    // distinct in a UNIQUE index, so the constraint above does not collapse them into one row.
    @Test("many local tasks coexist despite sharing the unique key's null columns")
    func localTasksAreNotCollapsedByTheUniqueIndex() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            for index in 0..<5 {
                try Fixtures.insertTask(database, id: "t\(index)")
            }
        }
        let tasks = try db.reader.read { try Self.count(of: "task", in: $0) }
        #expect(tasks == 5)
    }

    @Test("one Jira account per site — a duplicate connection is rejected")
    func duplicateConnectionIsRejected() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertConnection(database, id: "c1", site: "https://acme.atlassian.net")
        }
        #expect(throws: DatabaseError.self) {
            try db.writer.write { database in
                try Fixtures.insertConnection(database, id: "c2", site: "https://acme.atlassian.net")
            }
        }
    }

    // A project gathers boards the way a board gathers tasks: it references them, it does not
    // own them. Deleting a project must therefore leave every board — and its cards — standing.
    @Test("deleting a project unlinks its boards but does not delete them")
    func deletingProjectKeepsBoards() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertBoard(database, id: "b1")
            try database.execute(
                sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p1', 'b1', 0)")
            try database.execute(sql: "DELETE FROM project WHERE id = 'p1'")
        }
        #expect(try db.reader.read { try Self.count(of: "board", in: $0) } == 1)
        #expect(try db.reader.read { try Self.count(of: "project_board", in: $0) } == 0)
    }

    // The other direction: a board can be deleted while projects reference it, and only the
    // membership rows go.
    @Test("deleting a board leaves its projects intact")
    func deletingBoardKeepsProjects() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertBoard(database, id: "b1")
            try database.execute(
                sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p1', 'b1', 0)")
            try database.execute(sql: "DELETE FROM board WHERE id = 'b1'")
        }
        #expect(try db.reader.read { try Self.count(of: "project", in: $0) } == 1)
        #expect(try db.reader.read { try Self.count(of: "project_board", in: $0) } == 0)
    }

    @Test("the same board can be gathered by two projects")
    func boardCanBeInSeveralProjects() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertProject(database, id: "p2", position: 1)
            try Fixtures.insertBoard(database, id: "b1")
            try database.execute(
                sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p1', 'b1', 0)")
            try database.execute(
                sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p2', 'b1', 0)")
        }
        #expect(try db.reader.read { try Self.count(of: "project_board", in: $0) } == 2)
    }

    @Test("the same board twice in one project is rejected")
    func duplicateBoardInProjectIsRejected() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertBoard(database, id: "b1")
            try database.execute(
                sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p1', 'b1', 0)")
        }
        #expect(throws: DatabaseError.self) {
            try db.writer.write { database in
                try database.execute(
                    sql: "INSERT INTO project_board (project_id, board_id, position) VALUES ('p1', 'b1', 1)")
            }
        }
    }

    // Notes *are* owned by their project, unlike boards. Deleting the project takes them, and
    // deleting a note takes its whole subtree — which is why the UI has to say how many first.
    @Test("deleting a project deletes its notes, nested ones included")
    func deletingProjectCascadesNotes() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertNote(database, id: "n1", projectID: "p1")
            try Fixtures.insertNote(database, id: "n1a", projectID: "p1", parentID: "n1")
            try database.execute(sql: "DELETE FROM project WHERE id = 'p1'")
        }
        #expect(try db.reader.read { try Self.count(of: "note", in: $0) } == 0)
    }

    @Test("deleting a note takes the notes nested under it")
    func deletingNoteCascadesSubtree() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { database in
            try Fixtures.insertProject(database, id: "p1")
            try Fixtures.insertNote(database, id: "n1", projectID: "p1")
            try Fixtures.insertNote(database, id: "n1a", projectID: "p1", parentID: "n1")
            try Fixtures.insertNote(database, id: "n1a1", projectID: "p1", parentID: "n1a")
            try Fixtures.insertNote(database, id: "n2", projectID: "p1", position: 1)
            try database.execute(sql: "DELETE FROM note WHERE id = 'n1'")
        }
        let remaining = try db.reader.read { database in
            try String.fetchSet(database, sql: "SELECT id FROM note")
        }
        #expect(remaining == ["n2"])
    }

    @Test("a note cannot belong to a project that is not there")
    func noteRequiresItsProject() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: DatabaseError.self) {
            try db.writer.write { database in
                try Fixtures.insertNote(database, id: "n1", projectID: "ghost")
            }
        }
    }

    @Test("a database file round-trips through close and reopen")
    func persistsToDisk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("asd.sqlite")

        do {
            let db = try AppDatabase.open(at: url)
            try db.writer.write { try Fixtures.insertTask($0, id: "t1", title: "Survives") }
        }

        let reopened = try AppDatabase.open(at: url)
        let title = try reopened.reader.read { database in
            try String.fetchOne(database, sql: "SELECT title FROM task WHERE id = 't1'")
        }
        #expect(title == "Survives")
    }

    private static func count(of table: String, in database: Database) throws -> Int {
        try Int.fetchOne(database, sql: "SELECT count(*) FROM \(table)") ?? 0
    }

    private static func tableNames(in database: Database) throws -> Set<String> {
        try String.fetchSet(
            database,
            sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
        )
    }
}
