import ASDCore
import ASDTestSupport
import Testing
@testable import ASDAgent

@Suite("Claude Code onboarding checks")
struct ClaudeCodeChecksTests {
    private static let claudePath = "/Users/someone/.local/bin/claude"

    private func locator(installed: Bool = true) -> ExecutableLocator {
        ExecutableLocator(
            searchPaths: ["/Users/someone/.local/bin", "/usr/bin"],
            probe: StubFileSystem(executables: installed ? [Self.claudePath] : [])
        )
    }

    // MARK: - Version

    @Test("reads the real shape of `claude --version`")
    func readsVersion() async {
        let runner = FakeProcessRunner()
        await runner.stub("claude", arguments: ["--version"], output: "2.1.238 (Claude Code)\n")

        let result = await ClaudeCodeChecks.version(locator: locator(), runner: runner).run()

        #expect(result.status == .ok)
        #expect(result.summary == "claude 2.1.238")
    }

    @Test("a missing CLI blocks and links to the install docs")
    func missingCLIBlocks() async {
        let result = await ClaudeCodeChecks
            .version(locator: locator(installed: false), runner: FakeProcessRunner())
            .run()

        #expect(result.status == .failed)
        if case .openURL = result.remedy?.action {} else {
            Issue.record("expected a link to the installation guide, got \(String(describing: result.remedy))")
        }
    }

    @Test("a pre-2.0 CLI warns — the flags the app relies on are not all there")
    func oldCLIWarns() async {
        let runner = FakeProcessRunner()
        await runner.stub("claude", output: "1.0.90 (Claude Code)\n")

        let result = await ClaudeCodeChecks.version(locator: locator(), runner: runner).run()

        #expect(result.status == .warning)
    }

    // MARK: - Authentication

    @Test("reads the real shape of `claude auth status` when signed in")
    func signedIn() async {
        let runner = FakeProcessRunner()
        await runner.stub("claude", arguments: ["auth", "status"], output: """
            {
              "loggedIn": true,
              "authMethod": "claude.ai",
              "email": "someone@example.com",
              "subscriptionType": "max"
            }
            """)

        let result = await ClaudeCodeChecks.authentication(locator: locator(), runner: runner).run()

        #expect(result.status == .ok)
        #expect(result.summary == "someone@example.com (max)")
    }

    @Test("being signed out blocks and explains how to sign in")
    func signedOutBlocks() async {
        let runner = FakeProcessRunner()
        await runner.stub("claude", arguments: ["auth", "status"], output: #"{"loggedIn": false}"#)

        let result = await ClaudeCodeChecks.authentication(locator: locator(), runner: runner).run()

        #expect(result.status == .failed)
        #expect(result.summary == "signed out")
        if case .instructions(let text) = result.remedy?.action {
            #expect(text.contains("claude auth login"))
        } else {
            Issue.record("expected sign-in instructions")
        }
    }

    // An older CLI without `auth status` prints usage text to stderr and exits non-zero. Not
    // being able to ask is not the same as being signed out, so it must not block.
    @Test("a CLI that cannot answer warns instead of blocking")
    func unknownAuthStateWarns() async {
        let runner = FakeProcessRunner()
        await runner.stub(
            "claude",
            arguments: ["auth", "status"],
            exitCode: 1,
            error: "error: unknown command 'auth'"
        )

        let result = await ClaudeCodeChecks.authentication(locator: locator(), runner: runner).run()

        #expect(result.status == .warning)
        #expect(result.summary == "unknown")
    }

    @Test("with no CLI at all there is nothing to check")
    func noCLIToCheck() async {
        let result = await ClaudeCodeChecks
            .authentication(locator: locator(installed: false), runner: FakeProcessRunner())
            .run()

        #expect(result.status == .failed)
        #expect(result.summary == "cannot check")
    }
}
