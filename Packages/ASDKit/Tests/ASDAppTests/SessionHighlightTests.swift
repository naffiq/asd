import ASDCore
import ASDData
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

@MainActor
@Suite("The one session a board card speaks for")
struct SessionHighlightTests {

    private func session(
        _ state: SessionState,
        task: String? = "T1",
        branch: String? = nil,
        message: String? = nil,
        activity: Date? = nil
    ) -> Session {
        Session(
            taskId: task,
            branch: branch,
            state: state,
            lastMessage: message,
            lastActivityAt: activity
        )
    }

    // A card has room for one status line. Which session gets it is the whole question: a task
    // with a finished session and a stalled one is a task that needs somebody, and showing the
    // finished one would say the opposite.
    @Test("the most urgent session speaks for the card")
    func mostUrgentWins() async throws {
        let highlights = SessionHighlight.byTask([
            session(.ended),
            session(.waitingInput),
            session(.running),
        ])

        #expect(highlights["T1"]?.state == .waitingInput)
    }

    @Test("two sessions in the same state — the one that moved most recently speaks")
    func tiesGoToTheMostRecent() async throws {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)

        let highlights = SessionHighlight.byTask([
            session(.running, branch: "agent/old", activity: older),
            session(.running, branch: "agent/new", activity: newer),
        ])

        #expect(highlights["T1"]?.branch == "agent/new")
    }

    // Spec §10: the `SessionEnd` hook carries the last thing the agent said, which is what lets
    // a card quote the question it is stuck on without anybody attaching a terminal.
    @Test("the highlight carries the branch and the last thing the agent said")
    func carriesContext() async throws {
        let highlights = SessionHighlight.byTask([
            session(
                .waitingInput,
                branch: "agent/asd-138",
                message: "Keep legacy rows or rewrite in place?"
            )
        ])

        #expect(highlights["T1"]?.branch == "agent/asd-138")
        #expect(highlights["T1"]?.lastMessage == "Keep legacy rows or rewrite in place?")
    }

    // Spec §6: a session started in the user's own terminal, or orphaned by a deleted task,
    // belongs on no card — and must not land on some other card by accident.
    @Test("a session with no task belongs to no card")
    func unattachedSessionsAreDropped() async throws {
        let highlights = SessionHighlight.byTask([session(.running, task: nil)])

        #expect(highlights.isEmpty)
    }

    @Test("a task nothing has run on has no highlight")
    func noSessions() async throws {
        #expect(SessionHighlight.byTask([]).isEmpty)
    }

    // The clock a card shows is "how long has this been like this", so a session that has done
    // something since it started is timed from that, not from its launch.
    @Test("the card's clock runs from the last activity, falling back to the start")
    func timestampPrefersActivity() async throws {
        let started = Date(timeIntervalSince1970: 1_000)
        let acted = Date(timeIntervalSince1970: 5_000)

        var withActivity = session(.running, activity: acted)
        withActivity.startedAt = started
        var withoutActivity = session(.running, task: "T2")
        withoutActivity.startedAt = started

        let highlights = SessionHighlight.byTask([withActivity, withoutActivity])

        #expect(highlights["T1"]?.since == acted)
        #expect(highlights["T2"]?.since == started)
    }
}

@Suite("Session urgency is a total order")
struct SessionUrgencyTests {

    // A state missing from this list would sort alongside another one and quietly stop being
    // findable — the reason it is derived from `allCases` rather than written out twice.
    @Test("every state has a place in the urgency order")
    func everyStateIsOrdered() {
        #expect(SessionState.byUrgency.count == SessionState.allCases.count)
        #expect(Set(SessionState.byUrgency) == Set(SessionState.allCases))
    }

    @Test("what is waiting on a person sorts above everything else")
    func waitingComesFirst() {
        #expect(SessionState.byUrgency.first == .waitingInput)
    }

    @Test("what is over sorts last")
    func endedComesLast() {
        #expect(SessionState.byUrgency.last == .ended)
    }
}
