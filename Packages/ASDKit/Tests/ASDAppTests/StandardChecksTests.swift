import ASDCore
import ASDTestSupport
import Testing
@testable import ASDApp

@Suite("Standard onboarding checklist")
struct StandardChecksTests {
    private static let settingsPath = "/Users/someone/.claude/settings.json"

    private func report(
        executables: Set<String>,
        settings: String? = "{}",
        stubs: (FakeProcessRunner) async -> Void = { _ in }
    ) async -> EnvironmentDoctor.Report {
        let runner = FakeProcessRunner()
        await stubs(runner)

        var files: [String: String] = [:]
        if let settings { files[Self.settingsPath] = settings }
        let fileSystem = StubFileSystem(
            executables: executables,
            directories: ["/Users/someone/.claude"],
            textFiles: files
        )

        let checks = StandardChecks.all(
            locator: ExecutableLocator(
                searchPaths: ["/opt/homebrew/bin", "/Users/someone/.local/bin", "/usr/bin"],
                probe: fileSystem
            ),
            runner: runner,
            claudeSettingsPath: Self.settingsPath,
            fileSystem: fileSystem
        )
        return await EnvironmentDoctor(checks: checks).report()
    }

    private func fullyEquippedMachine(_ runner: FakeProcessRunner) async {
        await runner.stub("claude", arguments: ["--version"], output: "2.1.238 (Claude Code)")
        await runner.stub("claude", arguments: ["auth", "status"],
                          output: #"{"loggedIn": true, "email": "a@b.com", "subscriptionType": "max"}"#)
        await runner.stub("tmux", output: "tmux 3.5a")
        await runner.stub("git", output: "git version 2.39.5 (Apple Git-154)")
        await runner.stub("brew", output: "Homebrew 4.4.0")
    }

    private static let everything: Set<String> = [
        "/Users/someone/.local/bin/claude",
        "/opt/homebrew/bin/tmux",
        "/usr/bin/git",
        "/opt/homebrew/bin/brew",
    ]

    @Test("the checklist covers every prerequisite, in a stable order")
    func coversPrerequisites() async {
        let report = await self.report(executables: Self.everything, stubs: fullyEquippedMachine)

        #expect(report.entries.map(\.id) == [
            "claude.version",
            "claude.auth",
            "tmux.version",
            "git.version",
            "claude.settings",
            "brew.version",
        ])
    }

    @Test("a fully equipped machine is ready")
    func fullyEquippedIsReady() async {
        let report = await self.report(executables: Self.everything, stubs: fullyEquippedMachine)

        #expect(report.isReady, "blocking: \(report.blocking.map(\.id))")
    }

    // This machine's actual state before onboarding: everything but tmux.
    @Test("missing tmux is the only thing blocking an otherwise ready machine")
    func missingTmuxBlocks() async {
        let report = await self.report(
            executables: Self.everything.subtracting(["/opt/homebrew/bin/tmux"]),
            stubs: fullyEquippedMachine
        )

        #expect(!report.isReady)
        #expect(report.blocking.map(\.id) == ["tmux.version"])
        #expect(report["tmux.version"]?.result.remedy?.title == "Install tmux")
    }

    @Test("missing Homebrew warns but does not block")
    func missingHomebrewOnlyWarns() async {
        let report = await self.report(
            executables: Self.everything.subtracting(["/opt/homebrew/bin/brew"]),
            stubs: fullyEquippedMachine
        )

        #expect(report.isReady)
        #expect(report["brew.version"]?.result.status == .warning)
    }

    @Test("a settings file that does not exist yet is not a problem")
    func absentSettingsFileIsFine() async {
        let report = await self.report(
            executables: Self.everything,
            settings: nil,
            stubs: fullyEquippedMachine
        )

        #expect(report["claude.settings"]?.result.status == .ok)
        #expect(report.isReady)
    }

    @Test("a corrupted settings file blocks before the app ever tries to merge hooks into it")
    func corruptedSettingsFileBlocks() async {
        let report = await self.report(
            executables: Self.everything,
            settings: "{ not json",
            stubs: fullyEquippedMachine
        )

        #expect(report["claude.settings"]?.result.status == .failed)
        #expect(!report.isReady)
    }

    @Test("an empty machine blocks on every required tool at once")
    func emptyMachineBlocksOnAll() async {
        let report = await self.report(executables: [])

        #expect(report.blocking.map(\.id).sorted()
            == ["claude.auth", "claude.version", "git.version", "tmux.version"])
    }
}
