import Foundation

/// Holds a long-running observation task so `deinit` can cancel it.
///
/// A `Task` stored in a `@MainActor` property is unreachable from `deinit`, which is nonisolated.
/// Keeping it behind this lock-guarded, `nonisolated` box is what lets a view model stop
/// observing when it goes away instead of leaking the observation for the life of the process.
final class ObservationHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return task != nil
    }

    /// Starts `make()` unless something is already running. Returns false if it was a no-op.
    @discardableResult
    func start(_ make: () -> Task<Void, Never>) -> Bool {
        lock.lock()
        guard task == nil else {
            lock.unlock()
            return false
        }
        lock.unlock()

        let new = make()

        lock.lock()
        // Another caller may have won the race while `make()` ran; keep the first.
        if task == nil {
            task = new
            lock.unlock()
            return true
        }
        lock.unlock()
        new.cancel()
        return false
    }

    func cancel() {
        lock.lock()
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
    }
}
