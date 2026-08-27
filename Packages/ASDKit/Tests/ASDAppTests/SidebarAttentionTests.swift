import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// The badge beside a board in the sidebar. The point of it is to be rare: a mark on every row
/// is a mark on no row, so only the states that want something from a person qualify.
@MainActor
@Suite("What a board in the sidebar is doing")
struct SidebarAttentionTests {

    private struct Harness {
        let database: AppDatabase
        let tasks: TaskStore
        let sessions: SessionStore
        let boards: BoardStore
        let model: ProjectModel
        let board: Board

        @MainActor
        init() async throws {
            database = try AppDatabase.inMemory()
            tasks = TaskStore(database: database)
            sessions = SessionStore(database: database)
            boards = BoardStore(database: database)
            let projects = ProjectStore(database: database)
            let project = try await projects.create(title: "ASD")
            board = try await boards.create(title: "Sprint 24")
            try await projects.addBoard(board.id, to: project.id)
            model = ProjectModel(
                project: project,
                projects: projects,
                notes: NoteStore(database: database),
                boards: boards,
                sessions: sessions
            )
        }

        @MainActor
        func card(_ title: String, state: SessionState) async throws {
            let task = try await tasks.create(title: title, status: "doing", onBoard: board.id)
            try await sessions.create(Session(taskId: task.id, state: state))
        }
    }

    @Test("a board with a stalled agent is badged with it")
    func waitingWins() async throws {
        let h = try await Harness()
        try await h.card("Running", state: .running)
        try await h.card("Stalled", state: .waitingInput)
        h.model.start()

        #expect(await waitFor { h.model.attention(onBoard: h.board.id)?.state == .waitingInput })
        #expect(h.model.attention(onBoard: h.board.id)?.count == 1)
    }

    @Test("the badge counts everything in the state it names")
    func countsTheState() async throws {
        let h = try await Harness()
        try await h.card("One", state: .running)
        try await h.card("Two", state: .running)
        h.model.start()

        #expect(await waitFor {
            h.model.attention(onBoard: h.board.id).map { $0.state == .running && $0.count == 2 }
                ?? false
        })
    }

    // A board full of history is not asking for anything, and a badge on it is noise that makes
    // the one badge that matters harder to find.
    @Test("closed and resumable sessions do not badge a board")
    func settledStatesAreNotBadged() async throws {
        let h = try await Harness()
        try await h.card("Old", state: .ended)
        try await h.card("Paused", state: .resumable)
        h.model.start()

        #expect(await waitFor { h.model.boardSessionStates[h.board.id]?.isEmpty == false })
        #expect(h.model.attention(onBoard: h.board.id) == nil)
    }

    @Test("a board nothing has run on has no badge")
    func noSessions() async throws {
        let h = try await Harness()
        h.model.start()

        #expect(await waitFor { h.model.hasLoaded })
        #expect(h.model.attention(onBoard: h.board.id) == nil)
    }

    // Half the suite builds a project model without a session store. It has to stay a working
    // project model — just one with no badges.
    @Test("a project built without a session store simply has no badges")
    func withoutSessionStore() async throws {
        let database = try AppDatabase.inMemory()
        let projects = ProjectStore(database: database)
        let project = try await projects.create(title: "ASD")
        let model = ProjectModel(
            project: project,
            projects: projects,
            notes: NoteStore(database: database),
            boards: BoardStore(database: database)
        )

        model.start()

        #expect(await waitFor { model.hasLoaded })
        #expect(model.attention(onBoard: "anything") == nil)
    }
}
