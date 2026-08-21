import Foundation
import GRDB
import Testing
@testable import ASDData

@Suite("TaskStore")
struct TaskStoreTests {

    private struct Harness {
        let database: AppDatabase
        let boards: BoardStore
        let tasks: TaskStore
        let board: Board

        init() async throws {
            database = try AppDatabase.inMemory()
            boards = BoardStore(database: database)
            tasks = TaskStore(database: database)
            board = try await boards.create(title: "Work")
        }

        /// Titles in each column, in board order.
        func column(_ status: String) async throws -> [String] {
            try await tasks.tasks(onBoard: board.id)
                .filter { $0.status == status }
                .map(\.title)
        }

        @discardableResult
        func add(_ title: String, status: String = "todo") async throws -> TaskItem {
            try await tasks.create(title: title, status: status, onBoard: board.id)
        }
    }

    // MARK: - Creating

    @Test("a task created on a board appears on it")
    func createPutsTaskOnBoard() async throws {
        let h = try await Harness()

        let task = try await h.add("Write the thing")

        #expect(try await h.tasks.tasks(onBoard: h.board.id).map(\.id) == [task.id])
        #expect(task.source == .local)
        #expect(!task.isReadOnly)
    }

    @Test("new tasks are appended, keeping the order they were added in")
    func createAppends() async throws {
        let h = try await Harness()

        try await h.add("First")
        try await h.add("Second")
        try await h.add("Third")

        #expect(try await h.column("todo") == ["First", "Second", "Third"])
    }

    @Test("a task can exist without belonging to any board")
    func createWithoutBoard() async throws {
        let h = try await Harness()

        let task = try await h.tasks.create(title: "Loose", status: "todo", onBoard: nil)

        #expect(try await h.tasks.task(id: task.id) != nil)
        #expect(try await h.tasks.tasks(onBoard: h.board.id).isEmpty)
    }

    // MARK: - Editing

    @Test("edits persist")
    func updatePersists() async throws {
        let h = try await Harness()
        var task = try await h.add("Draft")

        task.title = "Final"
        task.description = "with a body"
        try await h.tasks.update(task)

        let reloaded = try await h.tasks.task(id: task.id)
        #expect(reloaded?.title == "Final")
        #expect(reloaded?.description == "with a body")
    }

    @Test("deleting a task removes it from every board it was on")
    func deleteRemovesFromBoards() async throws {
        let h = try await Harness()
        let other = try await h.boards.create(title: "Other")
        let task = try await h.add("Everywhere")
        try await h.tasks.addToBoard(taskID: task.id, boardID: other.id)

        try await h.tasks.delete(id: task.id)

        #expect(try await h.tasks.tasks(onBoard: h.board.id).isEmpty)
        #expect(try await h.tasks.tasks(onBoard: other.id).isEmpty)
    }

    // MARK: - Several boards

    // Spec §4: overlapping JQL means one task legitimately sits on several boards, each with its
    // own ordering.
    @Test("a task on two boards keeps a separate position on each")
    func positionsArePerBoard() async throws {
        let h = try await Harness()
        let other = try await h.boards.create(title: "Other")

        let shared = try await h.add("Shared")
        try await h.add("Only here")
        try await h.tasks.addToBoard(taskID: shared.id, boardID: other.id)
        let otherOnly = try await h.tasks.create(title: "Other only", status: "todo", onBoard: other.id)

        try await h.tasks.move(taskID: shared.id, toStatus: "todo", onBoard: other.id, index: 1)

        #expect(try await h.column("todo") == ["Shared", "Only here"])
        #expect(
            try await h.tasks.tasks(onBoard: other.id).map(\.title) == [otherOnly.title, "Shared"]
        )
    }

    @Test("removing a task from one board leaves it on the others")
    func removeFromOneBoard() async throws {
        let h = try await Harness()
        let other = try await h.boards.create(title: "Other")
        let task = try await h.add("Shared")
        try await h.tasks.addToBoard(taskID: task.id, boardID: other.id)

        try await h.tasks.removeFromBoard(taskID: task.id, boardID: h.board.id)

        #expect(try await h.tasks.tasks(onBoard: h.board.id).isEmpty)
        #expect(try await h.tasks.tasks(onBoard: other.id).map(\.title) == ["Shared"])
        #expect(try await h.tasks.task(id: task.id) != nil)
    }

    @Test("adding a task to a board it is already on does not duplicate it")
    func addToBoardIsIdempotent() async throws {
        let h = try await Harness()
        let task = try await h.add("Once")

        try await h.tasks.addToBoard(taskID: task.id, boardID: h.board.id)

        #expect(try await h.tasks.tasks(onBoard: h.board.id).count == 1)
    }

    // MARK: - Moving between columns

    @Test("moving to another column changes the task's status")
    func moveChangesStatus() async throws {
        let h = try await Harness()
        let task = try await h.add("Start it")

        try await h.tasks.move(taskID: task.id, toStatus: "doing", onBoard: h.board.id, index: 0)

        #expect(try await h.tasks.task(id: task.id)?.status == "doing")
        #expect(try await h.column("todo").isEmpty)
        #expect(try await h.column("doing") == ["Start it"])
    }

    @Test("a task dropped into an empty column lands in it")
    func moveIntoEmptyColumn() async throws {
        let h = try await Harness()
        try await h.add("A")
        let b = try await h.add("B")

        try await h.tasks.move(taskID: b.id, toStatus: "done", onBoard: h.board.id, index: 0)

        #expect(try await h.column("todo") == ["A"])
        #expect(try await h.column("done") == ["B"])
    }

    @Test("a task dropped at an index lands exactly there")
    func moveToIndex() async throws {
        let h = try await Harness()
        try await h.add("A")
        try await h.add("B")
        let c = try await h.add("C")

        try await h.tasks.move(taskID: c.id, toStatus: "todo", onBoard: h.board.id, index: 1)

        #expect(try await h.column("todo") == ["A", "C", "B"])
    }

    @Test("moving a task to the front of its own column works")
    func moveToFrontOfSameColumn() async throws {
        let h = try await Harness()
        try await h.add("A")
        try await h.add("B")
        let c = try await h.add("C")

        try await h.tasks.move(taskID: c.id, toStatus: "todo", onBoard: h.board.id, index: 0)

        #expect(try await h.column("todo") == ["C", "A", "B"])
    }

    @Test("moving a task to where it already is changes nothing")
    func moveToSamePlaceIsStable() async throws {
        let h = try await Harness()
        try await h.add("A")
        let b = try await h.add("B")
        try await h.add("C")

        try await h.tasks.move(taskID: b.id, toStatus: "todo", onBoard: h.board.id, index: 1)

        #expect(try await h.column("todo") == ["A", "B", "C"])
    }

    // A drop below the last card reports an index one past the end; clamping keeps it a move
    // rather than an error.
    @Test("an index past the end appends instead of failing", arguments: [3, 99])
    func indexPastEndAppends(index: Int) async throws {
        let h = try await Harness()
        let a = try await h.add("A")
        try await h.add("B")
        try await h.add("C")

        try await h.tasks.move(taskID: a.id, toStatus: "todo", onBoard: h.board.id, index: index)

        #expect(try await h.column("todo") == ["B", "C", "A"])
    }

    @Test("a negative index is clamped to the front")
    func negativeIndexClamps() async throws {
        let h = try await Harness()
        try await h.add("A")
        let b = try await h.add("B")

        try await h.tasks.move(taskID: b.id, toStatus: "todo", onBoard: h.board.id, index: -5)

        #expect(try await h.column("todo") == ["B", "A"])
    }

    @Test("moving a task that is not on the board does nothing")
    func moveUnknownTaskIsANoOp() async throws {
        let h = try await Harness()
        try await h.add("A")

        try await h.tasks.move(taskID: "ghost", toStatus: "todo", onBoard: h.board.id, index: 0)

        #expect(try await h.column("todo") == ["A"])
    }

    @Test("moving between columns leaves the other columns untouched")
    func moveDoesNotDisturbOtherColumns() async throws {
        let h = try await Harness()
        try await h.add("T1")
        try await h.add("T2")
        let d1 = try await h.tasks.create(title: "D1", status: "doing", onBoard: h.board.id)
        _ = try await h.tasks.create(title: "D2", status: "doing", onBoard: h.board.id)

        try await h.tasks.move(taskID: d1.id, toStatus: "done", onBoard: h.board.id, index: 0)

        #expect(try await h.column("todo") == ["T1", "T2"])
        #expect(try await h.column("doing") == ["D2"])
        #expect(try await h.column("done") == ["D1"])
    }

    // MARK: - Observation

    @Test("observers of a board see its tasks change")
    func observesBoardTasks() async throws {
        let h = try await Harness()
        try await h.add("First")

        var iterator = h.tasks.observeTasks(onBoard: h.board.id).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.title) == ["First"])

        try await h.add("Second")
        #expect(try await iterator.next()?.map(\.title) == ["First", "Second"])
    }

    @Test("a board's observer ignores tasks on other boards")
    func observationIsScopedToBoard() async throws {
        let h = try await Harness()
        let other = try await h.boards.create(title: "Other")
        try await h.add("Mine")

        var iterator = h.tasks.observeTasks(onBoard: h.board.id).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.title) == ["Mine"])

        _ = try await h.tasks.create(title: "Theirs", status: "todo", onBoard: other.id)
        try await h.add("Mine too")

        #expect(try await iterator.next()?.map(\.title) == ["Mine", "Mine too"])
    }
}
