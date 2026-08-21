import ASDCore
import Foundation
import GRDB
import Testing
@testable import ASDData

@Suite("SessionStore")
struct SessionStoreTests {

    private struct Harness {
        let database: AppDatabase
        let sessions: SessionStore
        let tasks: TaskStore
        let task: TaskItem

        init() async throws {
            database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            tasks = TaskStore(database: database)
            task = try await tasks.create(title: "Do it", onBoard: nil)
        }
    }

    // MARK: - Creating

    @Test("a new session starts in `starting` and is logged")
    func createStartsInStarting() async throws {
        let h = try await Harness()

        let session = try await h.sessions.create(Session(taskId: h.task.id))

        #expect(session.state == .starting)
        #expect(try await h.sessions.session(id: session.id)?.state == .starting)
        #expect(try await h.sessions.events(forSession: session.id).map(\.name) == ["created"])
    }

    @Test("sessions come back newest first")
    func newestFirst() async throws {
        let h = try await Harness()
        let older = Date(timeIntervalSince1970: 1_787_000_000)
        try await h.sessions.create(Session(taskId: h.task.id, title: "older", startedAt: older))
        try await h.sessions.create(
            Session(taskId: h.task.id, title: "newer", startedAt: older.addingTimeInterval(60))
        )

        #expect(try await h.sessions.sessions(forTask: h.task.id).map(\.title) == ["newer", "older"])
    }

    @Test("a session belongs to one task, and other tasks do not see it")
    func scopedToTask() async throws {
        let h = try await Harness()
        let other = try await h.tasks.create(title: "Other", onBoard: nil)
        try await h.sessions.create(Session(taskId: h.task.id))

        #expect(try await h.sessions.sessions(forTask: h.task.id).count == 1)
        #expect(try await h.sessions.sessions(forTask: other.id).isEmpty)
    }

    // Spec §6: a session started from the user's own terminal has no task until it is bound.
    @Test("an adopted session can exist with no task at all")
    func adoptedSessionWithoutTask() async throws {
        let h = try await Harness()

        let session = try await h.sessions.create(Session(taskId: nil, origin: .adopted))

        #expect(try await h.sessions.session(id: session.id)?.origin == .adopted)
        #expect(try await h.sessions.all().count == 1)
    }

    // MARK: - State

    // Spec §4: the event log is the only history there is. A state change nobody logged is a
    // change nobody can explain afterwards.
    @Test("every state change writes an event saying why")
    func stateChangeIsLogged() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))

        try await h.sessions.setState(.running, for: session.id, reason: "SessionStart")

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
        #expect(try await h.sessions.events(forSession: session.id).map(\.name)
            == ["created", "SessionStart"])
    }

    @Test("setting the state it already has changes nothing and logs nothing")
    func redundantStateChangeIsIgnored() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id, state: .running))

        try await h.sessions.setState(.running, for: session.id, reason: "again")

        #expect(try await h.sessions.events(forSession: session.id).count == 1)
    }

    @Test("finishing a session stamps when it ended", arguments: [SessionState.ended, .failed])
    func finishingStampsEndedAt(state: SessionState) async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id, state: .running))

        try await h.sessions.setState(state, for: session.id, reason: "SessionEnd")

        #expect(try await h.sessions.session(id: session.id)?.endedAt != nil)
    }

    // Spec §7: killing the process does not destroy the session — it becomes resumable, and the
    // transcript that makes it resumable stays put.
    @Test("becoming resumable is not an ending")
    func resumableIsNotAnEnding() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(
            Session(taskId: h.task.id, state: .running, transcriptPath: "/tmp/t.jsonl")
        )

        try await h.sessions.setState(.resumable, for: session.id, reason: "process gone")

        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded?.endedAt == nil)
        #expect(reloaded?.transcriptPath == "/tmp/t.jsonl")
        #expect(reloaded?.state.isResumable == true)
    }

    @Test("changing the state of a session that is gone is a no-op, not a crash")
    func stateChangeOnMissingSession() async throws {
        let h = try await Harness()

        try await h.sessions.setState(.ended, for: "ghost", reason: "whatever")
    }

    // MARK: - Reconciler support

    @Test("only sessions expected to have a live process are handed to the reconciler")
    func liveSessionsOnly() async throws {
        let h = try await Harness()
        for state in SessionState.allCases {
            try await h.sessions.create(Session(taskId: h.task.id, title: state.rawValue, state: state))
        }

        let live = try await h.sessions.sessionsExpectingLiveProcess()

        #expect(Set(live.map(\.state)) == SessionState.live)
    }

    // Spec §13.3: a pid on its own gets reused, so the start time is stored alongside it.
    @Test("attaching a host records the reference, the pid and when that pid started")
    func attachHostRecordsPidIdentity() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))
        let started = Date(timeIntervalSince1970: 1_787_000_000)

        try await h.sessions.attachHost(
            sessionID: session.id,
            hostKind: "tmux",
            hostRef: "asd-proj-1-abc",
            pid: 4242,
            pidStartedAt: started
        )

        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded?.hostKind == "tmux")
        #expect(reloaded?.hostRef == "asd-proj-1-abc")
        #expect(reloaded?.pid == 4242)
        #expect(reloaded?.pidStartedAt == started)
    }

    @Test("a session can be found by the host reference the reconciler sees")
    func lookupByHostRef() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id, hostRef: "asd-x"))

        #expect(try await h.sessions.session(hostRef: "asd-x")?.id == session.id)
        #expect(try await h.sessions.session(hostRef: "asd-unknown") == nil)
    }

    // Feeds the launch dialog's "this task already has sessions elsewhere" line (spec §5).
    @Test("the directories a task's sessions live in can be listed")
    func worktreePathsForTask() async throws {
        let h = try await Harness()
        try await h.sessions.create(Session(taskId: h.task.id, worktreePath: "/dev/wt/PROJ-1"))
        try await h.sessions.create(Session(taskId: h.task.id, worktreePath: nil))

        #expect(try await h.sessions.worktreePaths(forTask: h.task.id) == ["/dev/wt/PROJ-1"])
    }

    // MARK: - Task deletion

    // Spec §4: sessions are the valuable history. Deleting a task must orphan them, not destroy
    // them.
    @Test("deleting a task leaves its sessions behind, unattached")
    func deletingTaskOrphansSessions() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))

        try await h.tasks.delete(id: h.task.id)

        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded != nil)
        #expect(reloaded?.taskId == nil)
    }

    @Test("deleting a session takes its history with it")
    func deletingSessionRemovesEvents() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))

        try await h.sessions.delete(id: session.id)

        #expect(try await h.sessions.events(forSession: session.id).isEmpty)
    }

    // MARK: - Events

    @Test("events come back in the order they happened")
    func eventsAreOrdered() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))

        for name in ["SessionStart", "UserPromptSubmit", "Stop"] {
            try await h.sessions.appendEvent(
                SessionEvent(sessionId: session.id, kind: .hook, name: name)
            )
        }

        #expect(try await h.sessions.events(forSession: session.id).map(\.name)
            == ["created", "SessionStart", "UserPromptSubmit", "Stop"])
    }

    @Test("an event keeps its payload verbatim")
    func eventPayloadRoundTrips() async throws {
        let h = try await Harness()
        let session = try await h.sessions.create(Session(taskId: h.task.id))
        let payload = #"{"notification_type":"permission_prompt"}"#

        try await h.sessions.appendEvent(
            SessionEvent(sessionId: session.id, kind: .hook, name: "Notification", payload: payload)
        )

        let stored = try await h.sessions.events(forSession: session.id).last
        #expect(stored?.payload == payload)
        #expect(stored?.kind == .hook)
    }

    // MARK: - Observation

    @Test("a task's sessions reach observers without a reload")
    func observationEmits() async throws {
        let h = try await Harness()
        var iterator = h.sessions.observeSessions(forTask: h.task.id).makeAsyncIterator()

        #expect(try await iterator.next()?.isEmpty == true)

        try await h.sessions.create(Session(taskId: h.task.id, title: "first"))

        #expect(try await iterator.next()?.map(\.title) == ["first"])
    }

    @Test("a session round-trips through the database with every field intact")
    func roundTrip() async throws {
        let h = try await Harness()
        let session = Session(
            taskId: h.task.id,
            worktreePath: "/dev/wt/PROJ-1",
            branch: "feature/PROJ-1",
            title: "Fix the thing",
            state: .waitingInput,
            hostKind: "tmux",
            hostRef: "asd-proj-1-abc",
            pid: 4242,
            pidStartedAt: Date(timeIntervalSince1970: 1_787_000_000),
            transcriptPath: "/tmp/t.jsonl",
            transcriptOffset: 1024,
            costUsd: 0.42,
            inputTokens: 100,
            outputTokens: 200,
            cacheCreationTokens: 300,
            cacheReadTokens: 400,
            lastMessage: "Done.",
            origin: .tracker
        )

        try await h.sessions.create(session)

        #expect(try await h.sessions.session(id: session.id) == session)
    }
}
