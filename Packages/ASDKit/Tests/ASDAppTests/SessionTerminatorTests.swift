import ASDCore
import ASDData
import ASDHost
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// A host whose live list the test controls, recording what it was asked to kill.
private final class RecordingHost: SessionHost, @unchecked Sendable {
    let kind = "tmux"
    private let lock = NSLock()
    private var _live: Set<String>
    private var _killed: [String] = []

    init(live: Set<String> = []) {
        _live = live
    }

    var killed: [String] {
        lock.lock(); defer { lock.unlock() }
        return _killed
    }

    func remove(_ reference: String) {
        lock.lock(); _live.remove(reference); lock.unlock()
    }

    func isAvailable() async -> Bool { true }

    func spawn(_ request: SpawnRequest) async throws -> HostSession {
        insert(request.reference)
        return HostSession(reference: request.reference)
    }

    func list() async throws -> [HostSession] {
        snapshot().map { HostSession(reference: $0) }
    }

    func session(reference: String) async throws -> HostSession? {
        snapshot().contains(reference) ? HostSession(reference: reference) : nil
    }

    func attachCommand(reference: String) -> ProcessInvocation {
        ProcessInvocation(executablePath: "/opt/homebrew/bin/tmux", arguments: [reference])
    }

    func kill(reference: String) async throws {
        recordKill(reference)
    }

    func capture(reference: String, lines: Int) async throws -> String { "" }

    // `NSLock.lock()` is unavailable from an async context, so every protocol method above hands
    // off to one of these synchronous helpers.
    private func snapshot() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return _live
    }

    private func insert(_ reference: String) {
        lock.lock(); _live.insert(reference); lock.unlock()
    }

    private func recordKill(_ reference: String) {
        lock.lock(); _killed.append(reference); _live.remove(reference); lock.unlock()
    }
}

/// Sends signals and takes the host session away when the process would have died.
private final class HostAwareSignals: SignalSending, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [ProcessSignal] = []
    private let host: RecordingHost
    private let reference: String
    private let diesOn: ProcessSignal?

    init(host: RecordingHost, reference: String, diesOn: ProcessSignal?) {
        self.host = host
        self.reference = reference
        self.diesOn = diesOn
    }

    var sent: [ProcessSignal] {
        lock.lock(); defer { lock.unlock() }
        return _sent
    }

    @discardableResult
    func send(_ signal: ProcessSignal, to pid: Int32) -> Bool {
        lock.lock(); _sent.append(signal); lock.unlock()
        if signal == diesOn || signal == .kill {
            host.remove(reference)
        }
        return true
    }

    func isRunning(pid: Int32) -> Bool { true }
}

@MainActor
@Suite("SessionTerminator")
struct SessionTerminatorTests {

    private struct Harness {
        let sessions: SessionStore
        let host: RecordingHost
        let signals: HostAwareSignals
        let terminator: SessionTerminator
        let session: Session

        @MainActor
        init(
            diesOn: ProcessSignal? = .interrupt,
            hostRef: String? = "asd-x",
            pid: Int? = 4242
        ) async throws {
            sessions = SessionStore(database: try AppDatabase.inMemory())
            host = RecordingHost(live: hostRef.map { [$0] } ?? [])
            signals = HostAwareSignals(
                host: host,
                reference: hostRef ?? "",
                diesOn: diesOn
            )
            terminator = SessionTerminator(
                sessions: sessions,
                host: host,
                ladder: KillLadder(
                    signals: signals,
                    sleeper: FakeSleeper(),
                    pollInterval: .milliseconds(100)
                )
            )
            session = try await sessions.create(
                Session(state: .running, hostRef: hostRef, pid: pid)
            )
        }
    }

    // MARK: - Stopping

    // Spec §7, the point the UI has to make: stopping leaves the conversation intact.
    @Test("stopping leaves the session resumable, not ended")
    func stopLeavesResumable() async throws {
        let h = try await Harness()

        await h.terminator.stop(h.session)

        let reloaded = try await h.sessions.session(id: h.session.id)
        #expect(reloaded?.state == .resumable)
        #expect(reloaded?.endedAt == nil)
        #expect(reloaded?.state.isResumable == true)
    }

    @Test("an agent that takes the hint is never sent anything harsher")
    func politeStop() async throws {
        let h = try await Harness(diesOn: .interrupt)

        let outcome = await h.terminator.stop(h.session)

        #expect(outcome.sent == [.interrupt])
        #expect(h.signals.sent == [.interrupt])
    }

    @Test("an agent that ignores everything is escalated all the way")
    func forcefulStop() async throws {
        let h = try await Harness(diesOn: nil)

        let outcome = await h.terminator.stop(h.session)

        #expect(outcome.sent == [.interrupt, .terminate, .kill])
        #expect(!outcome.wasGraceful)
    }

    @Test("what it took to stop is written to the session's history")
    func historyRecordsHowItStopped() async throws {
        let h = try await Harness(diesOn: nil)

        await h.terminator.stop(h.session)

        let event = try await h.sessions.events(forSession: h.session.id).last
        #expect(event?.name == "force-killed by the user")
        #expect(event?.payload == "SIGINT,SIGTERM,SIGKILL")
    }

    @Test("a graceful stop says so")
    func gracefulStopIsRecorded() async throws {
        let h = try await Harness(diesOn: .interrupt)

        await h.terminator.stop(h.session)

        #expect(try await h.sessions.events(forSession: h.session.id).last?.name
            == "stopped by the user")
    }

    // tmux keeps an empty session around after its command exits; leaving them would fill the
    // list with shells that host nothing.
    @Test("the host session is cleaned up afterwards")
    func hostSessionIsCleanedUp() async throws {
        let h = try await Harness()

        await h.terminator.stop(h.session)

        #expect(h.host.killed == ["asd-x"])
    }

    // MARK: - Nothing to stop

    @Test("a session with no process is simply marked resumable, with no signals sent")
    func nothingToSignal() async throws {
        let h = try await Harness(hostRef: nil, pid: nil)

        let outcome = await h.terminator.stop(h.session)

        #expect(outcome.sent.isEmpty)
        #expect(h.signals.sent.isEmpty)
        #expect(try await h.sessions.session(id: h.session.id)?.state == .resumable)
        #expect(try await h.sessions.events(forSession: h.session.id).last?.name
            == "process was already gone")
    }

    @Test("a session whose host session already went is not signalled")
    func hostSessionAlreadyGone() async throws {
        let h = try await Harness()
        h.host.remove("asd-x")

        let outcome = await h.terminator.stop(h.session)

        #expect(outcome.sent.isEmpty)
        #expect(try await h.sessions.session(id: h.session.id)?.state == .resumable)
    }

    // MARK: - Ending

    // The deliberate "I am done with this" action, as opposed to stopping the process.
    @Test("ending closes the session for good")
    func endClosesTheSession() async throws {
        let h = try await Harness()

        await h.terminator.end(h.session)

        let reloaded = try await h.sessions.session(id: h.session.id)
        #expect(reloaded?.state == .ended)
        #expect(reloaded?.endedAt != nil)
        #expect(try await h.sessions.events(forSession: h.session.id).last?.name
            == "ended by the user")
    }

    @Test("ending also stops the process and cleans up the host session")
    func endStopsTheProcess() async throws {
        let h = try await Harness()

        await h.terminator.end(h.session)

        #expect(h.signals.sent == [.interrupt])
        #expect(h.host.killed == ["asd-x"])
    }
}
