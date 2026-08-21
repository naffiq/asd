import ASDAgent
import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// Outside the main-actor suite, so the router's `@Sendable` clock can read it.
private let hookNow = Date(timeIntervalSince1970: 1_787_000_000)

@MainActor
@Suite("HookRouter")
struct HookRouterTests {

    private struct Harness {
        let sessions: SessionStore
        let tasks: TaskStore
        let router: HookRouter

        @MainActor
        init() async throws {
            let database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            tasks = TaskStore(database: database)
            router = HookRouter(sessions: sessions, now: { hookNow })
        }

        @MainActor
        @discardableResult
        func session(
            id: String = "abc-123",
            state: SessionState = .starting,
            taskID: String? = nil,
            worktreePath: String? = "/dev/worktrees/PROJ-1"
        ) async throws -> Session {
            try await sessions.create(
                Session(id: id, taskId: taskID, worktreePath: worktreePath, state: state)
            )
        }
    }

    private func event(
        _ name: String,
        sessionID: String = "abc-123",
        notificationType: String? = nil,
        cwd: String? = nil,
        transcriptPath: String? = nil,
        lastMessage: String? = nil
    ) -> HookEvent {
        HookEvent(
            sessionID: sessionID,
            name: name,
            transcriptPath: transcriptPath,
            cwd: cwd,
            notificationType: notificationType,
            lastAssistantMessage: lastMessage,
            raw: #"{"session_id":"\#(sessionID)","hook_event_name":"\#(name)"}"#
        )
    }

    // MARK: - State

    // Invariant §2.2: this is where state comes from. Until the hook arrives, the app only knows
    // that the host started something.
    @Test("SessionStart means the agent is running")
    func sessionStartRuns() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .starting)

        await h.router.handle(event("SessionStart"))

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // Spec §7: the state the whole menu-bar idea rests on.
    @Test(
        "a notification that needs a person makes the session wait",
        arguments: ["permission_prompt", "agent_needs_input", "idle_prompt"]
    )
    func waitingNotifications(type: String) async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)

        await h.router.handle(event("Notification", notificationType: type))

        #expect(try await h.sessions.session(id: session.id)?.state == .waitingInput)
    }

    // The spec treats every Notification as waiting; the CLI sends several kinds, and marking a
    // finished session as "waiting for you" would be a standing false alarm.
    @Test(
        "a notification that needs nobody leaves the state alone",
        arguments: ["agent_completed", "auth_success", "elicitation_complete"]
    )
    func nonWaitingNotifications(type: String) async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)

        await h.router.handle(event("Notification", notificationType: type))

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // Answering the prompt is what clears the wait.
    @Test("the user answering brings the session back to running")
    func promptSubmitClearsWaiting() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)
        await h.router.handle(event("Notification", notificationType: "permission_prompt"))

        await h.router.handle(event("UserPromptSubmit"))

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    @Test("a tool call is also evidence the agent is no longer waiting")
    func toolUseClearsWaiting() async throws {
        let h = try await Harness()
        try await h.session(state: .running)
        await h.router.handle(event("Notification", notificationType: "agent_needs_input"))

        await h.router.handle(event("PostToolUse"))

        #expect(try await h.sessions.session(id: "abc-123")?.state == .running)
    }

    @Test("SessionEnd ends the session")
    func sessionEndEnds() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)

        await h.router.handle(event("SessionEnd"))

        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded?.state == .ended)
        #expect(reloaded?.endedAt != nil)
    }

    // Resuming sends SessionStart again, and a session that came back has to look alive.
    @Test("a resumed session starts running again")
    func resumeRevivesSession() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .resumable)

        await h.router.handle(event("SessionStart"))

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    @Test("an event the app does not understand changes no state")
    func unknownEventChangesNothing() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)

        await h.router.handle(event("SomethingNew"))

        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // MARK: - The log

    // Spec §4: the event log is the only history there is.
    @Test("every delivery is recorded, understood or not")
    func everyEventIsLogged() async throws {
        let h = try await Harness()
        let session = try await h.session()

        for name in ["SessionStart", "UserPromptSubmit", "SomethingNew", "Stop"] {
            await h.router.handle(event(name))
        }

        let names = try await h.sessions.events(forSession: session.id).map(\.name)
        #expect(names.contains("SessionStart"))
        #expect(names.contains("SomethingNew"))
        #expect(names.contains("Stop"))
    }

    @Test("the whole payload is kept with the event")
    func payloadIsKept() async throws {
        let h = try await Harness()
        try await h.session()

        await h.router.handle(event("Stop"))

        let stored = try await h.sessions.events(forSession: "abc-123")
            .first { $0.name == "Stop" }
        #expect(stored?.payload?.contains("hook_event_name") == true)
        #expect(stored?.kind == .hook)
    }

    @Test("a notification records which kind it was")
    func notificationReasonIsRecorded() async throws {
        let h = try await Harness()
        try await h.session(state: .running)

        await h.router.handle(event("Notification", notificationType: "permission_prompt"))

        let names = try await h.sessions.events(forSession: "abc-123").map(\.name)
        #expect(names.contains("Notification: permission_prompt"))
    }

    // MARK: - Details

    // Spec §10: a card shows the last message without anyone attaching. It arrives with the
    // event, so nothing has to read the transcript for it.
    @Test("the last thing the agent said is kept from SessionEnd")
    func keepsLastMessage() async throws {
        let h = try await Harness()
        let session = try await h.session(state: .running)

        await h.router.handle(event("SessionEnd", lastMessage: "Done — the tests pass."))

        #expect(try await h.sessions.session(id: session.id)?.lastMessage == "Done — the tests pass.")
    }

    // The starting point for cost parsing in M6, and it only ever arrives in a hook.
    @Test("the transcript path is recorded from the first event that carries it")
    func recordsTranscriptPath() async throws {
        let h = try await Harness()
        let session = try await h.session()

        await h.router.handle(event("SessionStart", transcriptPath: "/tmp/abc-123.jsonl"))

        #expect(try await h.sessions.session(id: session.id)?.transcriptPath == "/tmp/abc-123.jsonl")
    }

    @Test("activity is stamped on every event")
    func stampsActivity() async throws {
        let h = try await Harness()
        let session = try await h.session()

        await h.router.handle(event("PostToolUse"))

        #expect(try await h.sessions.session(id: session.id)?.lastActivityAt == hookNow)
    }

    // MARK: - Adoption (spec §6)

    // Hooks are global: they fire for every `claude` the user runs anywhere on the machine.
    @Test("a session the app never started is adopted")
    func adoptsUnknownSession() async throws {
        let h = try await Harness()

        await h.router.handle(event("SessionStart", sessionID: "stranger", cwd: "/dev/elsewhere"))

        let adopted = try #require(try await h.sessions.session(id: "stranger"))
        #expect(adopted.origin == .adopted)
        #expect(adopted.state == .running)
        #expect(adopted.worktreePath == "/dev/elsewhere")
    }

    // Spec §6: a directory the app already works in is the one signal worth trusting.
    @Test("a session started in a directory the app knows joins that task")
    func adoptsIntoMatchingTask() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Fix it", onBoard: nil)
        try await h.session(id: "ours", state: .running, taskID: task.id,
                            worktreePath: "/dev/worktrees/PROJ-1")

        await h.router.handle(
            event("SessionStart", sessionID: "stranger", cwd: "/dev/worktrees/PROJ-1")
        )

        let adopted = try #require(try await h.sessions.session(id: "stranger"))
        #expect(adopted.taskId == task.id)
        #expect(adopted.origin == .adopted)
    }

    // Spec §6: never guess the task from the conversation. A wrong guess attaches someone's work
    // to the wrong task, and nothing in a transcript is worth trusting for it.
    @Test("a session in an unknown directory stays unattached")
    func unknownDirectoryStaysUnattached() async throws {
        let h = try await Harness()
        let task = try await h.tasks.create(title: "Fix it", onBoard: nil)
        try await h.session(id: "ours", taskID: task.id, worktreePath: "/dev/worktrees/PROJ-1")

        await h.router.handle(
            event("SessionStart", sessionID: "stranger", cwd: "/somewhere/else")
        )

        #expect(try await h.sessions.session(id: "stranger")?.taskId == nil)
    }

    @Test("an event with no directory still adopts, just unattached")
    func adoptsWithoutDirectory() async throws {
        let h = try await Harness()

        await h.router.handle(event("Stop", sessionID: "stranger"))

        let adopted = try #require(try await h.sessions.session(id: "stranger"))
        #expect(adopted.taskId == nil)
    }

    @Test("adopting is recorded, so the history says where the session came from")
    func adoptionIsLogged() async throws {
        let h = try await Harness()

        await h.router.handle(event("SessionStart", sessionID: "stranger", cwd: "/dev/elsewhere"))

        let names = try await h.sessions.events(forSession: "stranger").map(\.name)
        #expect(names.contains { $0.hasPrefix("adopted") })
    }

    @Test("a session is adopted once, not on every event")
    func adoptsOnce() async throws {
        let h = try await Harness()

        await h.router.handle(event("SessionStart", sessionID: "stranger"))
        await h.router.handle(event("PostToolUse", sessionID: "stranger"))
        await h.router.handle(event("Stop", sessionID: "stranger"))

        let adoptions = try await h.sessions.events(forSession: "stranger")
            .filter { $0.name.hasPrefix("adopted") }
        #expect(adoptions.count == 1)
    }

    // A hook that cannot be stored must not take anything down: the agent has already been
    // answered, and the next event brings the state up to date.
    @Test("a delivery for a session that vanished mid-flight is survivable")
    func survivesVanishedSession() async throws {
        let h = try await Harness()

        await h.router.handle(event("Stop", sessionID: "ghost"))

        #expect(try await h.sessions.session(id: "ghost") != nil, "adopted instead")
    }
}
