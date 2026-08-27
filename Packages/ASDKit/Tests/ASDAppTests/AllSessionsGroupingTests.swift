import ASDCore
import ASDData
import ASDAgent
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// All Sessions is sorted by who needs you, not by when a session started. These are the two
/// things that makes true: the grouping, and the figure at the top of it.
@MainActor
@Suite("All Sessions, grouped by who needs you")
struct AllSessionsGroupingTests {

    private final class QuietHost: SessionHost, @unchecked Sendable {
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
        let sessions: SessionStore
        let model: AllSessionsModel

        @MainActor
        init() async throws {
            let database = try AppDatabase.inMemory()
            sessions = SessionStore(database: database)
            let tasks = TaskStore(database: database)
            let boards = BoardStore(database: database)
            let workspaces = WorkspaceStore(database: database)
            let settings = AppSettingsStore(database: database)
            let host = QuietHost()
            model = AllSessionsModel(
                sessions: sessions,
                tasks: tasks,
                terminator: SessionTerminator(sessions: sessions, host: host),
                // Never exercised here — these tests only read. It is a constructor argument,
                // not a collaborator.
                launcher: SessionLauncher(
                    sessions: sessions,
                    boards: boards,
                    tasks: tasks,
                    workspaces: workspaces,
                    settings: settings,
                    host: host,
                    adapter: ClaudeCodeAdapter(
                        locator: ExecutableLocator(searchPaths: [], probe: StubFileSystem()),
                        runner: FakeProcessRunner(),
                        fileSystem: StubFileSystem()
                    )
                )
            )
        }
    }

    // MARK: - Grouping

    @Test("groups run most urgent first")
    func urgencyOrder() async throws {
        let h = try await Harness()
        try await h.sessions.create(Session(state: .ended))
        try await h.sessions.create(Session(state: .running))
        try await h.sessions.create(Session(state: .waitingInput))
        h.model.start()

        #expect(await waitFor { h.model.groups.count == 3 })
        #expect(h.model.groups.map(\.state) == [.waitingInput, .running, .ended])
    }

    @Test("a state nothing is in gets no group")
    func emptyStatesAreOmitted() async throws {
        let h = try await Harness()
        try await h.sessions.create(Session(state: .running))
        h.model.start()

        #expect(await waitFor { h.model.groups.map(\.state) == [.running] })
    }

    // Within a group everything is equally urgent, so the one that moved a moment ago is the one
    // worth reading first.
    @Test("inside a group the most recently active comes first")
    func recentFirstWithinAGroup() async throws {
        let h = try await Harness()
        try await h.sessions.create(
            Session(branch: "old", state: .running, lastActivityAt: Date(timeIntervalSince1970: 100))
        )
        try await h.sessions.create(
            Session(branch: "new", state: .running, lastActivityAt: Date(timeIntervalSince1970: 900))
        )
        h.model.start()

        #expect(await waitFor { h.model.groups.first?.sessions.count == 2 })
        #expect(h.model.groups.first?.sessions.map(\.branch) == ["new", "old"])
    }

    @Test("the filter still applies — grouping does not smuggle rows back in")
    func filterStillApplies() async throws {
        let h = try await Harness()
        try await h.sessions.create(Session(state: .running))
        try await h.sessions.create(Session(state: .ended))
        h.model.start()
        #expect(await waitFor { h.model.groups.count == 2 })

        h.model.filter = .live

        #expect(h.model.groups.map(\.state) == [.running])
    }

    // MARK: - Agent time

    // A session left running overnight must not add eight hours to this morning's figure, or the
    // number stops meaning "how much work happened today".
    @Test("a session that started yesterday counts only today's part")
    func clipsToTheDay() async throws {
        let h = try await Harness()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = Calendar(identifier: .gregorian)
        let startOfDay = calendar.startOfDay(for: now)

        var overnight = Session(state: .running)
        overnight.startedAt = startOfDay.addingTimeInterval(-8 * 3_600)
        try await h.sessions.create(overnight)
        h.model.start()
        #expect(await waitFor { h.model.sessions.count == 1 })

        let expected = now.timeIntervalSince(startOfDay)
        #expect(abs(h.model.agentTime(onDayOf: now, calendar: calendar) - expected) < 1)
    }

    @Test("a finished session counts up to when it finished, not to now")
    func finishedSessionsStopCounting() async throws {
        let h = try await Harness()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = Calendar(identifier: .gregorian)

        var session = Session(state: .ended)
        session.startedAt = now.addingTimeInterval(-3_600)
        session.endedAt = now.addingTimeInterval(-1_800)
        try await h.sessions.create(session)
        h.model.start()
        #expect(await waitFor { h.model.sessions.count == 1 })

        #expect(abs(h.model.agentTime(onDayOf: now, calendar: calendar) - 1_800) < 1)
    }

    // "0h 14m" makes the reader discard a unit before they get to the number.
    @Test("under an hour, the hours are left off")
    func formatsWithoutALeadingZero() async throws {
        let h = try await Harness()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = Calendar(identifier: .gregorian)

        var session = Session(state: .ended)
        session.startedAt = now.addingTimeInterval(-840)
        session.endedAt = now
        try await h.sessions.create(session)
        h.model.start()
        #expect(await waitFor { h.model.sessions.count == 1 })

        #expect(h.model.formattedAgentTime(onDayOf: now, calendar: calendar) == "14m")
    }

    @Test("no sessions, no time")
    func nothingToday() async throws {
        let h = try await Harness()
        h.model.start()

        #expect(await waitFor { h.model.hasLoaded })
        #expect(h.model.formattedAgentTime() == "0m")
    }
}
