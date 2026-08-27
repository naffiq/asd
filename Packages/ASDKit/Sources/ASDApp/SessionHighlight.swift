import ASDCore
import ASDData
import Foundation

/// The one session a board card speaks for.
///
/// A card has chips for *how many* sessions are in each state (`SessionTally`) and exactly one
/// line for *what is happening*. This is that line's source: the session whose state is most
/// urgent, so a task with a finished session and a stalled one reads as needing somebody rather
/// than as done.
///
/// Everything here already exists on the session record. Nothing is derived from the terminal
/// screen — invariant §2.2 — and nothing is invented: a card with no branch shows no branch.
public struct SessionHighlight: Sendable, Equatable, Identifiable {
    public let id: String
    public let state: SessionState
    public let branch: String?
    /// Spec §10: the last thing the agent said, carried by the `SessionEnd` and `Notification`
    /// hooks, so a card can quote the question it is stuck on without a terminal being attached.
    public let lastMessage: String?
    /// How long the card's clock has been running: the last thing that happened, or the launch
    /// if nothing has yet.
    public let since: Date

    public init(
        id: String,
        state: SessionState,
        branch: String?,
        lastMessage: String?,
        since: Date
    ) {
        self.id = id
        self.state = state
        self.branch = branch
        self.lastMessage = lastMessage
        self.since = since
    }

    public init(_ session: Session) {
        self.init(
            id: session.id,
            state: session.state,
            branch: session.branch,
            lastMessage: session.lastMessage,
            since: session.lastActivityAt ?? session.startedAt
        )
    }
}

extension SessionHighlight {
    /// One highlight per task, keyed so a card is a lookup rather than a filter over every
    /// session on the machine.
    ///
    /// Spec §6: a session with no task — started in the user's own terminal, or orphaned by a
    /// deleted task — belongs on no card, and is dropped here rather than landing on some other.
    public static func byTask(_ sessions: [Session]) -> [String: SessionHighlight] {
        var best: [String: Session] = [:]
        for session in sessions {
            guard let taskID = session.taskId else { continue }
            guard let incumbent = best[taskID] else {
                best[taskID] = session
                continue
            }
            if outranks(session, incumbent) { best[taskID] = session }
        }
        return best.mapValues(SessionHighlight.init)
    }

    /// Urgency decides; the clock only breaks ties. Two running agents on one task are equally
    /// urgent, and the one that moved a second ago is the one worth naming.
    private static func outranks(_ candidate: Session, _ incumbent: Session) -> Bool {
        if candidate.state.urgency != incumbent.state.urgency {
            return candidate.state.urgency < incumbent.state.urgency
        }
        let candidateAt = candidate.lastActivityAt ?? candidate.startedAt
        let incumbentAt = incumbent.lastActivityAt ?? incumbent.startedAt
        return candidateAt > incumbentAt
    }
}
