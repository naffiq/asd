import Foundation
import GRDB

public struct TaskStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Reads

    public func task(id: String) async throws -> TaskItem? {
        try await database.reader.read { try TaskItem.fetchOne($0, key: id) }
    }

    /// A board's tasks in board order. Columns are this list filtered by status, so a single
    /// position per board is enough to order every column.
    public func tasks(onBoard boardID: String) async throws -> [TaskItem] {
        try await database.reader.read { try Self.fetchTasks(onBoard: boardID, $0) }
    }

    /// Finds a mirrored task by the key that is unique within its connection (spec §13.12).
    ///
    /// Deliberately not scoped to a board: overlapping JQL means one issue legitimately appears
    /// on several boards, and each of them must find the *same* task rather than insert its own.
    public func task(connectionID: String, externalKey: String) async throws -> TaskItem? {
        try await database.reader.read { db in
            try TaskItem
                .filter(TaskItem.CodingKeys.connectionId == connectionID)
                .filter(TaskItem.CodingKeys.externalKey == externalKey)
                .fetchOne(db)
        }
    }

    public func boards(forTask taskID: String) async throws -> [Board] {
        try await database.reader.read { db in
            try Board
                .filter(
                    sql: "id IN (SELECT board_id FROM board_task WHERE task_id = ?)",
                    arguments: [taskID]
                )
                .order(Board.CodingKeys.position)
                .fetchAll(db)
        }
    }

    public func observeTasks(onBoard boardID: String) -> AsyncValueObservation<[TaskItem]> {
        ValueObservation
            .tracking { try Self.fetchTasks(onBoard: boardID, $0) }
            // Without this, a write anywhere in `task` or `board_task` re-emits an identical
            // list — a task added to a different board would redraw this one for nothing.
            .removeDuplicates()
            .values(in: database.reader)
    }

    private static func fetchTasks(onBoard boardID: String, _ db: Database) throws -> [TaskItem] {
        try TaskItem.fetchAll(
            db,
            sql: """
                SELECT task.* FROM task
                JOIN board_task ON board_task.task_id = task.id
                WHERE board_task.board_id = ?
                ORDER BY board_task.position, task.created_at
                """,
            arguments: [boardID]
        )
    }

    // MARK: - Writes

    @discardableResult
    public func create(
        title: String,
        description: String? = nil,
        status: String? = nil,
        onBoard boardID: String?
    ) async throws -> TaskItem {
        try await database.writer.write { db in
            let task = TaskItem(title: title, description: description, status: status)
            try task.insert(db)
            if let boardID {
                try Self.link(taskID: task.id, boardID: boardID, db)
            }
            return task
        }
    }

    /// Inserts an already-built task, for a mirror sync that has every field to hand.
    @discardableResult
    public func create(_ task: TaskItem, onBoard boardID: String?) async throws -> TaskItem {
        try await database.writer.write { db in
            try task.insert(db)
            if let boardID {
                try Self.link(taskID: task.id, boardID: boardID, db)
            }
        }
        return task
    }

    public func update(_ task: TaskItem) async throws {
        try await database.writer.write { try task.update($0) }
    }

    /// Deletes the task; `board_task` rows go with it by cascade, sessions survive with a null
    /// `task_id` (spec §4).
    public func delete(id: String) async throws {
        try await database.writer.write { db in
            let boardIDs = try String.fetchAll(
                db, sql: "SELECT board_id FROM board_task WHERE task_id = ?", arguments: [id]
            )
            _ = try TaskItem.deleteOne(db, key: id)
            for boardID in boardIDs {
                try Self.renumber(boardID: boardID, db)
            }
        }
    }

    public func addToBoard(taskID: String, boardID: String) async throws {
        try await database.writer.write { try Self.link(taskID: taskID, boardID: boardID, $0) }
    }

    public func removeFromBoard(taskID: String, boardID: String) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "DELETE FROM board_task WHERE task_id = ? AND board_id = ?",
                arguments: [taskID, boardID]
            )
            try Self.renumber(boardID: boardID, db)
        }
    }

    /// Moves a task to `index` within the `status` column of `board`, setting its status to match.
    ///
    /// `index` counts cards inside the destination column, which is what a drop reports; the
    /// board-wide position is derived from it. Out-of-range values are clamped rather than
    /// rejected — dropping below the last card legitimately reports one past the end.
    public func move(taskID: String, toStatus status: String?, onBoard boardID: String, index: Int) async throws {
        try await database.writer.write { db in
            let ordered = try Self.fetchTasks(onBoard: boardID, db)
            guard let moved = ordered.first(where: { $0.id == taskID }) else { return }

            if moved.status != status {
                var updated = moved
                updated.status = status
                try updated.update(db)
            }

            var remaining = ordered.filter { $0.id != taskID }

            // Translate the column index into a position in the board-wide list: the task goes
            // immediately before whichever card currently holds that slot in the column, or at
            // the end of the board when the column has no card that far along.
            let columnMembers = remaining.enumerated().filter { $0.element.status == status }
            let clamped = min(max(index, 0), columnMembers.count)
            let insertionPoint = clamped < columnMembers.count
                ? columnMembers[clamped].offset
                : (columnMembers.last.map { $0.offset + 1 } ?? remaining.count)

            remaining.insert(moved, at: insertionPoint)

            try Self.write(order: remaining.map(\.id), boardID: boardID, db)
        }
    }

    // MARK: - Helpers

    private static func link(taskID: String, boardID: String, _ db: Database) throws {
        let alreadyLinked = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM board_task WHERE task_id = ? AND board_id = ?)",
            arguments: [taskID, boardID]
        ) ?? false
        guard !alreadyLinked else { return }

        let nextPosition = try Int.fetchOne(
            db,
            sql: "SELECT coalesce(max(position) + 1, 0) FROM board_task WHERE board_id = ?",
            arguments: [boardID]
        ) ?? 0
        try BoardTask(boardId: boardID, taskId: taskID, position: nextPosition).insert(db)
    }

    private static func write(order taskIDs: [String], boardID: String, _ db: Database) throws {
        for (position, taskID) in taskIDs.enumerated() {
            try db.execute(
                sql: "UPDATE board_task SET position = ? WHERE board_id = ? AND task_id = ?",
                arguments: [position, boardID, taskID]
            )
        }
    }

    private static func renumber(boardID: String, _ db: Database) throws {
        let ordered = try fetchTasks(onBoard: boardID, db)
        try write(order: ordered.map(\.id), boardID: boardID, db)
    }
}
