import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("BoardListModel")
struct BoardListModelTests {

    private func makeModel() throws -> (BoardListModel, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (BoardListModel(store: BoardStore(database: db)), db)
    }

    @Test("starts empty and loads what is there")
    func loadsExisting() async throws {
        let (model, db) = try makeModel()
        try await BoardStore(database: db).create(title: "Existing")

        #expect(model.boards.isEmpty)
        model.start()

        #expect(await waitFor { model.boards.map(\.title) == ["Existing"] })
        #expect(model.hasLoaded)
    }

    @Test("a created board shows up without an explicit reload")
    func createIsObserved() async throws {
        let (model, _) = try makeModel()
        model.start()
        _ = await waitFor { model.hasLoaded }

        await model.create(title: "Work")

        #expect(await waitFor { model.boards.map(\.title) == ["Work"] })
    }

    // Otherwise a stray Return in the "new board" field creates an unnamed row.
    @Test("a blank title creates nothing", arguments: ["", "   ", "\n"])
    func blankTitleIsRejected(title: String) async throws {
        let (model, database) = try makeModel()

        let created = await model.create(title: title)

        #expect(created == nil)
        #expect(try await BoardStore(database: database).all().isEmpty)
    }

    @Test("titles are trimmed on the way in")
    func titlesAreTrimmed() async throws {
        let (model, _) = try makeModel()

        let board = await model.create(title: "  Work  ")

        #expect(board?.title == "Work")
    }

    @Test("renaming a board reaches the list without a reload")
    func renameIsObserved() async throws {
        let (model, _) = try makeModel()
        model.start()
        let board = await model.create(title: "Work")!
        _ = await waitFor { !model.boards.isEmpty }

        await model.rename(board, to: "Renamed")

        #expect(await waitFor { model.boards.map(\.title) == ["Renamed"] })
    }

    @Test("a renamed board keeps its identity, so the selection survives")
    func renameKeepsIdentity() async throws {
        let (model, _) = try makeModel()
        model.start()
        let board = await model.create(title: "Work")!
        _ = await waitFor { !model.boards.isEmpty }

        await model.rename(board, to: "Renamed")
        _ = await waitFor { model.boards.first?.title == "Renamed" }

        #expect(model.boards.first?.id == board.id)
    }

    @Test("board names are trimmed when renaming, as when creating")
    func renameTrims() async throws {
        let (model, database) = try makeModel()
        let board = await model.create(title: "Work")!

        await model.rename(board, to: "  Renamed  ")

        #expect(try await BoardStore(database: database).board(id: board.id)?.title == "Renamed")
    }

    @Test("renaming to blank leaves the old name alone")
    func renameToBlankIsIgnored() async throws {
        let (model, database) = try makeModel()
        let board = await model.create(title: "Work")!

        await model.rename(board, to: "   ")

        #expect(try await BoardStore(database: database).board(id: board.id)?.title == "Work")
    }

    @Test("deleting removes the board from the list")
    func deleteIsObserved() async throws {
        let (model, _) = try makeModel()
        model.start()
        let board = await model.create(title: "Work")!
        _ = await waitFor { !model.boards.isEmpty }

        await model.delete(board)

        #expect(await waitFor { model.boards.isEmpty })
    }

    @Test("stopping ends the observation")
    func stopEndsObservation() async throws {
        let (model, _) = try makeModel()
        model.start()
        _ = await waitFor { model.hasLoaded }

        model.stop()
        await model.create(title: "After stop")

        // Nothing should arrive; give the observation a chance to prove it is gone.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.boards.isEmpty)
    }

    @Test("starting twice does not start a second observation")
    func startIsIdempotent() async throws {
        let (model, _) = try makeModel()

        model.start()
        model.start()
        await model.create(title: "Work")

        #expect(await waitFor { model.boards.count == 1 })
    }
}

@MainActor
@Suite("BoardModel")
struct BoardModelTests {

    private struct Harness {
        let database: AppDatabase
        let model: BoardModel
        let tasks: TaskStore
        let settings: AppSettingsStore

        @MainActor
        init(kind: Board.Kind = .local) async throws {
            database = try AppDatabase.inMemory()
            tasks = TaskStore(database: database)
            settings = AppSettingsStore(database: database)
            let boards = BoardStore(database: database)
            let board = try await boards.create(title: "Work", kind: kind)
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database)
            )
        }
    }

    private var todo: BoardColumn { BoardColumn.defaults[0] }
    private var doing: BoardColumn { BoardColumn.defaults[1] }

    @Test("a board starts with the default columns")
    func defaultColumns() async throws {
        let h = try await Harness()
        h.model.start()

        #expect(await waitFor { h.model.hasLoaded })
        #expect(h.model.columns == BoardColumn.defaults)
    }

    @Test("a card added to a column shows up in it")
    func addTask() async throws {
        let h = try await Harness()
        h.model.start()
        _ = await waitFor { h.model.hasLoaded }

        await h.model.addTask(title: "Write it", to: todo)

        #expect(await waitFor { h.model.tasks(in: todo).map(\.title) == ["Write it"] })
        #expect(h.model.count(in: doing) == 0)
    }

    @Test("a blank card title adds nothing")
    func blankTaskTitleIsRejected() async throws {
        let h = try await Harness()

        let created = await h.model.addTask(title: "  ", to: todo)

        #expect(created == nil)
    }

    @Test("moving a card between columns is reflected in both")
    func moveBetweenColumns() async throws {
        let h = try await Harness()
        h.model.start()
        _ = await waitFor { h.model.hasLoaded }
        let task = await h.model.addTask(title: "Start it", to: todo)!
        _ = await waitFor { h.model.count(in: todo) == 1 }

        await h.model.move(task, to: doing, at: 0)

        #expect(await waitFor { h.model.count(in: todo) == 0 && h.model.count(in: doing) == 1 })
    }

    // A status with no matching column would make its cards invisible. Routine on mirrored
    // boards, whose statuses come from Jira.
    @Test("a card in an unconfigured status gets a column so it stays visible")
    func unknownStatusGetsColumn() async throws {
        let h = try await Harness()
        h.model.start()
        _ = await waitFor { h.model.hasLoaded }

        _ = try await h.tasks.create(title: "In review", status: "review", onBoard: h.model.board.id)

        #expect(await waitFor { h.model.columns.map(\.id).contains("review") })
        #expect(
            h.model.tasks(in: BoardColumn(id: "review", title: "review")).map(\.title)
                == ["In review"]
        )
    }

    // Spec §9: a mirrored board is read-only end to end — not merely visually disabled.
    @Test("a mirrored board refuses every write")
    func mirroredBoardIsReadOnly() async throws {
        let h = try await Harness(kind: .jiraMirror)
        h.model.start()
        _ = await waitFor { h.model.hasLoaded }

        #expect(!h.model.isEditable)
        #expect(await h.model.addTask(title: "Nope", to: todo) == nil)

        try? await Task.sleep(for: .milliseconds(30))
        #expect(h.model.tasks.isEmpty)
    }

    @Test("removing a card from the board keeps the task itself")
    func removeFromBoardKeepsTask() async throws {
        let h = try await Harness()
        h.model.start()
        _ = await waitFor { h.model.hasLoaded }
        let task = await h.model.addTask(title: "Shared", to: todo)!
        _ = await waitFor { h.model.count(in: todo) == 1 }

        await h.model.removeFromBoard(task)

        #expect(await waitFor { h.model.tasks.isEmpty })
        #expect(try await h.tasks.task(id: task.id) != nil)
    }
}
