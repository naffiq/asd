import ASDCore
import ASDData
import ASDHost
import Foundation

/// Stops sessions.
///
/// Spec §7: stopping a session is not deleting it. The process goes; the conversation stays on
/// disk and the session becomes `resumable`. Every message the UI shows about this has to say so,
/// because otherwise "Stop" reads as final and people avoid it.
@MainActor
public final class SessionTerminator {
    private let sessions: SessionStore
    private let host: any SessionHost
    private let ladder: KillLadder

    public init(
        sessions: SessionStore,
        host: any SessionHost,
        ladder: KillLadder = KillLadder()
    ) {
        self.sessions = sessions
        self.host = host
        self.ladder = ladder
    }

    /// Ends the agent's process and leaves the session resumable.
    @discardableResult
    public func stop(_ session: Session) async -> KillLadder.Outcome {
        let outcome = await signalAgent(session)
        await cleanUpHostSession(session)

        try? await sessions.setState(
            .resumable,
            for: session.id,
            reason: Self.reason(for: outcome),
            payload: outcome.sent.isEmpty ? nil : outcome.sent.map(\.description).joined(separator: ",")
        )
        return outcome
    }

    /// Ends the session for good: the process stops and the session is closed rather than kept
    /// for resuming. Only ever from an explicit "I am done with this" action.
    public func end(_ session: Session) async {
        _ = await signalAgent(session)
        await cleanUpHostSession(session)
        try? await sessions.setState(.ended, for: session.id, reason: "ended by the user")
    }

    // MARK: - Internals

    /// Walks the kill ladder against the agent's own process.
    ///
    /// Liveness is asked of the host, not of the pid: a pid gets reused, and a reused one would
    /// report a dead session as alive (spec §13.3). The host knowing whether its session still
    /// exists is the honest answer.
    private func signalAgent(_ session: Session) async -> KillLadder.Outcome {
        guard let pid = session.pid.map(Int32.init), let reference = session.hostRef else {
            return KillLadder.Outcome(sent: [], stopped: true)
        }
        let host = host
        return await ladder.stop(pid: pid) {
            ((try? await host.session(reference: reference)) ?? nil) != nil
        }
    }

    /// tmux keeps an empty session around when its command exits; killing it stops the list from
    /// filling up with shells that host nothing.
    private func cleanUpHostSession(_ session: Session) async {
        guard let reference = session.hostRef else { return }
        try? await host.kill(reference: reference)
    }

    private static func reason(for outcome: KillLadder.Outcome) -> String {
        if outcome.sent.isEmpty { return "process was already gone" }
        return outcome.wasGraceful ? "stopped by the user" : "force-killed by the user"
    }
}

extension ProcessSignal: CustomStringConvertible {
    public var description: String {
        switch self {
        case .interrupt: "SIGINT"
        case .terminate: "SIGTERM"
        case .kill: "SIGKILL"
        }
    }
}
