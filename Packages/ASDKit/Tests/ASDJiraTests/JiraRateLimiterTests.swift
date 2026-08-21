import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDJira

@Suite("JiraRateLimiter")
struct JiraRateLimiterTests {

    private func limiter(
        sleeper: FakeSleeper,
        minimumInterval: Duration = .milliseconds(120),
        maximumAttempts: Int = 4
    ) -> JiraRateLimiter {
        // A frozen clock: every request looks instantaneous, so the pacing is entirely the
        // limiter's doing and not the test machine's speed.
        JiraRateLimiter(
            minimumInterval: minimumInterval,
            maximumAttempts: maximumAttempts,
            sleeper: sleeper,
            now: { Date(timeIntervalSince1970: 1_787_000_000) }
        )
    }

    @Test("the first request goes straight out")
    func firstRequestIsNotDelayed() async throws {
        let sleeper = FakeSleeper()

        _ = try await limiter(sleeper: sleeper).run { 42 }

        #expect(sleeper.slept.isEmpty)
    }

    // Spec §9: the budget belongs to the connection, so requests for different boards on one
    // account are still paced against each other.
    @Test("a second request on the same connection waits for its turn")
    func pacesConsecutiveRequests() async throws {
        let sleeper = FakeSleeper()
        let limiter = limiter(sleeper: sleeper)

        _ = try await limiter.run { 1 }
        _ = try await limiter.run { 2 }
        _ = try await limiter.run { 3 }

        #expect(sleeper.slept == [.milliseconds(120), .milliseconds(120)])
    }

    // MARK: - Retrying

    @Test("a transient failure is retried")
    func retriesTransientFailures() async throws {
        let sleeper = FakeSleeper()
        let attempts = Attempts()

        let result = try await limiter(sleeper: sleeper).run { () -> String in
            guard await attempts.next() >= 3 else { throw JiraError.timedOut }
            return "done"
        }

        #expect(result == "done")
        #expect(await attempts.count == 3)
    }

    @Test("the backoff grows with each attempt")
    func backoffIsExponential() async throws {
        let sleeper = FakeSleeper()
        let attempts = Attempts()

        _ = try? await limiter(sleeper: sleeper).run {
            _ = await attempts.next()
            throw JiraError.timedOut
        }

        // 1s, 2s, 4s between four attempts, plus the pacing gaps.
        let backoffs = sleeper.slept.filter { $0 >= .seconds(1) }
        #expect(backoffs == [.seconds(1), .seconds(2), .seconds(4)])
    }

    // The server knows better than we do how long it wants to be left alone.
    @Test("Retry-After wins over the computed backoff")
    func honoursRetryAfter() async throws {
        let sleeper = FakeSleeper()
        let attempts = Attempts()

        _ = try? await limiter(sleeper: sleeper).run {
            _ = await attempts.next()
            throw JiraError.rateLimited(retryAfter: 30)
        }

        #expect(sleeper.slept.contains(.seconds(30)))
        #expect(!sleeper.slept.contains(.seconds(1)))
    }

    @Test("retrying gives up rather than looping forever")
    func stopsAfterMaximumAttempts() async {
        let sleeper = FakeSleeper()
        let attempts = Attempts()

        await #expect(throws: JiraError.timedOut) {
            try await limiter(sleeper: sleeper, maximumAttempts: 3).run {
                _ = await attempts.next()
                throw JiraError.timedOut
            }
        }

        #expect(await attempts.count == 3)
    }

    // Retrying a wrong token would just fail three more times, more slowly.
    @Test("a permanent failure is not retried", arguments: [
        JiraError.invalidCredentials,
        .notPermitted(detail: nil),
        .invalidQuery(message: "bad JQL"),
    ])
    func doesNotRetryPermanentFailures(error: JiraError) async {
        let sleeper = FakeSleeper()
        let attempts = Attempts()

        await #expect(throws: error) {
            try await limiter(sleeper: sleeper).run {
                _ = await attempts.next()
                throw error
            }
        }

        #expect(await attempts.count == 1)
        #expect(sleeper.slept.isEmpty)
    }

    @Test("a non-Jira error is not retried either")
    func doesNotRetryUnknownErrors() async {
        struct Boom: Error {}
        let attempts = Attempts()

        await #expect(throws: Boom.self) {
            try await limiter(sleeper: FakeSleeper()).run {
                _ = await attempts.next()
                throw Boom()
            }
        }

        #expect(await attempts.count == 1)
    }
}

private actor Attempts {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}
