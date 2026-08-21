import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// Exercises the board model against a real on-disk database.
///
/// The unit tests use an in-memory `DatabaseQueue`, which serialises everything; the app uses a
/// `DatabasePool`, where reads run concurrently with writes. Two live observations plus a stream
/// of writes is the shape that stalls or loses data if the wiring is wrong, and it is not a shape
/// an in-memory queue reproduces.
@MainActor
@Suite("BoardModel on a real database", .tags(.contract))
struct BoardModelDiskContractTests {

    private struct Harness {
        let directory: URL
        let boards: BoardStore
        let tasks: TaskStore
        let model: BoardModel

        @MainActor
        init() async throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("asd-board-\(UUID().uuidString)")
            let database = try AppDatabase.open(
                at: directory.appendingPathComponent("asd.sqlite")
            )
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            let board = try await boards.create(title: "Work")
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database)
            )
        }

        @MainActor
        func started() async -> BoardModel {
            model.start()
            _ = await waitFor { model.hasLoaded }
            return model
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test("both observations start and deliver on a pool-backed database")
    func observationsStart() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }

        let model = await h.started()

        #expect(model.hasLoaded)
        #expect(model.configuredColumns == BoardColumn.defaults)
    }

    // A write through the store while the board observation is live. If those deadlocked, this
    // would hang rather than fail.
    @Test("renaming the board reaches the model while its observations are running")
    func renameReachesModel() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }
        let model = await h.started()

        var renamed = model.board
        renamed.title = "Renamed"
        try await h.boards.update(renamed)

        #expect(await waitFor { model.board.title == "Renamed" })
    }

    // The regression this suite was written for. `board` in memory is only refreshed by the
    // observation, which is asynchronous, so back-to-back edits that each read it would compute
    // their new column list from a stale copy and the earlier edit would vanish.
    @Test("back-to-back column edits do not overwrite each other")
    func backToBackEditsAllSurvive() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }
        let model = await h.started()

        await model.addColumn(title: "Review")
        await model.renameColumn(BoardColumn.defaults[0], to: "Inbox")

        // One condition, not two: waiting on the ids alone is satisfied by the state after the
        // add but before the rename, and the next assertion would then read that same state.
        #expect(await waitFor {
            model.configuredColumns.map(\.id) == ["todo", "doing", "done", "review"]
                && model.configuredColumns.first?.title == "Inbox"
        }, "columns: \(model.configuredColumns)")
    }

    @Test("a burst of column edits all land, in order")
    func columnEditsSettle() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }
        let model = await h.started()

        await model.addColumn(title: "Review")
        await model.renameColumn(BoardColumn.defaults[0], to: "Inbox")
        await model.reorderColumns(ids: ["review", "todo", "doing", "done"])

        #expect(await waitFor {
            model.configuredColumns.map(\.id) == ["review", "todo", "doing", "done"]
                && model.configuredColumns[1].title == "Inbox"
        }, "columns: \(model.configuredColumns)")
    }

    @Test("several columns added in a row all keep distinct ids")
    func rapidAddsKeepDistinctIDs() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }
        let model = await h.started()

        for _ in 0..<5 {
            await model.addColumn(title: "Review")
        }

        #expect(await waitFor { model.configuredColumns.count == 8 })
        #expect(Set(model.configuredColumns.map(\.id)).count == 8, "ids must not collide")
    }

    // A rapid stream of writes while both observations are live: every write wakes both of them
    // on a pool that is also serving them reads.
    @Test("a rapid stream of writes settles without stalling")
    func rapidWritesSettle() async throws {
        let h = try await Harness()
        defer { h.cleanUp() }
        let model = await h.started()

        for index in 0..<10 {
            await model.addTask(title: "Card \(index)", to: BoardColumn.defaults[0])
            if index.isMultiple(of: 2) {
                await model.addColumn(title: "Extra \(index)")
            }
        }

        #expect(await waitFor { model.tasks.count == 10 })
        #expect(await waitFor { model.configuredColumns.count == 8 })
    }

    @Test("everything written survives a reopen of the database file")
    func survivesReopen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-board-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("asd.sqlite")

        let boardID: String
        do {
            let boards = BoardStore(database: try AppDatabase.open(at: url))
            let board = try await boards.create(title: "Work")
            boardID = board.id
            try await boards.setColumns(
                [BoardColumn(id: "backlog", title: "Backlog")], on: board.id
            )
            var renamed = try await boards.board(id: board.id)!
            renamed.title = "Renamed"
            try await boards.update(renamed)
        }

        let reopened = BoardStore(database: try AppDatabase.open(at: url))
        let board = try await reopened.board(id: boardID)

        #expect(board?.title == "Renamed")
        #expect(board?.effectiveColumns.map(\.title) == ["Backlog"])
    }
}
