import ASDCore
import ASDData
import Foundation

/// How many of a task's sessions sit in one state — one chip on a board card (spec §10).
///
/// The board is read at a glance, so the card carries counts rather than a list: three resumable
/// sessions is one chip saying "3", not three rows nobody has room for.
public struct SessionTally: Sendable, Equatable, Identifiable, Hashable {
    public let state: SessionState
    public let count: Int

    public var id: SessionState { state }

    public init(state: SessionState, count: Int) {
        self.state = state
        self.count = count
    }
}

extension SessionTally {
    /// Most urgent first, history last — the same order everything else in the app sorts by,
    /// so a card's chips, the All Sessions list and the board's footer agree about what matters.
    static var order: [SessionState] { SessionState.byUrgency }

    /// Chips for one task's sessions. States nothing is in are left out rather than shown as
    /// zero — a row of empty counters says nothing and costs the whole width of the card.
    public static func tallies(for sessions: [Session]) -> [SessionTally] {
        var counts: [SessionState: Int] = [:]
        for session in sessions {
            counts[session.state, default: 0] += 1
        }
        return order.compactMap { state in
            counts[state].map { SessionTally(state: state, count: $0) }
        }
    }

    /// Chips for every task at once, keyed by task, so a board looks its cards up rather than
    /// filtering the whole list once per card.
    ///
    /// Spec §6: a session with no task — started in the user's own terminal, or orphaned by a
    /// deleted task — belongs on no card and is dropped here rather than landing on some other.
    public static func talliesByTask(_ sessions: [Session]) -> [String: [SessionTally]] {
        Dictionary(grouping: sessions.filter { $0.taskId != nil }, by: { $0.taskId! })
            .mapValues(tallies(for:))
    }
}
