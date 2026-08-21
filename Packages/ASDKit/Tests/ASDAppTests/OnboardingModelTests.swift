import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// A check whose result the test can flip, so "fix it and re-check" can be exercised end to end.
private final class MutableCheck: EnvironmentCheck, @unchecked Sendable {
    let id: String
    let title: String
    var result: CheckResult

    init(id: String, title: String, result: CheckResult) {
        self.id = id
        self.title = title
        self.result = result
    }

    func run() async -> CheckResult { result }
}

@MainActor
@Suite("OnboardingModel")
struct OnboardingModelTests {

    private func missingTmux(remedy: Remedy) -> MutableCheck {
        MutableCheck(
            id: "tmux.version",
            title: "tmux",
            result: CheckResult(status: .failed, summary: "not installed", remedy: remedy)
        )
    }

    private let brewInstall = Remedy(
        title: "Install tmux",
        action: .run(ProcessInvocation(
            executablePath: "/opt/homebrew/bin/brew",
            arguments: ["install", "tmux"]
        ))
    )

    @Test("reports nothing until the first run, so the UI can tell 'unchecked' from 'ready'")
    func startsUnchecked() {
        let model = OnboardingModel(doctor: EnvironmentDoctor(checks: []))

        #expect(model.report == nil)
        #expect(!model.isReady)
        #expect(model.entries.isEmpty)
    }

    @Test("refresh fills in the report")
    func refreshPopulatesReport() async {
        let model = OnboardingModel(doctor: EnvironmentDoctor(checks: [missingTmux(remedy: brewInstall)]))

        await model.refresh()

        #expect(model.entries.map(\.id) == ["tmux.version"])
        #expect(!model.isReady)
    }

    // The whole point of the Fix button: the user clicks once and the row turns green without
    // them having to know to re-run anything.
    @Test("a successful remedy runs the command and re-checks")
    func remedyRunsAndRechecks() async {
        let check = missingTmux(remedy: brewInstall)
        let runner = FakeProcessRunner()
        await runner.stub("brew", arguments: ["install", "tmux"], output: "installed")

        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [check]),
            remedyRunner: runner
        )
        await model.refresh()

        // The install is what makes the next check pass.
        check.result = CheckResult(status: .ok, summary: "tmux 3.5")
        await model.applyRemedy(for: "tmux.version")

        #expect(await runner.invocations.count == 1)
        #expect(await runner.invocations.first?.arguments == ["install", "tmux"])
        #expect(model.isReady)
        #expect(model.remedyFailures.isEmpty)
    }

    @Test("a failing remedy keeps its output instead of silently doing nothing")
    func failingRemedyKeepsOutput() async {
        let runner = FakeProcessRunner()
        await runner.stub("brew", exitCode: 1, error: "Error: no such formula")

        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [missingTmux(remedy: brewInstall)]),
            remedyRunner: runner
        )
        await model.refresh()
        await model.applyRemedy(for: "tmux.version")

        #expect(model.remedyFailures["tmux.version"]?.contains("no such formula") == true)
        #expect(!model.isReady)
    }

    @Test("a remedy that cannot even launch is reported, not swallowed")
    func launchFailureIsReported() async {
        let runner = FakeProcessRunner()
        await runner.stub("brew", outcome: .failure(.timedOut(after: .seconds(600))))

        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [missingTmux(remedy: brewInstall)]),
            remedyRunner: runner
        )
        await model.refresh()
        await model.applyRemedy(for: "tmux.version")

        #expect(model.remedyFailures["tmux.version"] != nil)
    }

    @Test("a link remedy opens the URL and runs no command")
    func linkRemedyOpensURL() async {
        let url = URL(string: "https://brew.sh")!
        let runner = FakeProcessRunner()
        var opened: [URL] = []

        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [
                missingTmux(remedy: Remedy(title: "Get Homebrew", action: .openURL(url)))
            ]),
            remedyRunner: runner,
            openURL: { opened.append($0) }
        )
        await model.refresh()
        await model.applyRemedy(for: "tmux.version")

        #expect(opened == [url])
        #expect(await runner.invocations.isEmpty)
    }

    @Test("an instructions-only remedy runs nothing")
    func instructionsRemedyRunsNothing() async {
        let runner = FakeProcessRunner()
        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [
                missingTmux(remedy: Remedy(title: "How to", action: .instructions("do this")))
            ]),
            remedyRunner: runner
        )
        await model.refresh()
        await model.applyRemedy(for: "tmux.version")

        #expect(await runner.invocations.isEmpty)
    }

    @Test("asking to fix a check that has no remedy does nothing")
    func noRemedyIsANoOp() async {
        let runner = FakeProcessRunner()
        let model = OnboardingModel(
            doctor: EnvironmentDoctor(checks: [
                MutableCheck(id: "x", title: "x", result: CheckResult(status: .failed, summary: "broken"))
            ]),
            remedyRunner: runner
        )
        await model.refresh()
        await model.applyRemedy(for: "x")

        #expect(await runner.invocations.isEmpty)
    }

    @Test("asking to fix an unknown check does nothing")
    func unknownCheckIsANoOp() async {
        let model = OnboardingModel(doctor: EnvironmentDoctor(checks: []))
        await model.refresh()
        await model.applyRemedy(for: "nope")

        #expect(model.runningRemedyID == nil)
    }

    @Test("warnings alone leave the app ready to use")
    func warningsStillReady() async {
        let model = OnboardingModel(doctor: EnvironmentDoctor(checks: [
            MutableCheck(id: "brew.version", title: "Homebrew",
                         result: CheckResult(status: .warning, summary: "not installed"))
        ]))
        await model.refresh()

        #expect(model.isReady)
    }
}
