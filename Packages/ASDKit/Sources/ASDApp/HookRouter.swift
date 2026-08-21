import ASDAgent
import ASDCore
import ASDData
import Foundation

/// Turns hook deliveries into session state.
///
/// Invariant §2.2: this is where session state comes from. Nothing reads the terminal screen —
/// the agent tells us what it is doing, and the log of what it told us is the only history there
/// is (spec §4).
@MainActor
public final class HookRouter {
    private let sessions: SessionStore
    private let now: @Sendable () -> Date

    public init(sessions: SessionStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.sessions = sessions
        self.now = now
    }

    public func handle(_ event: HookEvent) async {
        do {
            let session = try await session(for: event)
            try await record(event, on: session)
            try await applyState(of: event, to: session)
        } catch {
            // A hook that cannot be stored is not worth failing anything over: the agent has
            // already been answered, and the next event will bring the state up to date.
        }
    }

    // MARK: - Finding the session

    /// The session this event belongs to, adopting one if the app has never seen it.
    ///
    /// The agent's session id is the app's own, because that is what was passed at launch. A
    /// session the app did not start therefore has an id it does not know — which is exactly the
    /// case spec §6 calls adoption.
    private func session(for event: HookEvent) async throws -> Session {
        if let existing = try await sessions.session(id: event.sessionID) {
            return existing
        }
        return try await adopt(event)
    }

    /// Records a session started outside the app (spec §6).
    ///
    /// Bound to a task only when its directory is one the app already knows. The task is never
    /// guessed at from the conversation — a wrong guess would attach someone's work to the wrong
    /// task, and there is no signal in a transcript worth trusting for that.
    private func adopt(_ event: HookEvent) async throws -> Session {
        let sibling = try await matchingSession(cwd: event.cwd)

        let session = Session(
            id: event.sessionID,
            taskId: sibling?.taskId,
            workspaceId: sibling?.workspaceId,
            worktreePath: event.cwd,
            branch: sibling?.branch,
            state: .running,
            transcriptPath: event.transcriptPath,
            origin: .adopted,
            lastActivityAt: now(),
            startedAt: now()
        )
        try await sessions.create(session)
        try await sessions.appendEvent(
            SessionEvent(
                sessionId: session.id,
                kind: .lifecycle,
                name: sibling?.taskId == nil
                    ? "adopted, not attached to a task"
                    : "adopted into the task working in this directory",
                payload: event.cwd
            )
        )
        return session
    }

    /// A session of ours already working in that directory, whose task this one shares.
    private func matchingSession(cwd: String?) async throws -> Session? {
        guard let cwd else { return nil }
        return try await sessions.all().first {
            $0.worktreePath == cwd && $0.taskId != nil && $0.origin == .tracker
        }
    }

    // MARK: - Recording

    /// Every delivery goes in the log, known event or not.
    ///
    /// An event the app does not understand is still evidence of what happened, and a CLI that
    /// grows a new one must not make the history incomplete.
    private func record(_ event: HookEvent, on session: Session) async throws {
        try await sessions.appendEvent(
            SessionEvent(
                sessionId: session.id,
                kind: .hook,
                name: event.name,
                payload: event.raw,
                createdAt: now()
            )
        )
        try await updateDetails(from: event, on: session)
    }

    /// Keeps the details a card shows in step, without touching the state.
    private func updateDetails(from event: HookEvent, on session: Session) async throws {
        var updated = session
        updated.lastActivityAt = now()

        if let transcript = event.transcriptPath, !transcript.isEmpty {
            updated.transcriptPath = transcript
        }
        // Spec §10: the last message is shown on the card without anyone attaching. It arrives
        // with SessionEnd, so nothing has to read the transcript for it.
        if let message = event.lastAssistantMessage, !message.isEmpty {
            updated.lastMessage = message
        }
        if session.worktreePath == nil, let cwd = event.cwd {
            updated.worktreePath = cwd
        }

        guard updated != session else { return }
        try await sessions.update(updated)
    }

    // MARK: - State

    private func applyState(of event: HookEvent, to session: Session) async throws {
        guard let state = Self.state(for: event) else { return }
        try await sessions.setState(state, for: session.id, reason: Self.reason(for: event))
    }

    /// What an event means for the session's state, or nil when it means nothing.
    static func state(for event: HookEvent) -> SessionState? {
        // Checked before the event name: only some notifications mean a person is needed, and
        // treating the rest as waiting would light up the UI for a session that has finished.
        if event.event == .notification {
            return event.meansWaitingForUser ? .waitingInput : nil
        }

        switch event.event {
        case .sessionStart:
            return .running
        case .sessionEnd:
            return .ended
        // The agent is doing something, which also means it is no longer waiting for anyone.
        case .userPromptSubmit, .postToolUse, .stop:
            return .running
        case .notification, nil:
            return nil
        }
    }

    static func reason(for event: HookEvent) -> String {
        guard let type = event.notificationType, event.event == .notification else {
            return event.name
        }
        return "\(event.name): \(type)"
    }
}
