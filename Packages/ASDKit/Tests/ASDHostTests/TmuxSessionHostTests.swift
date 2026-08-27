import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDHost

@Suite("TmuxSessionHost")
struct TmuxSessionHostTests {
    private static let tmuxPath = "/opt/homebrew/bin/tmux"

    private func makeHost(
        installed: Bool = true,
        _ configure: (FakeProcessRunner) async -> Void = { _ in }
    ) async -> (TmuxSessionHost, FakeProcessRunner) {
        let runner = FakeProcessRunner()
        await configure(runner)
        let host = TmuxSessionHost(
            locator: ExecutableLocator(
                searchPaths: ["/opt/homebrew/bin"],
                probe: StubFileSystem(executables: installed ? [Self.tmuxPath] : [])
            ),
            runner: runner
        )
        return (host, runner)
    }

    // MARK: - Identity

    @Test("reports itself as tmux, which is what lands in session.host_kind")
    func kind() async {
        let (host, _) = await makeHost()
        #expect(host.kind == "tmux")
    }

    // Spec §2.1 in practice: the app must not disturb, or be disturbed by, the user's own tmux
    // sessions. A private socket is the whole of that guarantee.
    @Test("every command goes to the app's private socket, never the default one")
    func alwaysUsesPrivateSocket() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "")
        }

        _ = try? await host.spawn(
            SpawnRequest(reference: "asd-x", command: ["claude"], workingDirectory: "/dev/api")
        )
        _ = try? await host.list()
        try? await host.kill(reference: "asd-x")
        _ = try? await host.capture(reference: "asd-x", lines: 10)

        let calls = await runner.invocations
        // Not a fixed count: spawn re-reads the session list to return the live session.
        #expect(!calls.isEmpty)
        for call in calls {
            #expect(call.arguments.prefix(2) == ["-L", "asd"], "argv was \(call.arguments)")
        }
        let subcommands = Set(calls.compactMap { $0.arguments.dropFirst(2).first })
        #expect(subcommands == ["new-session", "list-sessions", "kill-session", "capture-pane"])
        #expect(host.attachCommand(reference: "asd-x").arguments.prefix(2) == ["-L", "asd"])
    }

    // MARK: - Spawning

    @Test("spawn builds the expected new-session command")
    func spawnArguments() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "")
        }

        _ = try await host.spawn(
            SpawnRequest(
                reference: "asd-proj-1-ab12cd",
                command: ["/usr/bin/claude", "--session-id", "abc"],
                workingDirectory: "/dev/api"
            )
        )

        let call = try #require(await runner.invocations.first)
        #expect(call.executablePath == Self.tmuxPath)
        #expect(call.arguments == [
            "-L", "asd",
            "new-session",
            "-d",
            "-s", "asd-proj-1-ab12cd",
            "-c", "/dev/api",
            "/usr/bin/claude", "--session-id", "abc",
        ])
    }

    // The env carries TRACKER_SESSION_ID, which is the fallback for matching hooks to sessions
    // when --session-id is not available (spec §5).
    @Test("environment is passed to the session, sorted so the argv is stable")
    func spawnPassesEnvironment() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "")
        }

        _ = try await host.spawn(
            SpawnRequest(
                reference: "asd-x",
                command: ["claude"],
                workingDirectory: "/dev/api",
                environment: ["TRACKER_TASK_ID": "t1", "TRACKER_SESSION_ID": "s1"]
            )
        )

        let arguments = try #require(await runner.invocations.first?.arguments)
        #expect(arguments.contains(["-e", "TRACKER_SESSION_ID=s1"]))
        #expect(arguments.contains(["-e", "TRACKER_TASK_ID=t1"]))
        // Sorted, so a golden argv assertion does not depend on dictionary ordering.
        let sessionIndex = try #require(arguments.firstIndex(of: "TRACKER_SESSION_ID=s1"))
        let taskIndex = try #require(arguments.firstIndex(of: "TRACKER_TASK_ID=t1"))
        #expect(sessionIndex < taskIndex)
    }

    @Test("the agent command goes last, after every tmux flag")
    func commandComesLast() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "")
        }

        _ = try await host.spawn(
            SpawnRequest(
                reference: "asd-x",
                command: ["claude", "--permission-mode", "acceptEdits"],
                workingDirectory: "/dev/api",
                environment: ["A": "1"]
            )
        )

        let arguments = try #require(await runner.invocations.first?.arguments)
        #expect(arguments.suffix(3) == ["claude", "--permission-mode", "acceptEdits"])
    }

    @Test("a failing spawn reports what tmux said")
    func spawnFailureIsReported() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", exitCode: 1, error: "duplicate session: asd-x")
        }

        await #expect(throws: SessionHostError.self) {
            try await host.spawn(
                SpawnRequest(reference: "asd-x", command: ["claude"], workingDirectory: "/dev/api")
            )
        }
    }

    @Test("without tmux installed nothing is executed and the failure is explicit")
    func missingTmux() async throws {
        let (host, runner) = await makeHost(installed: false)

        #expect(await host.isAvailable() == false)
        await #expect(throws: SessionHostError.self) {
            try await host.spawn(
                SpawnRequest(reference: "asd-x", command: ["claude"], workingDirectory: "/dev/api")
            )
        }
        #expect(await runner.invocations.isEmpty)
    }

    // MARK: - Listing

    @Test("list parses the format string it asked for")
    func listParsesOutput() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: """
                asd-proj-1-ab12cd\t1\t1787000000\t4242
                asd-proj-2-ef34gh\t0\t1787000100\t4243

                """)
        }

        let sessions = try await host.list()

        #expect(sessions.count == 2)
        #expect(sessions[0].reference == "asd-proj-1-ab12cd")
        #expect(sessions[0].isAttached)
        #expect(sessions[0].processID == 4242)
        #expect(sessions[0].createdAt == Date(timeIntervalSince1970: 1_787_000_000))
        #expect(sessions[1].isAttached == false)

        let arguments = try #require(await runner.invocations.first?.arguments)
        #expect(arguments.contains("list-sessions"))
        #expect(arguments.contains("-F"))
    }

    // With no sessions running there is no tmux server, and tmux reports that on stderr with a
    // non-zero exit. That is an empty list, not a failure — and treating it as one would make
    // the reconciler declare every session dead on a quiet machine.
    @Test(
        "no server running is an empty list, not an error",
        arguments: [
            "no server running on /private/tmp/tmux-501/asd",
            "error connecting to /private/tmp/tmux-501/asd (No such file or directory)",
        ]
    )
    func noServerIsEmpty(message: String) async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", exitCode: 1, error: message)
        }

        #expect(try await host.list().isEmpty)
    }

    @Test("a genuinely broken tmux is still an error")
    func realFailureStillThrows() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", exitCode: 1, error: "tmux: invalid option -- 'Z'")
        }

        await #expect(throws: SessionHostError.self) {
            try await host.list()
        }
    }

    @Test("empty output is an empty list")
    func emptyOutputIsEmptyList() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", output: "\n")
        }

        #expect(try await host.list().isEmpty)
    }

    @Test("malformed lines are skipped rather than crashing the reconciler")
    func malformedLinesAreSkipped() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", output: """
                garbage-without-tabs
                asd-good\t1\t1787000000\t4242
                \t\t\t

                """)
        }

        let sessions = try await host.list()

        #expect(sessions.map(\.reference) == ["asd-good"])
    }

    @Test("a session can be looked up by reference")
    func sessionByReference() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", output: "asd-x\t0\t1787000000\t42\n")
        }

        #expect(try await host.session(reference: "asd-x")?.processID == 42)
        #expect(try await host.session(reference: "asd-missing") == nil)
    }

    // MARK: - Attaching, killing, capturing

    @Test("the attach command is built, never run")
    func attachCommandIsNotExecuted() async throws {
        let (host, runner) = await makeHost()

        let command = host.attachCommand(reference: "asd-x")

        #expect(command.executablePath == Self.tmuxPath)
        #expect(
            command.arguments == [
                "-L", "asd",
                "set", "-s", "terminal-features[99]",
                "xterm-256color:sync:RGB:hyperlinks:usstyle:strikethrough",
                ";",
                "attach-session", "-t", "asd-x",
            ]
        )
        #expect(await runner.invocations.isEmpty, "attaching belongs to the terminal view")
    }

    // tmux decides what it may send from the client's TERM alone. Undeclared, it repaints without
    // synchronization — the flicker — strips OSC 8 hyperlinks and quantises colour. The features
    // have to be set before the client connects, so they share the invocation with the attach.
    @Test("attaching declares what the terminal view can do, in the same invocation")
    func attachDeclaresTerminalFeatures() async throws {
        let (host, _) = await makeHost()

        let command = host.attachCommand(reference: "asd-x")

        let separator = try #require(command.arguments.firstIndex(of: ";"))
        let declaration = Array(command.arguments[..<separator])
        #expect(declaration.contains("set"), "argv was \(command.arguments)")
        #expect(declaration.last?.hasPrefix("xterm-256color:") == true)
        for feature in ["sync", "RGB", "hyperlinks"] {
            #expect(declaration.last?.contains(feature) == true, "\(feature) was not declared")
        }
        #expect(Array(command.arguments[separator...]) == [";", "attach-session", "-t", "asd-x"])
    }

    // The declaration is keyed to a TERM, so the view has to report that one and not the shell's.
    @Test("the attach command carries the TERM its feature declaration assumes")
    func attachCarriesTerminalType() async throws {
        let (host, _) = await makeHost()

        #expect(host.attachCommand(reference: "asd-x").environment == ["TERM": "xterm-256color"])
    }

    @Test("kill targets exactly one session")
    func killArguments() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "")
        }

        try await host.kill(reference: "asd-x")

        #expect(await runner.invocations.first?.arguments
            == ["-L", "asd", "kill-session", "-t", "asd-x"])
    }

    // Killing something already gone is the normal outcome of a race with the reconciler.
    @Test("killing a session that is already gone is not an error")
    func killingMissingSessionIsFine() async throws {
        let (host, _) = await makeHost { runner in
            await runner.stub("tmux", exitCode: 1, error: "can't find session: asd-x")
        }

        try await host.kill(reference: "asd-x")
    }

    @Test("capture asks for the requested number of lines")
    func captureArguments() async throws {
        let (host, runner) = await makeHost { runner in
            await runner.stub("tmux", output: "hello\n")
        }

        let output = try await host.capture(reference: "asd-x", lines: 50)

        #expect(output == "hello\n")
        #expect(await runner.invocations.first?.arguments
            == ["-L", "asd", "capture-pane", "-p", "-t", "asd-x", "-S", "-50"])
    }
}

@Suite("tmux session names")
struct TmuxSessionNameTests {

    // tmux refuses "." and ":" in session names — they are its own addressing syntax.
    @Test(
        "characters tmux cannot handle are replaced",
        arguments: [
            ("PROJ-1", "PROJ-1"),
            ("feature.branch", "feature-branch"),
            ("host:port", "host-port"),
            ("with space", "with-space"),
            ("tabs\there", "tabs-here"),
        ]
    )
    func sanitizes(input: String, expected: String) {
        #expect(TmuxSessionHost.sessionName(taskKey: input, suffix: "abc123")
            == "asd-\(expected)-abc123")
    }

    @Test("a name is always prefixed, so the app's sessions are recognisable in tmux")
    func alwaysPrefixed() {
        #expect(TmuxSessionHost.sessionName(taskKey: nil, suffix: "abc123").hasPrefix("asd-"))
    }

    @Test("a task with no key still gets a usable name")
    func noKey() {
        #expect(TmuxSessionHost.sessionName(taskKey: nil, suffix: "abc123") == "asd-abc123")
        #expect(TmuxSessionHost.sessionName(taskKey: "   ", suffix: "abc123") == "asd-abc123")
    }

    // Long Jira summaries used as keys would otherwise produce unwieldy names.
    @Test("an over-long key is truncated, keeping the suffix that makes it unique")
    func truncatesLongKeys() {
        let name = TmuxSessionHost.sessionName(
            taskKey: String(repeating: "x", count: 200),
            suffix: "abc123"
        )

        #expect(name.count <= 64)
        #expect(name.hasSuffix("-abc123"))
    }

    @Test("a key of only unusable characters does not collapse into an empty middle")
    func unusableKey() {
        #expect(TmuxSessionHost.sessionName(taskKey: "...", suffix: "abc123") == "asd-abc123")
    }

    @Test("names are unique per session, not per task")
    func uniquePerSession() {
        let first = TmuxSessionHost.sessionName(taskKey: "PROJ-1", suffix: "aaa111")
        let second = TmuxSessionHost.sessionName(taskKey: "PROJ-1", suffix: "bbb222")

        #expect(first != second)
    }
}
