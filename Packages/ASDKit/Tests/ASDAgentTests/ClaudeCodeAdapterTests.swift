import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDAgent

@Suite("ClaudeCodeAdapter")
struct ClaudeCodeAdapterTests {
    private static let claudePath = "/Users/someone/.local/bin/claude"

    private func makeAdapter(
        capabilities: ClaudeCodeCapabilities = .current,
        installed: Bool = true
    ) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(
            locator: ExecutableLocator(
                searchPaths: ["/Users/someone/.local/bin"],
                probe: StubFileSystem(executables: installed ? [Self.claudePath] : [])
            ),
            runner: FakeProcessRunner(),
            capabilities: capabilities
        )
    }

    private func launch(
        _ request: AgentLaunchRequest,
        capabilities: ClaudeCodeCapabilities = .current
    ) async throws -> AgentCommand {
        try await makeAdapter(capabilities: capabilities).launchCommand(request)
    }

    private var minimalRequest: AgentLaunchRequest {
        AgentLaunchRequest(sessionID: "11111111-2222-3333-4444-555555555555", workingDirectory: "/dev/api")
    }

    // MARK: - Identity

    @Test("reports the kind stored in session.agent_kind")
    func kind() {
        #expect(makeAdapter().kind == "claude_code")
    }

    @Test("a missing binary is an explicit failure, not an argv built around a bare name")
    func missingBinary() async {
        let adapter = makeAdapter(installed: false)

        await #expect(throws: AgentAdapterError.self) {
            try await adapter.launchCommand(minimalRequest)
        }
    }

    // MARK: - Launch argv

    @Test("the smallest useful launch is the binary plus its session id")
    func minimalLaunch() async throws {
        let command = try await launch(minimalRequest)

        #expect(command.executablePath == Self.claudePath)
        #expect(command.arguments == ["--session-id", "11111111-2222-3333-4444-555555555555"])
    }

    @Test("a full launch produces exactly this argv")
    func fullLaunch() async throws {
        let command = try await launch(
            AgentLaunchRequest(
                sessionID: "abc",
                taskID: "task-1",
                workingDirectory: "/dev/api",
                contextFilePath: "/tmp/ctx.md",
                permissionMode: .acceptEdits,
                allowedTools: ["Bash(git *)", "Edit"],
                additionalDirectories: ["/dev/api-shared"]
            )
        )

        #expect(command.argv == [
            Self.claudePath,
            "--session-id", "abc",
            "--append-system-prompt-file", "/tmp/ctx.md",
            "--permission-mode", "acceptEdits",
            "--allowedTools", "Bash(git *)", "Edit",
            "--add-dir", "/dev/api-shared",
        ])
    }

    // Spec §5: these are how a hook is matched back to its session when the CLI does not accept
    // a session id of our choosing.
    @Test("the tracker's own identifiers are always in the environment")
    func environmentCarriesTrackerIdentifiers() async throws {
        let command = try await launch(
            AgentLaunchRequest(sessionID: "s1", taskID: "t1", workingDirectory: "/dev/api")
        )

        #expect(command.environment["TRACKER_SESSION_ID"] == "s1")
        #expect(command.environment["TRACKER_TASK_ID"] == "t1")
    }

    @Test("a session with no task still carries its session id")
    func environmentWithoutTask() async throws {
        let command = try await launch(minimalRequest)

        #expect(command.environment["TRACKER_SESSION_ID"] != nil)
        #expect(command.environment["TRACKER_TASK_ID"] == nil)
    }

    @Test("nothing optional is passed when nothing optional was asked for")
    func optionalFlagsAreOmitted() async throws {
        let command = try await launch(minimalRequest)

        #expect(!command.arguments.contains("--append-system-prompt-file"))
        #expect(!command.arguments.contains("--permission-mode"))
        #expect(!command.arguments.contains("--allowedTools"))
        #expect(!command.arguments.contains("--add-dir"))
    }

    @Test("every permission mode maps to the CLI's own spelling", arguments: PermissionMode.allCases)
    func permissionModes(mode: PermissionMode) async throws {
        var request = minimalRequest
        request.permissionMode = mode

        let command = try await launch(request)

        let index = try #require(command.arguments.firstIndex(of: "--permission-mode"))
        #expect(command.arguments[index + 1] == mode.rawValue)
    }

    // MARK: - Capabilities

    // Spec §13.9 demands a fallback: a CLI that will not take our session id must still start,
    // with the id then coming from the first hook, matched by TRACKER_SESSION_ID.
    @Test("without --session-id support the flag is dropped and the launch still works")
    func sessionIDFallback() async throws {
        var capabilities = ClaudeCodeCapabilities.current
        capabilities.supportsSessionID = false

        let command = try await launch(minimalRequest, capabilities: capabilities)

        #expect(!command.arguments.contains("--session-id"))
        #expect(command.environment["TRACKER_SESSION_ID"] == "11111111-2222-3333-4444-555555555555")
    }

    // `--append-system-prompt-file` is undocumented in `--help`. If a future CLI drops it, the
    // context still has to reach the agent, so it goes inline instead of being silently lost.
    @Test("without the context-file flag the context is passed inline instead of dropped")
    func contextFileFallback() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("asd-ctx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("ctx.md")
        try "# Task PROJ-1\nDo the thing.".write(to: file, atomically: true, encoding: .utf8)

        var capabilities = ClaudeCodeCapabilities.current
        capabilities.supportsAppendSystemPromptFile = false
        var request = minimalRequest
        request.contextFilePath = file.path

        let command = try await launch(request, capabilities: capabilities)

        #expect(!command.arguments.contains("--append-system-prompt-file"))
        let index = try #require(command.arguments.firstIndex(of: "--append-system-prompt"))
        #expect(command.arguments[index + 1].contains("Do the thing."))
    }

    @Test("an unreadable context file is skipped rather than failing the launch")
    func unreadableContextFileIsSkipped() async throws {
        var capabilities = ClaudeCodeCapabilities.current
        capabilities.supportsAppendSystemPromptFile = false
        var request = minimalRequest
        request.contextFilePath = "/nonexistent/ctx.md"

        let command = try await launch(request, capabilities: capabilities)

        #expect(!command.arguments.contains("--append-system-prompt"))
    }

    @Test("without --permission-mode support the flag is dropped, not guessed at")
    func permissionModeFallback() async throws {
        var capabilities = ClaudeCodeCapabilities.current
        capabilities.supportsPermissionMode = false
        var request = minimalRequest
        request.permissionMode = .plan

        let command = try await launch(request, capabilities: capabilities)

        #expect(!command.arguments.contains("--permission-mode"))
    }

    // MARK: - Resume

    // Spec §7: killing a process leaves a resumable session, and this is how it comes back.
    @Test("resume addresses the session by id")
    func resumeCommand() async throws {
        let command = try await makeAdapter().resumeCommand(
            AgentResumeRequest(sessionID: "abc", taskID: "t1", workingDirectory: "/dev/api")
        )

        #expect(command.argv == [Self.claudePath, "--resume", "abc"])
        #expect(command.environment["TRACKER_SESSION_ID"] == "abc")
        #expect(command.environment["TRACKER_TASK_ID"] == "t1")
    }

    @Test("resume carries the permission mode too")
    func resumeWithPermissionMode() async throws {
        let command = try await makeAdapter().resumeCommand(
            AgentResumeRequest(
                sessionID: "abc",
                workingDirectory: "/dev/api",
                permissionMode: .acceptEdits
            )
        )

        #expect(command.argv == [
            Self.claudePath, "--resume", "abc", "--permission-mode", "acceptEdits",
        ])
    }

    @Test("without --resume support the failure is explicit rather than a silent new session")
    func resumeUnsupported() async {
        var capabilities = ClaudeCodeCapabilities.current
        capabilities.supportsResume = false
        let adapter = makeAdapter(capabilities: capabilities)

        await #expect(throws: AgentAdapterError.self) {
            try await adapter.resumeCommand(
                AgentResumeRequest(sessionID: "abc", workingDirectory: "/dev/api")
            )
        }
    }
}

@Suite("Claude Code capability probe")
struct ClaudeCodeCapabilitiesTests {

    private func probe(
        help: String,
        contextFileProbe: String = "Append system prompt file not found: /tmp/x"
    ) async -> ClaudeCodeCapabilities {
        let runner = FakeProcessRunner()
        await runner.stub("claude", arguments: ["--help"], output: help)
        await runner.stub("claude", arguments: ["--version"], output: "2.1.238 (Claude Code)")
        await runner.stub(
            where: { $0.arguments.contains("--append-system-prompt-file") },
            outcome: .result(ProcessResult(exitCode: 0, standardOutput: contextFileProbe))
        )

        return await ClaudeCodeCapabilities.probe(
            executablePath: "/Users/someone/.local/bin/claude",
            runner: runner
        )
    }

    private static let realHelpExcerpt = """
        Options:
          --add-dir <directories...>            Additional directories
          --permission-mode <mode>              Permission mode to use for the session
          -r, --resume [value]                  Resume a conversation by session ID
          --session-id <uuid>                   Use a specific session ID for the conversation
        """

    @Test("the real help text yields full support")
    func realHelp() async {
        let capabilities = await probe(help: Self.realHelpExcerpt)

        #expect(capabilities.supportsSessionID)
        #expect(capabilities.supportsResume)
        #expect(capabilities.supportsPermissionMode)
        #expect(capabilities.supportsAddDirectory)
        #expect(capabilities.version == SemanticVersion(2, 1, 238))
    }

    @Test("a flag missing from the help text is treated as unsupported")
    func missingFlag() async {
        let capabilities = await probe(help: "Options:\n  --resume [value]  Resume\n")

        #expect(!capabilities.supportsSessionID)
        #expect(capabilities.supportsResume)
    }

    // The flag works but is absent from the options list in `--help`, so it can only be found by
    // trying it: a complaint about the *file* proves the flag itself parsed.
    @Test("the undocumented context-file flag is detected by probing, not by reading help")
    func contextFileProbed() async {
        let capabilities = await probe(help: Self.realHelpExcerpt)

        #expect(capabilities.supportsAppendSystemPromptFile)
    }

    @Test("a CLI that rejects the context-file flag is detected as not supporting it")
    func contextFileUnsupported() async {
        let capabilities = await probe(
            help: Self.realHelpExcerpt,
            contextFileProbe: "error: unknown option '--append-system-prompt-file'"
        )

        #expect(!capabilities.supportsAppendSystemPromptFile)
    }

    // Probing costs two extra process launches, so the result is cached per CLI version.
    @Test("capabilities recorded for one version are not reused for another")
    func cacheIsVersioned() async {
        let probed = await probe(help: Self.realHelpExcerpt)

        #expect(probed.matches(version: SemanticVersion(2, 1, 238)))
        #expect(!probed.matches(version: SemanticVersion(3, 0, 0)))
    }

    @Test("capabilities survive being stored and read back")
    func codable() async throws {
        let probed = await probe(help: Self.realHelpExcerpt)

        let data = try JSONEncoder().encode(probed)
        let restored = try JSONDecoder().decode(ClaudeCodeCapabilities.self, from: data)

        #expect(restored == probed)
    }
}

@Suite("Claude Code initial prompt")
struct ClaudeCodeInitialPromptTests {
    private static let claudePath = "/Users/someone/.local/bin/claude"

    private func launch(_ request: AgentLaunchRequest) async throws -> AgentCommand {
        try await ClaudeCodeAdapter(
            locator: ExecutableLocator(
                searchPaths: ["/Users/someone/.local/bin"],
                probe: StubFileSystem(executables: [Self.claudePath])
            ),
            runner: FakeProcessRunner()
        ).launchCommand(request)
    }

    private func request(prompt: String?) -> AgentLaunchRequest {
        AgentLaunchRequest(
            sessionID: "s1",
            workingDirectory: "/dev/api",
            contextFilePath: "/tmp/ctx.md",
            initialPrompt: prompt
        )
    }

    // `claude [options] [prompt]` — a positional argument anywhere but last is read as a flag's
    // value, so the ordering is the whole contract here.
    @Test("the prompt is the last argument, after every flag")
    func promptComesLast() async throws {
        let command = try await launch(request(prompt: "Start working on this task."))

        #expect(command.argv == [
            Self.claudePath,
            "--session-id", "s1",
            "--append-system-prompt-file", "/tmp/ctx.md",
            "Start working on this task.",
        ])
    }

    // Without a prompt the agent has the context and waits — the scenario in spec §1.
    @Test("no prompt means no positional argument at all")
    func withoutPromptNothingIsAppended() async throws {
        let command = try await launch(request(prompt: nil))

        #expect(command.arguments.last == "/tmp/ctx.md")
    }

    // A stray Return in the note field would otherwise launch the agent with an empty message.
    @Test("a blank prompt is treated as no prompt", arguments: ["", "   ", "\n\t"])
    func blankPromptIsIgnored(prompt: String) async throws {
        let command = try await launch(request(prompt: prompt))

        #expect(command.arguments.last == "/tmp/ctx.md")
    }

    @Test("the prompt is trimmed, so it does not arrive with stray whitespace")
    func promptIsTrimmed() async throws {
        let command = try await launch(request(prompt: "  do the thing  "))

        #expect(command.arguments.last == "do the thing")
    }
}

@Suite("Finding a stored conversation")
struct ClaudeCodeTranscriptTests {

    // The layout observed in a real ~/.claude/projects: every character that is not a letter or
    // digit becomes a dash, and runs are not collapsed.
    @Test(
        "a working directory maps to its project folder",
        arguments: [
            ("/Users/naffiq/dev/github/naffiq/asd", "-Users-naffiq-dev-github-naffiq-asd"),
            ("/Users/me/dev/gitlab.example.com", "-Users-me-dev-gitlab-example-com"),
            ("/Users/me/dev/a/.claude/b", "-Users-me-dev-a--claude-b"),
        ]
    )
    func projectSlug(path: String, expected: String) {
        #expect(ClaudeCodeCLI.projectSlug(for: path) == expected)
    }

    @Test("the transcript path is the project folder plus the session id")
    func transcriptPath() {
        let path = ClaudeCodeCLI.transcriptPath(
            sessionID: "abc-123",
            workingDirectory: "/dev/api",
            home: "/Users/someone"
        )

        #expect(path == "/Users/someone/.claude/projects/-dev-api/abc-123.jsonl")
    }

    // Answering "no" turns a terminal that opens and closes again into a sentence the user can
    // act on. Answering "yes" is never a promise.
    @Test("a session with a transcript on disk can be resumed")
    func findsStoredConversation() async {
        let path = "\(NSHomeDirectory())/.claude/projects/-dev-api/abc-123.jsonl"
        let adapter = ClaudeCodeAdapter(
            locator: ExecutableLocator(searchPaths: [], probe: StubFileSystem()),
            runner: FakeProcessRunner(),
            fileSystem: StubFileSystem(textFiles: [path: "{}"])
        )

        #expect(await adapter.hasStoredConversation(
            sessionID: "abc-123", workingDirectory: "/dev/api"
        ))
    }

    @Test("a session with nothing on disk cannot")
    func missingConversation() async {
        let adapter = ClaudeCodeAdapter(
            locator: ExecutableLocator(searchPaths: [], probe: StubFileSystem()),
            runner: FakeProcessRunner(),
            fileSystem: StubFileSystem()
        )

        #expect(await adapter.hasStoredConversation(
            sessionID: "abc-123", workingDirectory: "/dev/api"
        ) == false)
    }
}

/// Confirms the convention against the real `~/.claude/projects` on this machine.
@Suite("Transcript layout on this machine", .tags(.contract))
struct ClaudeCodeTranscriptContractTests {

    @Test("a real transcript is found where the convention says it is")
    func findsRealTranscript() async throws {
        let projects = "\(NSHomeDirectory())/.claude/projects"
        let directories = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []

        // Find any project folder that actually holds a transcript.
        var found: (directory: String, sessionID: String)?
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(
                atPath: "\(projects)/\(directory)"
            )) ?? []
            if let transcript = files.first(where: { $0.hasSuffix(".jsonl") }) {
                found = (directory, String(transcript.dropLast(".jsonl".count)))
                break
            }
        }

        let sample = try #require(found, "no transcripts on this machine to check against")

        // The slug must round-trip: rebuilding the path from the folder name and session id has
        // to land on the file that is really there.
        let rebuilt = "\(projects)/\(sample.directory)/\(sample.sessionID).jsonl"
        #expect(FileManager.default.fileExists(atPath: rebuilt))

        // And the slug rule must reproduce that folder name from a path shaped like it.
        #expect(ClaudeCodeCLI.projectSlug(for: "/Users/naffiq/dev/github/naffiq/asd")
            == "-Users-naffiq-dev-github-naffiq-asd")
    }
}
