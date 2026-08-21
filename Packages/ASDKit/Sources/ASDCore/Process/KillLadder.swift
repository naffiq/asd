import Foundation

public enum ProcessSignal: Int32, Sendable, CaseIterable {
    /// What Ctrl-C sends. Claude Code ends the current turn cleanly; the unfinished turn is not
    /// lost — `--resume` picks it up (spec §7).
    case interrupt = 2
    /// Exits with 143, leaving the current turn unfinished and unrecorded, but tearing down the
    /// process tree of any Bash commands and running the `SessionEnd` hooks.
    case terminate = 15
    /// Cannot be caught. Nothing gets to clean up, no hooks run.
    case kill = 9
}

/// Sends a signal to a process. A protocol so the ladder can be tested without real processes.
public protocol SignalSending: Sendable {
    /// Returns false when the process is already gone.
    @discardableResult
    func send(_ signal: ProcessSignal, to pid: Int32) -> Bool
    func isRunning(pid: Int32) -> Bool
}

public struct SystemSignalSender: SignalSending {
    public init() {}

    @discardableResult
    public func send(_ signal: ProcessSignal, to pid: Int32) -> Bool {
        Foundation.kill(pid, signal.rawValue) == 0
    }

    /// Signal 0 performs the permission and existence checks without delivering anything.
    public func isRunning(pid: Int32) -> Bool {
        Foundation.kill(pid, 0) == 0
    }
}

/// Waiting, behind a seam so tests do not actually wait.
public protocol Sleeping: Sendable {
    func sleep(for duration: Duration) async
}

public struct SystemSleeper: Sleeping {
    public init() {}

    public func sleep(for duration: Duration) async {
        try? await Task.sleep(for: duration)
    }
}

/// Stops a process politely, escalating only as far as it has to.
///
/// Spec §7: `kill -9` is the last resort, never the first move. SIGINT lets the agent finish what
/// it is doing and record it; SIGTERM still runs the `SessionEnd` hooks and tears down child
/// processes; only a process that ignores both is killed outright.
public struct KillLadder: Sendable {
    public struct Step: Sendable, Equatable {
        public var signal: ProcessSignal
        /// How long to give the process before escalating.
        public var grace: Duration

        public init(signal: ProcessSignal, grace: Duration) {
            self.signal = signal
            self.grace = grace
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// The signals actually sent, in order. Empty when the process was already gone.
        public var sent: [ProcessSignal]
        /// False only if the process survived every step, which should not happen.
        public var stopped: Bool

        public init(sent: [ProcessSignal], stopped: Bool) {
            self.sent = sent
            self.stopped = stopped
        }

        /// Whether the agent was given the chance to finish cleanly.
        public var wasGraceful: Bool { !sent.contains(.kill) }
    }

    public static let steps: [Step] = [
        Step(signal: .interrupt, grace: .seconds(5)),
        Step(signal: .terminate, grace: .seconds(10)),
        Step(signal: .kill, grace: .seconds(2)),
    ]

    public var steps: [Step]
    private let signals: any SignalSending
    private let sleeper: any Sleeping
    /// How often to look while waiting out a step's grace period. Checking often means a process
    /// that stops immediately is not made to wait the full five seconds.
    private let pollInterval: Duration

    public init(
        steps: [Step] = KillLadder.steps,
        signals: any SignalSending = SystemSignalSender(),
        sleeper: any Sleeping = SystemSleeper(),
        pollInterval: Duration = .milliseconds(100)
    ) {
        self.steps = steps
        self.signals = signals
        self.sleeper = sleeper
        self.pollInterval = pollInterval
    }

    /// Walks the ladder until `isAlive` says the process is gone.
    ///
    /// `isAlive` is supplied rather than assumed: for a hosted session the honest question is
    /// whether the *host session* is still there, not whether a pid still answers.
    public func stop(
        pid: Int32,
        isAlive: @Sendable () async -> Bool
    ) async -> Outcome {
        guard await isAlive() else { return Outcome(sent: [], stopped: true) }

        var sent: [ProcessSignal] = []

        for step in steps {
            signals.send(step.signal, to: pid)
            sent.append(step.signal)

            if await waitForExit(within: step.grace, isAlive: isAlive) {
                return Outcome(sent: sent, stopped: true)
            }
        }

        return Outcome(sent: sent, stopped: !(await isAlive()))
    }

    /// True if the process went away within the grace period.
    private func waitForExit(
        within grace: Duration,
        isAlive: @Sendable () async -> Bool
    ) async -> Bool {
        var waited = Duration.zero
        while waited < grace {
            await sleeper.sleep(for: pollInterval)
            waited += pollInterval
            if await !isAlive() { return true }
        }
        return await !isAlive()
    }
}
