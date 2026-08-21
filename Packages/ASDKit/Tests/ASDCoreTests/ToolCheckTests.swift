import ASDTestSupport
import Testing
@testable import ASDCore

@Suite("ToolCheck")
struct ToolCheckTests {

    private func makeCheck(
        executables: Set<String>,
        runner: FakeProcessRunner,
        minimumVersion: SemanticVersion? = nil,
        isRequired: Bool = true
    ) -> ToolCheck {
        ToolCheck(
            id: "tmux.version",
            title: "tmux",
            executableName: "tmux",
            versionArguments: ["-V"],
            minimumVersion: minimumVersion,
            isRequired: isRequired,
            missingRemedy: Remedy(title: "Install tmux", action: .instructions("brew install tmux")),
            locator: ExecutableLocator(
                searchPaths: ["/opt/homebrew/bin", "/usr/bin"],
                probe: StubFileSystem(executables: executables)
            ),
            runner: runner
        )
    }

    @Test("reports the version when the tool is installed and current")
    func installedAndCurrent() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", arguments: ["-V"], output: "tmux 3.5a\n")

        let result = await makeCheck(
            executables: ["/opt/homebrew/bin/tmux"],
            runner: runner,
            minimumVersion: SemanticVersion(3, 0)
        ).run()

        #expect(result.status == .ok)
        #expect(result.summary == "tmux 3.5")
        #expect(result.remedy == nil)
    }

    @Test("resolves the binary before running it, and runs the one it resolved")
    func runsTheResolvedBinary() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", output: "tmux 3.5a")

        _ = await makeCheck(executables: ["/opt/homebrew/bin/tmux"], runner: runner).run()

        let calls = await runner.invocations
        #expect(calls.count == 1)
        #expect(calls.first?.executablePath == "/opt/homebrew/bin/tmux")
        #expect(calls.first?.arguments == ["-V"])
    }

    @Test("a missing required tool blocks, and offers its remedy")
    func missingRequiredToolBlocks() async {
        let result = await makeCheck(executables: [], runner: FakeProcessRunner()).run()

        #expect(result.status == .failed)
        #expect(result.summary == "not installed")
        #expect(result.remedy?.title == "Install tmux")
    }

    @Test("a missing optional tool only warns")
    func missingOptionalToolWarns() async {
        let result = await makeCheck(
            executables: [],
            runner: FakeProcessRunner(),
            isRequired: false
        ).run()

        #expect(result.status == .warning)
    }

    @Test("nothing is executed when the binary is absent")
    func doesNotRunWhenAbsent() async {
        let runner = FakeProcessRunner()
        _ = await makeCheck(executables: [], runner: runner).run()
        #expect(await runner.invocations.isEmpty)
    }

    @Test("an old version warns and says which version is wanted")
    func oldVersionWarns() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", output: "tmux 2.8\n")

        let result = await makeCheck(
            executables: ["/opt/homebrew/bin/tmux"],
            runner: runner,
            minimumVersion: SemanticVersion(3, 0)
        ).run()

        #expect(result.status == .warning)
        #expect(result.summary == "tmux 2.8")
        #expect(result.detail?.contains("3.0") == true)
    }

    @Test("a tool that exits non-zero is broken, not merely old")
    func brokenToolFails() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", exitCode: 1, error: "dyld: library not loaded")

        let result = await makeCheck(executables: ["/opt/homebrew/bin/tmux"], runner: runner).run()

        #expect(result.status == .failed)
        #expect(result.summary == "installed but not working")
        #expect(result.detail?.contains("dyld") == true)
    }

    @Test("a launch failure is reported rather than thrown")
    func launchFailureIsReported() async {
        let runner = FakeProcessRunner()
        await runner.stub(
            "tmux",
            outcome: .failure(.launchFailed(executablePath: "/opt/homebrew/bin/tmux", reason: "EPERM"))
        )

        let result = await makeCheck(executables: ["/opt/homebrew/bin/tmux"], runner: runner).run()

        #expect(result.status == .failed)
        #expect(result.summary == "could not be run")
    }

    // The tool works; we simply could not read its version. Blocking the user over that would be
    // a self-inflicted outage every time a vendor changes their version banner.
    @Test("an unreadable version banner does not block")
    func unreadableVersionDoesNotBlock() async {
        let runner = FakeProcessRunner()
        await runner.stub("tmux", output: "built from source, no version\n")

        let result = await makeCheck(
            executables: ["/opt/homebrew/bin/tmux"],
            runner: runner,
            minimumVersion: SemanticVersion(3, 0)
        ).run()

        #expect(result.status == .ok)
        #expect(result.summary == "installed")
    }
}
