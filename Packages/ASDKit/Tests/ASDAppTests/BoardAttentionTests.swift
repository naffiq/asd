import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("What a board says it is doing")
struct BoardAttentionTests {

    private struct Harness {
        let database: AppDatabase
        let tasks: TaskStore
        let sessions: SessionStore
        let model: BoardModel

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            tasks = TaskStore(database: database)
            sessions = SessionStore(database: database)
            let boards = BoardStore(database: database)
            let board = try await boards.create(title: "Sprint 24")
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database),
                sessions: sessions
            )
        }
    }

    @Test("a card carries the session that most needs a person")
    func highlightPerCard() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Migrate", status: "doing", onBoard: h.model.board.id)
        try await h.sessions.create(Session(taskId: task.id, state: .ended))
        try await h.sessions.create(
            Session(taskId: task.id, branch: "agent/asd-138", state: .waitingInput)
        )
        h.model.start()

        #expect(await waitFor { h.model.highlight(forTask: task.id)?.state == .waitingInput })
        #expect(h.model.highlight(forTask: task.id)?.branch == "agent/asd-138")
    }

    // The banner is the board's way of saying "something here is stalled". Pointing at a card on
    // another board would send the reader somewhere they cannot see from here.
    @Test("the attention list holds only this board's stalled cards")
    func attentionIsScopedToTheBoard() async throws {
        let h = try await Harness()
        let mine = try await h.tasks.create(title: "Mine", status: "doing", onBoard: h.model.board.id)
        let elsewhere = try await h.tasks.create(title: "Elsewhere", status: "doing", onBoard: nil)
        try await h.sessions.create(Session(taskId: mine.id, state: .waitingInput))
        try await h.sessions.create(Session(taskId: elsewhere.id, state: .waitingInput))
        h.model.start()

        #expect(await waitFor { h.model.awaitingInput.count == 1 })
        #expect(h.model.awaitingInput.first?.task.id == mine.id)
    }

    @Test("a board with nothing stalled has an empty attention list")
    func nothingStalled() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Fine", status: "doing", onBoard: h.model.board.id)
        try await h.sessions.create(Session(taskId: task.id, state: .running))
        h.model.start()

        #expect(await waitFor { h.model.highlight(forTask: task.id)?.state == .running })
        #expect(h.model.awaitingInput.isEmpty)
    }

    // The footer answers "how much of this board is in flight", so it counts cards. A task that
    // has collected four resumable sessions over a week is still one card.
    @Test("the footer counts cards, not sessions")
    func footerCountsCards() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Busy", status: "doing", onBoard: h.model.board.id)
        try await h.sessions.create(Session(taskId: task.id, state: .running))
        try await h.sessions.create(Session(taskId: task.id, state: .running))
        h.model.start()

        #expect(await waitFor { h.model.cardsByState == [.running: 1] })
    }

    @Test("cards nothing has run on are counted in no state")
    func untouchedCardsAreNotCounted() async throws {
        let h = try await Harness()
        _ = try await h.tasks.create(title: "Untouched", status: "todo", onBoard: h.model.board.id)
        h.model.start()

        #expect(await waitFor { h.model.hasLoaded })
        #expect(h.model.cardsByState.isEmpty)
    }
}
