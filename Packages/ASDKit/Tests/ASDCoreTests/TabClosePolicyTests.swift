import Foundation
import Testing
@testable import ASDCore

@Suite("Closing a terminal tab")
struct TabClosePolicyTests {
    private static let now = Date(timeIntervalSince1970: 1_787_000_000)

    private func suggestion(
        _ state: SessionState,
        secondsSinceActivity: TimeInterval?
    ) -> TabCloseAction {
        TabCloseDecision.suggestion(
            state: state,
            lastActivityAt: secondsSinceActivity.map { Self.now.addingTimeInterval(-$0) },
            now: Self.now
        )
    }

    // MARK: - The suggested button

    // Spec §7: an agent that did something moments ago is mid-task, and stopping it throws away
    // a turn in progress. Suggesting "Stop" there is the expensive mistake.
    @Test(
        "an agent that was busy moments ago is suggested to keep running",
        arguments: [SessionState.running, .waitingInput]
    )
    func recentlyActiveSuggestsBackground(state: SessionState) {
        #expect(suggestion(state, secondsSinceActivity: 5) == .background)
        #expect(suggestion(state, secondsSinceActivity: 119) == .background)
    }

    @Test("an agent that has been idle a while is suggested to stop")
    func idleSuggestsKill() {
        #expect(suggestion(.running, secondsSinceActivity: 121) == .kill)
        #expect(suggestion(.running, secondsSinceActivity: 3600) == .kill)
    }

    @Test("the window is two minutes, as the spec says")
    func windowIsTwoMinutes() {
        #expect(TabCloseDecision.recentActivityWindow == 120)
        #expect(suggestion(.running, secondsSinceActivity: 120) == .background)
    }

    // Nothing is running, so there is nothing to keep. Suggesting "leave it in the background"
    // would promise something that is not happening.
    @Test(
        "a session with no process is suggested to close",
        arguments: [SessionState.resumable, .ended, .failed]
    )
    func deadSessionSuggestsKill(state: SessionState) {
        #expect(suggestion(state, secondsSinceActivity: 1) == .kill)
    }

    // A session that has just started is being set up, not abandoned.
    @Test("a session that has not done anything yet is kept if it is still starting")
    func startingWithoutActivity() {
        #expect(suggestion(.starting, secondsSinceActivity: nil) == .background)
        #expect(suggestion(.running, secondsSinceActivity: nil) == .kill)
    }

    // MARK: - The stored policy

    @Test("the default is to ask, because neither answer is right every time")
    func defaultAsks() {
        #expect(TabClosePolicy.default == .ask)
        #expect(TabCloseDecision.action(
            for: .ask, state: .running, lastActivityAt: Self.now, now: Self.now
        ) == nil)
    }

    @Test("a decided policy closes without a dialog", arguments: [TabClosePolicy.background, .kill])
    func decidedPolicySkipsTheDialog(policy: TabClosePolicy) {
        let action = TabCloseDecision.action(
            for: policy, state: .running, lastActivityAt: Self.now, now: Self.now
        )

        #expect(action != nil)
        #expect(action != .cancel)
    }

    @Test("the always-stop policy stops")
    func killPolicyKills() {
        #expect(TabCloseDecision.action(
            for: .kill, state: .running, lastActivityAt: Self.now, now: Self.now
        ) == .kill)
    }

    // "Always stop" cannot stop something that has already stopped; the tab just closes.
    @Test(
        "the always-stop policy has nothing to stop when the process is already gone",
        arguments: [SessionState.resumable, .ended, .failed]
    )
    func killPolicyOnDeadSession(state: SessionState) {
        #expect(TabCloseDecision.action(
            for: .kill, state: state, lastActivityAt: nil, now: Self.now
        ) == .background)
    }

    @Test("the always-background policy never stops anything")
    func backgroundPolicyNeverKills() {
        for state in SessionState.allCases {
            #expect(TabCloseDecision.action(
                for: .background, state: state, lastActivityAt: nil, now: Self.now
            ) == .background)
        }
    }
}
