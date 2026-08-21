import ASDCore
import Foundation

/// Paces requests to one Jira account.
///
/// Spec §9: the budget is per *connection*, not per board — five boards on one account share one
/// allowance, and pacing them separately is how a sync gets an account throttled. Anything that
/// talks to a connection goes through the same limiter instance.
public actor JiraRateLimiter {
    /// The smallest gap between two requests on one connection.
    private let minimumInterval: Duration
    private let maximumAttempts: Int
    private let sleeper: any Sleeping
    private let now: @Sendable () -> Date

    private var lastRequestAt: Date?
    /// Set when Jira asks us to back off; nothing goes out before it.
    private var blockedUntil: Date?

    public init(
        minimumInterval: Duration = .milliseconds(120),
        maximumAttempts: Int = 4,
        sleeper: any Sleeping = SystemSleeper(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.minimumInterval = minimumInterval
        self.maximumAttempts = maximumAttempts
        self.sleeper = sleeper
        self.now = now
    }

    /// Runs `work`, waiting first if the connection is being paced, and retrying transient
    /// failures with an exponential backoff.
    ///
    /// A `Retry-After` from Jira always wins over the computed backoff: the server knows better
    /// than the client how long it wants to be left alone.
    public func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        var attempt = 0

        while true {
            await waitForTurn()

            do {
                let result = try await work()
                lastRequestAt = now()
                return result
            } catch let error as JiraError {
                lastRequestAt = now()
                attempt += 1

                guard error.isTransient, attempt < maximumAttempts else { throw error }

                // Only recorded here; the waiting itself belongs to `waitForTurn`, which the
                // next attempt goes through anyway. Doing both would back off twice over.
                blockedUntil = now().addingTimeInterval(Self.delay(for: error, attempt: attempt))
            }
        }
    }

    private func waitForTurn() async {
        if let blockedUntil {
            let remaining = blockedUntil.timeIntervalSince(now())
            if remaining > 0 { await sleeper.sleep(for: .seconds(remaining)) }
            self.blockedUntil = nil
        }

        guard let lastRequestAt else { return }
        let elapsed = Duration.seconds(now().timeIntervalSince(lastRequestAt))
        if elapsed < minimumInterval {
            await sleeper.sleep(for: minimumInterval - elapsed)
        }
    }

    /// `Retry-After` when Jira gave one, otherwise 1s, 2s, 4s…
    static func delay(for error: JiraError, attempt: Int) -> TimeInterval {
        if case .rateLimited(let retryAfter) = error, let retryAfter {
            return retryAfter
        }
        return pow(2, Double(attempt - 1))
    }
}
