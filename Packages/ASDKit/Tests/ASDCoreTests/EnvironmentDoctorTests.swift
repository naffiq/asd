import Testing
@testable import ASDCore

/// A check that returns a fixed result after an optional delay, so ordering and readiness can be
/// tested without any real tools involved.
private struct StaticCheck: EnvironmentCheck {
    let id: String
    let title: String
    let result: CheckResult
    var delay: Duration = .zero

    func run() async -> CheckResult {
        if delay > .zero { try? await Task.sleep(for: delay) }
        return result
    }
}

/// Records how many checks were running at the same moment.
private actor ConcurrencyTracker {
    private var running = 0
    private(set) var peak = 0

    func enter() {
        running += 1
        peak = max(peak, running)
    }

    func leave() {
        running -= 1
    }
}

/// Stays inside `run()` until every sibling has entered, so overlap is observable without timing.
private struct TrackedCheck: EnvironmentCheck {
    let id: String
    var title: String { id }
    let tracker: ConcurrencyTracker

    func run() async -> CheckResult {
        await tracker.enter()
        while await tracker.peak < 5 {
            await SuspendBriefly()
        }
        await tracker.leave()
        return CheckResult(status: .ok, summary: id)
    }
}

private func SuspendBriefly() async {
    try? await Task.sleep(for: .milliseconds(1))
}

private func entry(_ id: String, _ status: CheckResult.Status, delay: Duration = .zero) -> StaticCheck {
    StaticCheck(id: id, title: id, result: CheckResult(status: status, summary: id), delay: delay)
}

@Suite("EnvironmentDoctor")
struct EnvironmentDoctorTests {

    @Test("is ready when nothing is blocking")
    func readyWhenAllOK() async {
        let report = await EnvironmentDoctor(checks: [
            entry("claude", .ok), entry("tmux", .ok), entry("git", .ok),
        ]).report()

        #expect(report.isReady)
        #expect(report.blocking.isEmpty)
    }

    // Optional tools and old-but-working versions warn. Refusing to start over those would make
    // onboarding a wall instead of a checklist.
    @Test("warnings do not block")
    func warningsDoNotBlock() async {
        let report = await EnvironmentDoctor(checks: [
            entry("claude", .ok), entry("brew", .warning),
        ]).report()

        #expect(report.isReady)
    }

    @Test("a single failure blocks and is listed")
    func failureBlocks() async {
        let report = await EnvironmentDoctor(checks: [
            entry("claude", .ok), entry("tmux", .failed), entry("git", .ok),
        ]).report()

        #expect(!report.isReady)
        #expect(report.blocking.map(\.id) == ["tmux"])
    }

    // Checks run concurrently, so the slowest one must not be able to reorder the list — an
    // onboarding screen that reshuffles itself as results land is unreadable.
    @Test("results keep the order the checks were declared in, however long each takes")
    func preservesDeclarationOrder() async {
        let report = await EnvironmentDoctor(checks: [
            entry("first", .ok, delay: .milliseconds(60)),
            entry("second", .ok),
            entry("third", .ok, delay: .milliseconds(30)),
        ]).report()

        #expect(report.entries.map(\.id) == ["first", "second", "third"])
    }

    // Asserted by counting overlap rather than by timing the run: a wall-clock threshold turns
    // into a flaky test the moment the machine is busy running the rest of the suite.
    @Test("checks run concurrently rather than one after another")
    func runsConcurrently() async {
        let tracker = ConcurrencyTracker()
        let checks = (0..<5).map { index in
            TrackedCheck(id: "check\(index)", tracker: tracker)
        }

        _ = await EnvironmentDoctor(checks: checks).report()

        #expect(await tracker.peak == 5, "all five checks should have been in flight at once")
    }

    @Test("a check can be looked up by id")
    func subscriptByID() async {
        let report = await EnvironmentDoctor(checks: [entry("tmux", .failed)]).report()

        #expect(report["tmux"]?.result.status == .failed)
        #expect(report["nonexistent"] == nil)
    }

    @Test("an empty doctor is ready")
    func emptyIsReady() async {
        #expect(await EnvironmentDoctor(checks: []).report().isReady)
    }
}
