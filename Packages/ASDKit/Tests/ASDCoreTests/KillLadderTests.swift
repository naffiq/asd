import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

@Suite("KillLadder")
struct KillLadderTests {

    private func ladder(_ signals: FakeSignalSender, sleeper: FakeSleeper = FakeSleeper()) -> KillLadder {
        KillLadder(signals: signals, sleeper: sleeper, pollInterval: .milliseconds(100))
    }

    // Spec §7: SIGINT ends the current turn cleanly and the unfinished work is picked up by
    // --resume. Escalating past a process that already complied would throw that away.
    @Test("a process that responds to SIGINT is never sent anything else")
    func stopsAtInterrupt() async {
        let signals = FakeSignalSender(diesOn: .interrupt)

        let outcome = await ladder(signals).stop(pid: 42) { signals.isRunning(pid: 42) }

        #expect(outcome.sent == [.interrupt])
        #expect(outcome.stopped)
        #expect(outcome.wasGraceful)
    }

    @Test("a process that ignores SIGINT gets SIGTERM, and no more")
    func escalatesToTerminate() async {
        let signals = FakeSignalSender(diesOn: .terminate)

        let outcome = await ladder(signals).stop(pid: 42) { signals.isRunning(pid: 42) }

        #expect(outcome.sent == [.interrupt, .terminate])
        #expect(outcome.wasGraceful)
    }

    // kill -9 is the last resort, and only after both polite signals have been given their time.
    @Test("a process that ignores everything is killed, in order, last")
    func escalatesToKill() async {
        let signals = FakeSignalSender(diesOn: nil)

        let outcome = await ladder(signals).stop(pid: 42) { signals.isRunning(pid: 42) }

        #expect(outcome.sent == [.interrupt, .terminate, .kill])
        #expect(outcome.stopped)
        #expect(!outcome.wasGraceful)
    }

    @Test("a process that is already gone is not signalled at all")
    func alreadyDeadIsLeftAlone() async {
        let signals = FakeSignalSender(isRunning: false)

        let outcome = await ladder(signals).stop(pid: 42) { signals.isRunning(pid: 42) }

        #expect(outcome.sent.isEmpty)
        #expect(outcome.stopped)
        #expect(signals.sent.isEmpty)
    }

    @Test("signals go to the process that was asked about")
    func signalsTargetTheRightProcess() async {
        let signals = FakeSignalSender(diesOn: nil)

        _ = await ladder(signals).stop(pid: 4242) { signals.isRunning(pid: 4242) }

        #expect(Set(signals.sentToPIDs) == [4242])
    }

    // MARK: - Timing

    // Waiting the full grace period for a process that stopped instantly would make "Stop" feel
    // like it hung for five seconds.
    @Test("a process that stops at once is not waited on for the whole grace period")
    func doesNotWaitOutTheGraceOfACompliantProcess() async {
        let signals = FakeSignalSender(diesOn: .interrupt)
        let sleeper = FakeSleeper()

        _ = await ladder(signals, sleeper: sleeper).stop(pid: 42) { signals.isRunning(pid: 42) }

        #expect(sleeper.slept.count == 1, "one poll, then it was gone")
    }

    @Test("each step is given its own grace period before the next")
    func honoursEachStepsGrace() async {
        let signals = FakeSignalSender(diesOn: nil)
        let sleeper = FakeSleeper()

        _ = await ladder(signals, sleeper: sleeper).stop(pid: 42) { signals.isRunning(pid: 42) }

        // The two polite steps each wait out their full grace; SIGKILL cannot be ignored, so the
        // last step needs a single poll to see the process go.
        #expect(sleeper.total == .seconds(15) + .milliseconds(100))
    }

    @Test("the default ladder is the one the spec describes")
    func defaultLadderMatchesSpec() {
        #expect(KillLadder.steps.map(\.signal) == [.interrupt, .terminate, .kill])
        #expect(KillLadder.steps[0].grace == .seconds(5))
        #expect(KillLadder.steps[1].grace == .seconds(10))
    }

    // MARK: - Liveness

    // For a hosted session the honest question is whether the host session is still there, not
    // whether some pid still answers — a reused pid would say yes for the wrong process (§13.3).
    @Test("liveness is whatever the caller says it is, not the pid table")
    func livenessComesFromTheCaller() async {
        let signals = FakeSignalSender(diesOn: nil, isRunning: true)
        let checks = Counter()

        let outcome = await ladder(signals).stop(pid: 42) {
            // The host reports the session gone on the third look, even though the pid is alive.
            await checks.next() < 3
        }

        #expect(outcome.sent == [.interrupt])
        #expect(outcome.stopped)
    }
}

private actor Counter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}
