import ASDCore
import ASDData
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// The inspector grew a control for stopping the agent it is showing, so the guarantee that
/// makes that control safe to press is asserted where it is offered — not only where it is
/// implemented.
@MainActor
@Suite("Stopping an agent from the task inspector")
struct TaskInspectorStopTests {

    /// Reports nothing alive, so the kill ladder finishes on its first rung.
    private final class SilentHost: SessionHost, @unchecked Sendable {
        let kind = "tmux"
        func isAvailable() async -> Bool { true }
        func spawn(_ request: SpawnRequest) async throws -> HostSession {
            HostSession(reference: request.reference)
        }
        func list() async throws -> [HostSession] { [] }
        func session(reference: String) async throws -> HostSession? { nil }
        func attachCommand(reference: String) -> ProcessInvocation {
            ProcessInvocation(executablePath: "/usr/bin/true")
        }
        func kill(reference: String) async throws {}
        func capture(reference: String, lines: Int) async throws -> String { "" }
    }

    private struct Harness {
        let database: AppDatabase
        let sessions: SessionStore
        let model: TaskDetailModel
        let session: Session

        @MainActor
        init(withTerminator: Bool) async throws {
            database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            let tasks = TaskStore(database: database)
            let task = try await tasks.create(title: "Migrate notes", status: "doing", onBoard: nil)
            session = try await sessions.create(
                Session(taskId: task.id, state: .running, hostRef: "asd-1")
            )
            model = TaskDetailModel(
                task: task,
                tasks: tasks,
                boards: BoardStore(database: database),
                workspaces: WorkspaceStore(database: database),
                settings: AppSettingsStore(database: database),
                sessions: sessions,
                terminator: withTerminator
                    ? SessionTerminator(sessions: sessions, host: SilentHost())
                    : nil
            )
        }
    }

    // The whole reason the inspector may offer this button: stopping is reversible. A session
    // that came back `ended` would be a conversation the user cannot get back to, from a control
    // whose label promises otherwise.
    @Test("stopping leaves the session resumable, never ended")
    func stoppingKeepsItResumable() async throws {
        let h = try await Harness(withTerminator: true)

        await h.model.stopAgent(h.session)

        let stored = try await h.sessions.session(id: h.session.id)
        #expect(stored?.state == .resumable)
    }

    // Absent, not disabled: a greyed-out Stop on a running agent reads as the app having lost
    // control of it.
    @Test("a model with no terminator does not offer to stop")
    func withoutTerminator() async throws {
        let h = try await Harness(withTerminator: false)

        #expect(h.model.canStopAgent == false)

        await h.model.stopAgent(h.session)

        let stored = try await h.sessions.session(id: h.session.id)
        #expect(stored?.state == .running)
    }
}
