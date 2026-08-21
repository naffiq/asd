import ASDCore
import Foundation
import GRDB

public struct BoardStore: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Reads

    public func all() async throws -> [Board] {
        try await database.reader.read { try Self.ordered.fetchAll($0) }
    }

    public func board(id: String) async throws -> Board? {
        try await database.reader.read { try Board.fetchOne($0, key: id) }
    }

    /// Emits the current list immediately, then again after every change that affects it.
    public func observeAll() -> AsyncValueObservation<[Board]> {
        ValueObservation
            .tracking { try Self.ordered.fetchAll($0) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    /// Follows one board, so edits to it — a rename, a column change — reach the board view.
    public func observeBoard(id: String) -> AsyncValueObservation<Board?> {
        ValueObservation
            .tracking { try Board.fetchOne($0, key: id) }
            .removeDuplicates()
            .values(in: database.reader)
    }

    private static var ordered: QueryInterfaceRequest<Board> {
        Board.order(Board.CodingKeys.position, Board.CodingKeys.createdAt)
    }

    // MARK: - Writes

    /// Passing nil for `columns` means "the defaults", which is stored as nothing at all — a
    /// board created that way follows `BoardColumn.defaults` when those change.
    @discardableResult
    public func create(
        title: String,
        kind: Board.Kind = .local,
        defaultWorkspaceId: String? = nil,
        columns: [BoardColumn]? = nil
    ) async throws -> Board {
        try await database.writer.write { db in
            let nextPosition = try Int.fetchOne(
                db, sql: "SELECT coalesce(max(position) + 1, 0) FROM board"
            ) ?? 0
            let board = Board(
                title: title,
                kind: kind,
                defaultWorkspaceId: defaultWorkspaceId,
                columns: columns,
                position: nextPosition
            )
            try board.insert(db)
            return board
        }
    }

    public func update(_ board: Board) async throws {
        try await database.writer.write { try board.update($0) }
    }

    /// Replaces a board's columns. Storing nil restores the defaults.
    public func setColumns(_ columns: [BoardColumn]?, on boardID: String) async throws {
        try await database.writer.write { db in
            guard var board = try Board.fetchOne(db, key: boardID) else { return }
            board.columns = columns
            try board.update(db)
        }
    }

    /// Appends a column, generating an id that is unique *at the moment of the write*.
    ///
    /// Read-modify-write happens inside the transaction. Doing it in the caller means reading a
    /// copy of the board that the observation has not refreshed yet, so two quick edits each
    /// write their own version of the list and the first one is lost.
    @discardableResult
    public func addColumn(title: String, on boardID: String) async throws -> BoardColumn? {
        try await database.writer.write { db in
            guard var board = try Board.fetchOne(db, key: boardID) else { return nil }
            var columns = board.effectiveColumns
            let column = BoardColumn(
                id: BoardColumn.uniqueID(for: title, among: columns),
                title: title
            )
            columns.append(column)
            board.columns = columns
            try board.update(db)
            return column
        }
    }

    /// Renames a column. The id is untouched, so not a single card moves.
    public func renameColumn(_ columnID: String, to title: String, on boardID: String) async throws {
        try await database.writer.write { db in
            guard var board = try Board.fetchOne(db, key: boardID) else { return }
            var columns = board.effectiveColumns
            guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }
            columns[index].title = title
            board.columns = columns
            try board.update(db)
        }
    }

    /// Reorders columns to match `ids`.
    ///
    /// Unknown ids are ignored and columns the caller did not mention keep their relative order
    /// at the end — so a reorder computed from a slightly stale view cannot drop a column that
    /// was added in the meantime.
    public func reorderColumns(ids: [String], on boardID: String) async throws {
        try await database.writer.write { db in
            guard var board = try Board.fetchOne(db, key: boardID) else { return }
            let existing = board.effectiveColumns
            let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

            var seen = Set<String>()
            var ordered = ids.compactMap { byID[$0] }.filter { seen.insert($0.id).inserted }
            ordered += existing.filter { !seen.contains($0.id) }

            board.columns = ordered
            try board.update(db)
        }
    }

    /// Moves every task in `column` to `destination` on this board, then drops the column.
    ///
    /// Done in one transaction: a crash between the two halves would leave cards stranded in a
    /// status with no column, which is exactly the state this is meant to avoid.
    public func removeColumn(
        _ columnID: String,
        movingTasksTo destination: String?,
        on boardID: String
    ) async throws {
        try await database.writer.write { db in
            guard var board = try Board.fetchOne(db, key: boardID) else { return }

            try db.execute(
                sql: """
                    UPDATE task SET status = ?
                    WHERE status = ?
                      AND id IN (SELECT task_id FROM board_task WHERE board_id = ?)
                    """,
                arguments: [destination, columnID, boardID]
            )

            board.columns = board.effectiveColumns.filter { $0.id != columnID }
            try board.update(db)
        }
    }

    public func delete(id: String) async throws {
        try await database.writer.write { db in
            _ = try Board.deleteOne(db, key: id)
            try Self.renumber(db)
        }
    }

    /// Rewrites positions so the boards land in the given order.
    ///
    /// Ids that no longer exist are ignored and boards the caller did not mention keep their
    /// relative order at the end — a drag racing a delete must not scramble the rest of the list.
    public func reorder(ids: [String]) async throws {
        try await database.writer.write { db in
            let existing = try Self.ordered.fetchAll(db)
            let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

            var seen = Set<String>()
            var ordered = ids.compactMap { byID[$0] }.filter { seen.insert($0.id).inserted }
            ordered += existing.filter { !seen.contains($0.id) }

            for (index, board) in ordered.enumerated() where board.position != index {
                var moved = board
                moved.position = index
                try moved.update(db)
            }
        }
    }

    /// Closes gaps left by a delete so positions stay a dense 0..<n range.
    private static func renumber(_ db: Database) throws {
        for (index, board) in try ordered.fetchAll(db).enumerated() where board.position != index {
            var moved = board
            moved.position = index
            try moved.update(db)
        }
    }
}
