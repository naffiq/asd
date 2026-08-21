import ASDCore
import ASDData
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// A host whose live session list the test controls outright.
private final class StubHost: SessionHost, @unchecked Sendable {
    let kind = "tmux"
    private let lock = NSLock()
    private var _live: [HostSession] = []
    private var _failure: (any Error)?

    var live: [HostSession] {
        get { lock.lock(); defer { lock.unlock() }; return _live }
        set { lock.lock(); _live = newValue; lock.unlock() }
    }

    var failure: (any Error)? {
        get { lock.lock(); defer { lock.unlock() }; return _failure }
        set { lock.lock(); _failure = newValue; lock.unlock() }
    }

    func isAvailable() async -> Bool { true }

    func spawn(_ request: SpawnRequest) async throws -> HostSession {
        let session = HostSession(reference: request.reference)
        live.append(session)
        return session
    }

    func list() async throws -> [HostSession] {
        if let failure { throw failure }
        return live
    }

    func session(reference: String) async throws -> HostSession? {
        try await list().first { $0.reference == reference }
    }

    func attachCommand(reference: String) -> ProcessInvocation {
        ProcessInvocation(executablePath: "/opt/homebrew/bin/tmux", arguments: ["attach", reference])
    }

    func kill(reference: String) async throws {
        live.removeAll { $0.reference == reference }
    }

    func capture(reference: String, lines: Int) async throws -> String { "" }
}

@MainActor
@Suite("SessionReconciler")
struct SessionReconcilerTests {

    private struct Harness {
        let sessions: SessionStore
        let host = StubHost()
        let reconciler: SessionReconciler
        /// Far enough past every session's start that the grace period never applies by accident.
        static let clockNow = Date(timeIntervalSince1970: 1_787_000_000)

        @MainActor
        init(now: Date = Harness.clockNow, gracePeriod: TimeInterval = 20) async throws {
            sessions = SessionStore(database: try AppDatabase.inMemory())
            reconciler = SessionReconciler(
                sessions: sessions,
                host: host,
                now: { now },
                gracePeriod: gracePeriod
            )
        }

        @MainActor
        @discardableResult
        func session(
            state: SessionState = .running,
            hostRef: String? = "asd-x",
            startedAt: Date = Date(timeIntervalSince1970: 1_786_000_000)
        ) async throws -> Session {
            try await sessions.create(
                Session(state: state, hostRef: hostRef, startedAt: startedAt)
            )
        }
    }

    // The reported symptom: the user pressed Ctrl-C, the tmux session ended, and nothing in the
    // app noticed. Spec §7: it becomes resumable, not ended — the conversation is still on disk.
    @Test("a session whose process is gone becomes resumable")
    func deadSessionBecomesResumable() async throws {
        let h = try await Harness()
        let session = try await h.session()
        h.host.live = []

        let report = await h.reconciler.reconcile()

        #expect(report.markedResumable == [session.id])
        let reloaded = try await h.sessions.session(id: session.id)
        #expect(reloaded?.state == .resumable)
        #expect(reloaded?.endedAt == nil, "resumable is not an ending")
    }

    @Test("the reason is written to the session's history")
    func reasonIsLogged() async throws {
        let h = try await Harness()
        let session = try await h.session()
        h.host.live = []

        await h.reconciler.reconcile()

        #expect(try await h.sessions.events(forSession: session.id).map(\.name)
            == ["created", "host session is gone"])
    }

    @Test("a session that is still running is left alone")
    func liveSessionIsUntouched() async throws {
        let h = try await Harness()
        let session = try await h.session()
        h.host.live = [HostSession(reference: "asd-x")]

        let report = await h.reconciler.reconcile()

        #expect(report.markedResumable.isEmpty)
        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    @Test(
        "every state that expects a live process is checked",
        arguments: [SessionState.starting, .running, .waitingInput]
    )
    func allLiveStatesAreChecked(state: SessionState) async throws {
        let h = try await Harness()
        let session = try await h.session(state: state)
        h.host.live = []

        await h.reconciler.reconcile()

        #expect(try await h.sessions.session(id: session.id)?.state == .resumable)
    }

    // A finished session has no process by definition; "fixing" it would rewrite history.
    @Test(
        "sessions that never expected a process are not touched",
        arguments: [SessionState.resumable, .ended, .failed]
    )
    func finishedStatesAreUntouched(state: SessionState) async throws {
        let h = try await Harness()
        let session = try await h.session(state: state)
        h.host.live = []

        let report = await h.reconciler.reconcile()

        #expect(report.markedResumable.isEmpty)
        #expect(try await h.sessions.session(id: session.id)?.state == state)
    }

    // MARK: - Grace period

    // A launch in flight has a record but no tmux session yet. Reaping it would kill a session
    // the user is in the middle of starting.
    @Test("a session that has only just started is given time to appear")
    func youngSessionIsSpared() async throws {
        let h = try await Harness()
        let session = try await h.session(
            state: .starting,
            hostRef: nil,
            startedAt: Harness.clockNow.addingTimeInterval(-5)
        )
        h.host.live = []

        let report = await h.reconciler.reconcile()

        #expect(report.withinGracePeriod == [session.id])
        #expect(try await h.sessions.session(id: session.id)?.state == .starting)
    }

    @Test("once the grace period has passed, a session that never appeared is reaped")
    func oldStartingSessionIsReaped() async throws {
        let h = try await Harness()
        let session = try await h.session(
            state: .starting,
            hostRef: nil,
            startedAt: Harness.clockNow.addingTimeInterval(-60)
        )
        h.host.live = []

        await h.reconciler.reconcile()

        #expect(try await h.sessions.session(id: session.id)?.state == .resumable)
        #expect(try await h.sessions.events(forSession: session.id).last?.name
            == "no host session was ever recorded")
    }

    // MARK: - Host trouble

    // tmux hiccuping is not evidence that anything died. Declaring every session dead because a
    // single command failed would be far worse than saying nothing.
    @Test("a host that cannot be queried changes nothing")
    func hostFailureChangesNothing() async throws {
        let h = try await Harness()
        let session = try await h.session()
        h.host.failure = SessionHostError.hostUnavailable("tmux is gone")

        let report = await h.reconciler.reconcile()

        #expect(report.markedResumable.isEmpty)
        #expect(try await h.sessions.session(id: session.id)?.state == .running)
    }

    // MARK: - Unknown sessions

    // Spec §7 step 4. Binding one to a task needs the agent's own session id, which only a hook
    // carries, so for now it is reported rather than adopted.
    @Test("a live session the app has no record of is reported")
    func unknownSessionIsReported() async throws {
        let h = try await Harness()
        try await h.session()
        h.host.live = [HostSession(reference: "asd-x"), HostSession(reference: "asd-stranger")]

        let report = await h.reconciler.reconcile()

        #expect(report.unknownHostReferences == ["asd-stranger"])
    }

    @Test("the user's own tmux sessions are not mistaken for ours")
    func foreignSessionsAreIgnored() async throws {
        let h = try await Harness()
        h.host.live = [HostSession(reference: "my-editor"), HostSession(reference: "0")]

        let report = await h.reconciler.reconcile()

        #expect(report.unknownHostReferences.isEmpty)
    }

    // MARK: - Repetition

    @Test("running twice does not log the same change twice")
    func isIdempotent() async throws {
        let h = try await Harness()
        let session = try await h.session()
        h.host.live = []

        await h.reconciler.reconcile()
        let second = await h.reconciler.reconcile()

        #expect(second.markedResumable.isEmpty)
        #expect(try await h.sessions.events(forSession: session.id).count == 2)
    }

    @Test("several dead sessions are all reported in one pass")
    func handlesSeveralAtOnce() async throws {
        let h = try await Harness()
        let first = try await h.session(hostRef: "asd-a")
        let second = try await h.session(hostRef: "asd-b")
        h.host.live = []

        let report = await h.reconciler.reconcile()

        #expect(Set(report.markedResumable) == [first.id, second.id])
    }

    @Test("the outcome is kept, for the banner after a restart")
    func lastReportIsKept() async throws {
        let h = try await Harness()
        try await h.session()
        h.host.live = []

        await h.reconciler.reconcile()

        #expect(h.reconciler.lastReport?.changedAnything == true)
        #expect(h.reconciler.lastRunAt == Harness.clockNow)
    }
}

/// Outside the main-actor suite, so the reconciler's `@Sendable` clock closure can read it.
private let idleTestNow = Date(timeIntervalSince1970: 1_787_000_000)

@MainActor
@Suite("Idle sessions")
struct ReconcilerIdleTests {

    private struct Harness {
        let sessions: SessionStore
        let host = StubHost()
        let stopped = StoppedSessions()
        let reconciler: SessionReconciler

        @MainActor
        init(idleTimeout: TimeInterval? = 8 * 60 * 60) async throws {
            sessions = SessionStore(database: try AppDatabase.inMemory())
            let stopped = stopped
            reconciler = SessionReconciler(
                sessions: sessions,
                host: host,
                now: { idleTestNow },
                idleTimeout: idleTimeout,
                stopIdleSession: { session in stopped.record(session.id) }
            )
        }

        @MainActor
        @discardableResult
        func session(idleFor seconds: TimeInterval, hostRef: String = "asd-x") async throws -> Session {
            host.live.append(HostSession(reference: hostRef))
            return try await sessions.create(
                Session(
                    state: .running,
                    hostRef: hostRef,
                    lastActivityAt: idleTestNow.addingTimeInterval(-seconds),
                    startedAt: idleTestNow.addingTimeInterval(-seconds)
                )
            )
        }
    }

    final class StoppedSessions: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []

        func record(_ id: String) {
            lock.lock(); ids.append(id); lock.unlock()
        }

        var all: [String] {
            lock.lock(); defer { lock.unlock() }
            return ids
        }
    }

    // Spec §7: an agent left running overnight with nothing happening is costing money out of
    // sight. Stopping it leaves it resumable, so nothing is lost.
    @Test("a session idle past the timeout is stopped")
    func idleSessionIsStopped() async throws {
        let h = try await Harness()
        let session = try await h.session(idleFor: 9 * 60 * 60)

        let report = await h.reconciler.reconcile()

        #expect(report.stoppedForIdleness == [session.id])
        #expect(h.stopped.all == [session.id])
        #expect(try await h.sessions.events(forSession: session.id).last?.name
            == "stopped after being idle")
    }

    @Test("a session that has been busy recently is left alone")
    func busySessionIsKept() async throws {
        let h = try await Harness()
        try await h.session(idleFor: 60)

        let report = await h.reconciler.reconcile()

        #expect(report.stoppedForIdleness.isEmpty)
        #expect(h.stopped.all.isEmpty)
    }

    // Marking a live session resumable without stopping its process would strand a tmux session
    // that nothing tracks any more, so the stop goes through the terminator.
    @Test("the stop goes through the terminator, not a bare state change")
    func stopIsDelegated() async throws {
        let h = try await Harness()
        let session = try await h.session(idleFor: 9 * 60 * 60)

        await h.reconciler.reconcile()

        #expect(h.stopped.all == [session.id])
    }

    @Test("with the sweep switched off nothing is stopped")
    func sweepCanBeDisabled() async throws {
        let h = try await Harness(idleTimeout: nil)
        try await h.session(idleFor: 100 * 60 * 60)

        let report = await h.reconciler.reconcile()

        #expect(report.stoppedForIdleness.isEmpty)
    }

    // A session already reaped for having no host has no process left to stop.
    @Test("a session with no host session is not stopped twice")
    func deadSessionIsNotStoppedForIdleness() async throws {
        let h = try await Harness()
        try await h.sessions.create(
            Session(
                state: .running,
                hostRef: "asd-gone",
                startedAt: idleTestNow.addingTimeInterval(-100 * 60 * 60)
            )
        )

        let report = await h.reconciler.reconcile()

        #expect(report.markedResumable.count == 1)
        #expect(report.stoppedForIdleness.isEmpty)
        #expect(h.stopped.all.isEmpty)
    }
}
