import ASDCore
import Foundation
import GRDB

/// Projects, and which boards each one gathers.
/// A project with the two numbers the switcher shows next to it.
public struct ProjectSummary: Sendable, Equatable, Identifiable {
    public let project: Project
    public let boardCount: Int
    public let noteCount: Int

    public var id: String { project.id }

    public init(project: Project, boardCount: Int, noteCount: Int) {
        self.project = project
        self.boardCount = boardCount
        self.noteCount = noteCount
    }
}

/// What a project write can refuse to do.
public enum ProjectStoreError: Error, Equatable, Sendable {
    /// The board would be left in no project at all. Since the window is always scoped to one
    /// project, that board would exist and be reachable from nowhere.
    case wouldStrandBoard
}

public struct ProjectStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Reads

    public func all() async throws -> [Project] {
        try await database.reader.read { try Self.ordered.fetchAll($0) }
    }

    public func project(id: String) async throws -> Project? {
        try await database.reader.read { try Project.fetchOne($0, key: id) }
    }

    public func observeAll() -> AsyncValueObservation<[Project]> {
        ValueObservation
            .tracking { try Self.ordered.fetchAll($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// Every project with its board and note counts — what the switcher lists.
    public func observeSummaries() -> AsyncValueObservation<[ProjectSummary]> {
        ValueObservation
            .tracking { try Self.fetchSummaries($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func summaries() async throws -> [ProjectSummary] {
        try await database.reader.read { try Self.fetchSummaries($0) }
    }

    /// For each of this project's boards, how many projects it belongs to. A board down to its
    /// last project cannot be removed from it.
    public func observeBoardMembership(inProject projectID: String) -> AsyncValueObservation<[String: Int]> {
        ValueObservation
            .tracking { try Self.fetchBoardMembership(inProject: projectID, $0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func observeProject(id: String) -> AsyncValueObservation<Project?> {
        ValueObservation
            .tracking { try Project.fetchOne($0, key: id) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// The project's boards, in project order.
    public func boards(inProject projectID: String) async throws -> [Board] {
        try await database.reader.read { try Self.fetchBoards(inProject: projectID, $0) }
    }

    public func observeBoards(inProject projectID: String) -> AsyncValueObservation<[Board]> {
        ValueObservation
            .tracking { try Self.fetchBoards(inProject: projectID, $0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// The ids of every task sitting on one of this project's boards.
    ///
    /// What makes a session — and so a terminal — "part of this project": a session hangs off a
    /// task, a task sits on boards, and the project gathers boards. Distinct, because overlapping
    /// boards routinely show the same task twice.
    public func observeTaskIDs(inProject projectID: String) -> AsyncValueObservation<Set<String>> {
        ValueObservation
            .tracking { try Self.fetchTaskIDs(inProject: projectID, $0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    public func taskIDs(inProject projectID: String) async throws -> Set<String> {
        try await database.reader.read { try Self.fetchTaskIDs(inProject: projectID, $0) }
    }

    /// Which projects a board belongs to. A board can be in several, or in none.
    public func projects(forBoard boardID: String) async throws -> [Project] {
        try await database.reader.read { db in
            try Project
                .filter(
                    sql: "id IN (SELECT project_id FROM project_board WHERE board_id = ?)",
                    arguments: [boardID]
                )
                .order(Project.CodingKeys.position)
                .fetchAll(db)
        }
    }

    // MARK: - Writes

    @discardableResult
    public func create(title: String, summary: String? = nil) async throws -> Project {
        try await database.writer.write { db in
            let nextPosition = try Int.fetchOne(
                db, sql: "SELECT coalesce(max(position) + 1, 0) FROM project"
            ) ?? 0
            let project = Project(title: title, summary: summary, position: nextPosition)
            try project.insert(db)
            return project
        }
    }

    public func update(_ project: Project) async throws {
        try await database.writer.write { try project.update($0) }
    }

    /// Renames inside the transaction, so a rename racing another edit cannot write back a stale
    /// copy of the rest of the record.
    public func rename(_ projectID: String, to title: String) async throws {
        try await database.writer.write { db in
            guard var project = try Project.fetchOne(db, key: projectID) else { return }
            project.title = title
            try project.update(db)
        }
    }

    public func setSummary(_ summary: String?, on projectID: String) async throws {
        try await database.writer.write { db in
            guard var project = try Project.fetchOne(db, key: projectID) else { return }
            project.summary = summary
            try project.update(db)
        }
    }

    /// Deletes the project and its notes. Its boards are only unlinked — a project gathers
    /// boards, it does not own them, so the same rule applies as when a board loses a task.
    public func delete(id: String) async throws {
        try await database.writer.write { db in
            _ = try Project.deleteOne(db, key: id)
            try Self.renumber(db)
        }
    }

    /// Rewrites positions to match `ids`. Unknown ids are ignored and projects the caller did not
    /// mention keep their relative order at the end.
    public func reorder(ids: [String]) async throws {
        try await database.writer.write { db in
            let existing = try Self.ordered.fetchAll(db)
            let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

            var seen = Set<String>()
            var ordered = ids.compactMap { byID[$0] }.filter { seen.insert($0.id).inserted }
            ordered += existing.filter { !seen.contains($0.id) }

            for (index, project) in ordered.enumerated() where project.position != index {
                var moved = project
                moved.position = index
                try moved.update(db)
            }
        }
    }

    // MARK: - Boards in a project

    /// Adds a board to the project. Adding one that is already there is a no-op, not a duplicate.
    public func addBoard(_ boardID: String, to projectID: String) async throws {
        try await database.writer.write { db in
            let alreadyLinked = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM project_board WHERE project_id = ? AND board_id = ?)",
                arguments: [projectID, boardID]
            ) ?? false
            guard !alreadyLinked else { return }

            let nextPosition = try Int.fetchOne(
                db,
                sql: "SELECT coalesce(max(position) + 1, 0) FROM project_board WHERE project_id = ?",
                arguments: [projectID]
            ) ?? 0
            try ProjectBoard(projectId: projectID, boardId: boardID, position: nextPosition)
                .insert(db)
        }
    }

    /// Gathers every board that belongs to no project at all.
    ///
    /// The window is always scoped to a project, so an unfiled board is an invisible board.
    /// This runs at launch and after a project is deleted — the two ways one can appear.
    /// Returns how many were adopted, for the message that says so.
    @discardableResult
    public func adoptOrphanBoards(into projectID: String) async throws -> [Board] {
        try await database.writer.write { db in
            let orphans = try Board.fetchAll(
                db,
                sql: """
                    SELECT * FROM board
                    WHERE id NOT IN (SELECT board_id FROM project_board)
                    ORDER BY position, created_at
                    """
            )
            guard !orphans.isEmpty, try Project.fetchOne(db, key: projectID) != nil else {
                return []
            }
            var nextPosition = try Int.fetchOne(
                db,
                sql: "SELECT coalesce(max(position) + 1, 0) FROM project_board WHERE project_id = ?",
                arguments: [projectID]
            ) ?? 0
            for board in orphans {
                try ProjectBoard(projectId: projectID, boardId: board.id, position: nextPosition)
                    .insert(db)
                nextPosition += 1
            }
            return orphans
        }
    }

    /// Takes the board out of the project. The board, its columns and its tasks are untouched.
    ///
    /// Refuses when this is the board's only project: a board in no project is one the sidebar
    /// can never show again. The caller offers to add it elsewhere first.
    public func removeBoard(_ boardID: String, from projectID: String) async throws {
        try await database.writer.write { db in
            let memberships = try Int.fetchOne(
                db,
                sql: "SELECT count(*) FROM project_board WHERE board_id = ?",
                arguments: [boardID]
            ) ?? 0
            guard memberships > 1 else { throw ProjectStoreError.wouldStrandBoard }

            try db.execute(
                sql: "DELETE FROM project_board WHERE project_id = ? AND board_id = ?",
                arguments: [projectID, boardID]
            )
            try Self.renumberBoards(inProject: projectID, db)
        }
    }

    public func reorderBoards(ids: [String], in projectID: String) async throws {
        try await database.writer.write { db in
            let existing = try Self.fetchBoards(inProject: projectID, db).map(\.id)
            let known = Set(existing)

            var seen = Set<String>()
            var ordered = ids.filter { known.contains($0) && seen.insert($0).inserted }
            ordered += existing.filter { !seen.contains($0) }

            try Self.write(boardOrder: ordered, projectID: projectID, db)
        }
    }

    // MARK: - Helpers

    private static var ordered: QueryInterfaceRequest<Project> {
        Project.order(Project.CodingKeys.position, Project.CodingKeys.createdAt)
    }

    private static func fetchBoards(inProject projectID: String, _ db: Database) throws -> [Board] {
        try Board.fetchAll(
            db,
            sql: """
                SELECT board.* FROM board
                JOIN project_board ON project_board.board_id = board.id
                WHERE project_board.project_id = ?
                ORDER BY project_board.position, board.position
                """,
            arguments: [projectID]
        )
    }

    private static func fetchSummaries(_ db: Database) throws -> [ProjectSummary] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT project.*,
                       (SELECT count(*) FROM project_board WHERE project_id = project.id) AS board_count,
                       (SELECT count(*) FROM note WHERE project_id = project.id) AS note_count
                FROM project
                ORDER BY position, created_at
                """
        ).map { row in
            ProjectSummary(
                project: try Project(row: row),
                boardCount: row["board_count"] ?? 0,
                noteCount: row["note_count"] ?? 0
            )
        }
    }

    private static func fetchBoardMembership(
        inProject projectID: String,
        _ db: Database
    ) throws -> [String: Int] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT board_id, count(*) AS memberships FROM project_board
                WHERE board_id IN (SELECT board_id FROM project_board WHERE project_id = ?)
                GROUP BY board_id
                """,
            arguments: [projectID]
        )
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["board_id"] as String, $0["memberships"] as Int) })
    }

    private static func fetchTaskIDs(inProject projectID: String, _ db: Database) throws -> Set<String> {
        try String.fetchSet(
            db,
            sql: """
                SELECT DISTINCT board_task.task_id FROM board_task
                JOIN project_board ON project_board.board_id = board_task.board_id
                WHERE project_board.project_id = ?
                """,
            arguments: [projectID]
        )
    }

    private static func write(boardOrder ids: [String], projectID: String, _ db: Database) throws {
        for (position, boardID) in ids.enumerated() {
            try db.execute(
                sql: "UPDATE project_board SET position = ? WHERE project_id = ? AND board_id = ?",
                arguments: [position, projectID, boardID]
            )
        }
    }

    private static func renumberBoards(inProject projectID: String, _ db: Database) throws {
        try write(boardOrder: fetchBoards(inProject: projectID, db).map(\.id), projectID: projectID, db)
    }

    /// Closes the gap a delete leaves, so positions stay a dense 0..<n range.
    private static func renumber(_ db: Database) throws {
        for (index, project) in try ordered.fetchAll(db).enumerated() where project.position != index {
            var moved = project
            moved.position = index
            try moved.update(db)
        }
    }
}
