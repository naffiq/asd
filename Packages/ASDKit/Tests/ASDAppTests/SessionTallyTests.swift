import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("Session chips on a board card")
struct SessionTallyTests {

    private func session(_ state: SessionState, task: String? = nil) -> Session {
        Session(taskId: task, state: state)
    }

    // MARK: - Tallying

    @Test("one chip per state, carrying how many sessions are in it")
    func countsPerState() async throws {
        let tallies = SessionTally.tallies(for: [
            session(.running),
            session(.running),
            session(.resumable),
        ])

        #expect(tallies == [
            SessionTally(state: .running, count: 2),
            SessionTally(state: .resumable, count: 1),
        ])
    }

    @Test("a state with no sessions gets no chip")
    func emptyStatesAreOmitted() async throws {
        let tallies = SessionTally.tallies(for: [session(.ended)])

        #expect(tallies.map(\.state) == [.ended])
    }

    @Test("no sessions, no chips")
    func noSessions() async throws {
        #expect(SessionTally.tallies(for: []).isEmpty)
    }

    // Spec §7: what is waiting for a person is the one thing that must not be scrolled past, and
    // a card is read at a glance. History goes last because it is the least urgent thing there.
    @Test("chips run most urgent first, with the closed ones last")
    func urgencyOrder() async throws {
        let tallies = SessionTally.tallies(for: [
            session(.ended),
            session(.resumable),
            session(.failed),
            session(.starting),
            session(.running),
            session(.waitingInput),
        ])

        #expect(tallies.map(\.state)
            == [.waitingInput, .running, .starting, .failed, .resumable, .ended])
    }

    @Test("chips are grouped onto the task each session belongs to")
    func groupedByTask() async throws {
        let byTask = SessionTally.talliesByTask([
            session(.running, task: "a"),
            session(.ended, task: "a"),
            session(.waitingInput, task: "b"),
        ])

        #expect(byTask["a"] == [
            SessionTally(state: .running, count: 1),
            SessionTally(state: .ended, count: 1),
        ])
        #expect(byTask["b"] == [SessionTally(state: .waitingInput, count: 1)])
    }

    // Spec §6: a session started outside the app has no task until its worktree is matched to
    // one. It belongs on no card, and must not become a chip on an arbitrary one.
    @Test("a session attached to no task lands on no card")
    func unattachedSessionsAreSkipped() async throws {
        let byTask = SessionTally.talliesByTask([
            session(.running, task: nil),
            session(.running, task: "a"),
        ])

        #expect(byTask.keys.sorted() == ["a"])
    }

    // MARK: - On the board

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
            let board = try await boards.create(title: "Work")
            model = BoardModel(
                board: board,
                tasks: tasks,
                boards: boards,
                workspaces: WorkspaceStore(database: database),
                sessions: sessions
            )
        }
    }

    @Test("a card's chips come from its own task's sessions")
    func boardCarriesTalliesPerTask() async throws {
        let h = try await Harness()
        let mine = try await h.tasks.create(title: "Mine", status: "todo", onBoard: h.model.board.id)
        let other = try await h.tasks.create(title: "Other", status: "todo", onBoard: h.model.board.id)
        try await h.sessions.create(Session(taskId: mine.id, state: .running))
        try await h.sessions.create(Session(taskId: other.id, state: .ended))
        h.model.start()

        #expect(await waitFor {
            h.model.tallies(forTask: mine.id) == [SessionTally(state: .running, count: 1)]
        })
        #expect(h.model.tallies(forTask: other.id) == [SessionTally(state: .ended, count: 1)])
    }

    @Test("a task with no sessions has no chips")
    func taskWithoutSessions() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Idle", status: "todo", onBoard: h.model.board.id)
        h.model.start()

        #expect(await waitFor { h.model.hasLoaded })
        #expect(h.model.tallies(forTask: task.id).isEmpty)
    }

    // The whole point of a chip is that it is current: an agent that starts waiting for input
    // has to turn the card orange without anybody reopening the board.
    @Test("a chip follows the session's state without a reload")
    func chipsFollowState() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Mine", status: "todo", onBoard: h.model.board.id)
        let session = try await h.sessions.create(Session(taskId: task.id, state: .running))
        h.model.start()
        #expect(await waitFor {
            h.model.tallies(forTask: task.id) == [SessionTally(state: .running, count: 1)]
        })

        try await h.sessions.setState(.waitingInput, for: session.id, reason: "hook")

        #expect(await waitFor {
            h.model.tallies(forTask: task.id) == [SessionTally(state: .waitingInput, count: 1)]
        })
    }

    // A board model built without a session store is still a working board — the chips are just
    // absent. Half the test suite constructs one that way.
    @Test("a board with no session store simply shows no chips")
    func withoutSessionStore() async throws {
        let database = try AppDatabase.inMemory()
        let boards = BoardStore(database: database)
        let board = try await boards.create(title: "Work")
        let model = BoardModel(
            board: board,
            tasks: TaskStore(database: database),
            boards: boards,
            workspaces: WorkspaceStore(database: database)
        )

        model.start()

        #expect(await waitFor { model.hasLoaded })
        #expect(model.tallies(forTask: "anything").isEmpty)
    }
}
