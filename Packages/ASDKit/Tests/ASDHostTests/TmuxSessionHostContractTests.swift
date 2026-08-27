import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDHost

/// Runs against the real tmux binary.
///
/// The hermetic tests assert on the argv and on output we *believe* tmux produces; these prove it
/// actually does — that the format string resolves, that "no server running" really is what an
/// empty machine reports, and that `-e` is accepted.
@Suite("TmuxSessionHost against real tmux", .tags(.contract), .serialized)
struct TmuxSessionHostContractTests {

    /// A host on a throwaway socket, so these tests never touch the app's own sessions or the
    /// user's. The socket name is per-test, so a failure cannot leak into the next one.
    private struct Sandbox {
        let host: TmuxSessionHost
        let socket: String

        init() {
            socket = "asd-test-\(UUID().uuidString.prefix(8))"
            host = TmuxSessionHost(socketName: socket)
        }

        func tearDown() async {
            guard let tmux = ExecutableLocator().locate("tmux") else { return }
            _ = try? await SystemProcessRunner().run(
                ProcessInvocation(
                    executablePath: tmux,
                    arguments: ["-L", socket, "kill-server"]
                )
            )
        }
    }

    @Test("tmux is available and reports a usable version")
    func tmuxIsAvailable() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }

        #expect(await sandbox.host.isAvailable())

        let tmux = try #require(ExecutableLocator().locate("tmux"))
        let result = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: tmux, arguments: TmuxCLI.versionArguments)
        )
        let version = try #require(SemanticVersion(parsing: result.trimmedOutput))
        #expect(
            version >= TmuxCLI.minimumVersion,
            "installed tmux \(version) is below the minimum the app assumes"
        )
    }

    // The exact case the hermetic tests stub: an empty machine has no tmux server at all, and
    // tmux says so with a non-zero exit.
    @Test("listing with no server running really does come back empty, not as an error")
    func emptyListOnQuietMachine() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }

        #expect(try await sandbox.host.list().isEmpty)
    }

    @Test("a spawned session appears, then disappears when killed")
    func spawnListKill() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let reference = TmuxSessionHost.sessionName(taskKey: "PROJ-1", suffix: "abc123")

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "sleep 60"],
                workingDirectory: "/tmp"
            )
        )

        let listed = try await sandbox.host.list()
        #expect(listed.map(\.reference) == [reference])

        try await sandbox.host.kill(reference: reference)
        #expect(try await sandbox.host.list().isEmpty)
    }

    // Every field the reconciler will depend on in M4 must actually resolve. A format string
    // with a typo silently yields an empty column rather than an error.
    @Test("every field in the list format resolves to a real value")
    func formatFieldsResolve() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let reference = "asd-format-check"

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "sleep 60"],
                workingDirectory: "/tmp"
            )
        )

        let session = try #require(try await sandbox.host.session(reference: reference))
        #expect(session.reference == reference)
        #expect(session.isAttached == false, "a detached session is not attached")
        #expect(session.processID != nil, "#{pane_pid} must resolve — the reconciler needs it")
        #expect((session.processID ?? 0) > 0)
        let created = try #require(session.createdAt)
        #expect(abs(created.timeIntervalSinceNow) < 60)
    }

    // tmux gained `new-session -e` in 3.2. If it were unsupported, the session would either fail
    // to start or start without the variables the hook fallback depends on (spec §5).
    @Test("environment variables passed with -e really reach the session")
    func environmentReachesSession() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let reference = "asd-env-check"

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "printf '%s' \"$TRACKER_SESSION_ID\"; sleep 60"],
                workingDirectory: "/tmp",
                environment: ["TRACKER_SESSION_ID": "contract-session-id"]
            )
        )

        // The pane needs a moment to run the command and print.
        var captured = ""
        for _ in 0..<40 {
            captured = try await sandbox.host.capture(reference: reference, lines: 20)
            if captured.contains("contract-session-id") { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(captured.contains("contract-session-id"), "captured: \(captured)")
    }

    @Test("the working directory is where the session actually starts")
    func workingDirectoryIsHonoured() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let reference = "asd-cwd-check"

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "pwd; sleep 60"],
                workingDirectory: "/usr"
            )
        )

        var captured = ""
        for _ in 0..<40 {
            captured = try await sandbox.host.capture(reference: reference, lines: 20)
            if captured.contains("/usr") { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(captured.contains("/usr"), "captured: \(captured)")
    }

    @Test("killing a session that is already gone stays silent")
    func killingMissingSessionIsFine() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }

        try await sandbox.host.kill(reference: "asd-never-existed")
    }

    // A session ending on its own is the ordinary case once an agent exits.
    @Test("a session that ends by itself drops out of the list")
    func selfTerminatingSessionDisappears() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let reference = "asd-short-lived"

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "exit 0"],
                workingDirectory: "/tmp"
            )
        )

        var remaining = try await sandbox.host.list()
        for _ in 0..<40 where !remaining.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
            remaining = try await sandbox.host.list()
        }

        #expect(remaining.isEmpty)
    }

    @Test("a sanitized name is accepted by tmux verbatim")
    func sanitizedNamesAreAccepted() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        // A key with the two characters tmux uses for its own addressing.
        let reference = TmuxSessionHost.sessionName(taskKey: "feature.x:y", suffix: "abc123")

        try await sandbox.host.spawn(
            SpawnRequest(
                reference: reference,
                command: ["/bin/sh", "-c", "sleep 60"],
                workingDirectory: "/tmp"
            )
        )

        #expect(try await sandbox.host.session(reference: reference) != nil)
    }

    // The attach argv claims tmux accepts this declaration: that every feature name is one it
    // knows — it rejects an unknown one outright — and that writing a high index adds to its own
    // defaults instead of replacing them, which is what keeps clipboard, focus and title working.
    @Test("tmux accepts the client feature declaration and keeps its own defaults")
    func featureDeclarationIsAccepted() async throws {
        let sandbox = Sandbox()
        defer { Task { await sandbox.tearDown() } }
        let tmux = try #require(ExecutableLocator().locate("tmux"))
        let runner = SystemProcessRunner()

        // The declaration needs a server to talk to, which is what the attach normally has.
        try await sandbox.host.spawn(
            SpawnRequest(
                reference: "asd-features",
                command: ["/bin/sh", "-c", "sleep 60"],
                workingDirectory: "/tmp"
            )
        )

        let declared = try await runner.run(
            ProcessInvocation(
                executablePath: tmux,
                arguments: ["-L", sandbox.socket] + TmuxCLI.declareClientFeaturesArguments
            )
        )
        #expect(declared.isSuccess, "tmux refused the declaration: \(declared.standardError)")

        let shown = try await runner.run(
            ProcessInvocation(
                executablePath: tmux,
                arguments: ["-L", sandbox.socket, "show", "-s", "terminal-features"]
            )
        )
        for feature in TmuxCLI.clientTerminalFeatures {
            #expect(
                shown.standardOutput.contains(feature),
                "\(feature) is missing from \(shown.standardOutput)"
            )
        }
        #expect(
            shown.standardOutput.contains("xterm*:"),
            "the declaration replaced tmux's own defaults: \(shown.standardOutput)"
        )
    }
}
