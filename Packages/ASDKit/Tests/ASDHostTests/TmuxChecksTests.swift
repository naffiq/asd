import ASDCore
import ASDTestSupport
import Testing
@testable import ASDHost

@Suite("tmux onboarding check")
struct TmuxChecksTests {

    private func locator(_ executables: Set<String>) -> ExecutableLocator {
        ExecutableLocator(
            searchPaths: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"],
            probe: StubFileSystem(executables: executables)
        )
    }

    @Test("passes with a current tmux")
    func passesWithCurrentTmux() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", arguments: ["-V"], output: "tmux 3.5a\n")

        let result = await TmuxChecks
            .installed(locator: locator(["/opt/homebrew/bin/tmux"]), runner: runner)
            .run()

        #expect(result.status == .ok)
        #expect(result.summary == "tmux 3.5")
    }

    // The state of this machine right now: no tmux, but Homebrew is there. Onboarding must turn
    // that into one button rather than a copy-pasteable instruction.
    @Test("offers a one-click brew install when tmux is missing but Homebrew is present")
    func offersBrewInstall() async {
        let result = await TmuxChecks
            .installed(locator: locator(["/opt/homebrew/bin/brew"]), runner: FakeProcessRunner())
            .run()

        #expect(result.status == .failed)
        #expect(result.remedy?.title == "Install tmux")
        guard case .run(let invocation) = result.remedy?.action else {
            Issue.record("expected a runnable remedy, got \(String(describing: result.remedy?.action))")
            return
        }
        #expect(invocation.executablePath == "/opt/homebrew/bin/brew")
        #expect(invocation.arguments == ["install", "tmux"])
    }

    @Test("falls back to instructions when there is no Homebrew to run")
    func fallsBackToInstructions() async {
        let result = await TmuxChecks
            .installed(locator: locator([]), runner: FakeProcessRunner())
            .run()

        #expect(result.status == .failed)
        guard case .instructions(let text) = result.remedy?.action else {
            Issue.record("expected instructions")
            return
        }
        #expect(text.contains("brew.sh"))
    }

    @Test("the private socket name is what keeps app sessions out of the user's own tmux")
    func usesPrivateSocket() {
        #expect(TmuxCLI.socketName == "asd")
    }
}
