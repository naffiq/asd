import ASDCore
import Foundation

/// Records signals instead of sending them, and lets a test decide when the process "dies".
public final class FakeSignalSender: SignalSending, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [(signal: ProcessSignal, pid: Int32)] = []
    /// The signal the process reacts to. Nil means it ignores everything short of SIGKILL —
    /// which cannot be ignored, so it always ends the process.
    private let diesOn: ProcessSignal?
    private var _isRunning: Bool

    public init(diesOn: ProcessSignal? = .interrupt, isRunning: Bool = true) {
        self.diesOn = diesOn
        self._isRunning = isRunning
    }

    public var sent: [ProcessSignal] {
        lock.lock(); defer { lock.unlock() }
        return _sent.map(\.signal)
    }

    public var sentToPIDs: [Int32] {
        lock.lock(); defer { lock.unlock() }
        return _sent.map(\.pid)
    }

    @discardableResult
    public func send(_ signal: ProcessSignal, to pid: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        _sent.append((signal, pid))
        if signal == diesOn || signal == .kill {
            _isRunning = false
        }
        return true
    }

    public func isRunning(pid: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _isRunning
    }
}

/// Returns immediately and records how long it was asked to wait, so a ladder's timings can be
/// asserted without a test that actually takes fifteen seconds.
public final class FakeSleeper: Sleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var _slept: [Duration] = []

    public init() {}

    public var slept: [Duration] {
        lock.lock(); defer { lock.unlock() }
        return _slept
    }

    public var total: Duration {
        slept.reduce(Duration.zero, +)
    }

    public func sleep(for duration: Duration) async {
        // `NSLock.lock()` is unavailable from an async context — it could block a cooperative
        // thread. Recording happens in a synchronous helper instead.
        record(duration)
    }

    private func record(_ duration: Duration) {
        lock.lock(); defer { lock.unlock() }
        _slept.append(duration)
    }
}
