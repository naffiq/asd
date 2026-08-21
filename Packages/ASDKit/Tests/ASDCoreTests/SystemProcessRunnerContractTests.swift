import ASDTestSupport
import Foundation
import Testing
@testable import ASDCore

/// Proves the process plumbing against real binaries. Everything else in the suite asserts on
/// argv we *believe* is correct; these tests are what make that belief load-bearing.
@Suite("SystemProcessRunner against real binaries", .tags(.contract))
struct SystemProcessRunnerContractTests {
    private let runner = SystemProcessRunner()

    @Test("captures stdout and a zero exit code")
    func capturesOutput() async throws {
        let result = try await runner.run(
            ProcessInvocation(executablePath: "/bin/echo", arguments: ["hello", "world"])
        )

        #expect(result.exitCode == 0)
        #expect(result.isSuccess)
        #expect(result.trimmedOutput == "hello world")
    }

    @Test("captures stderr and a non-zero exit code without throwing")
    func capturesFailure() async throws {
        let result = try await runner.run(
            ProcessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "echo oops >&2; exit 3"]
            )
        )

        #expect(result.exitCode == 3)
        #expect(!result.isSuccess)
        #expect(result.standardError.contains("oops"))
    }

    // A pipe buffer is about 64 KB. Waiting for the process to exit before draining the pipes
    // deadlocks the moment a command writes more than that — `git status` on a large repo, or
    // `tmux list-sessions` with many sessions, would hang the app forever.
    @Test("does not deadlock on output larger than a pipe buffer")
    func handlesLargeOutput() async throws {
        let result = try await runner.run(
            ProcessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "for i in $(seq 1 40000); do echo 'a line of output'; done"]
            )
        )

        #expect(result.isSuccess)
        #expect(result.standardOutput.utf8.count > 600_000)
    }

    @Test("does not deadlock when a command floods stdout and stderr at once")
    func handlesBothStreamsAtOnce() async throws {
        let result = try await runner.run(
            ProcessInvocation(
                executablePath: "/bin/sh",
                arguments: [
                    "-c",
                    "for i in $(seq 1 20000); do echo out; echo err >&2; done",
                ]
            )
        )

        #expect(result.isSuccess)
        #expect(result.standardOutput.utf8.count > 60_000)
        #expect(result.standardError.utf8.count > 60_000)
    }

    @Test("runs in the requested working directory")
    func respectsWorkingDirectory() async throws {
        let result = try await runner.run(
            ProcessInvocation(
                executablePath: "/bin/pwd",
                workingDirectory: "/usr"
            )
        )

        #expect(result.trimmedOutput == "/usr")
    }

    @Test("passes extra environment variables through to the child")
    func passesEnvironment() async throws {
        let result = try await runner.run(
            ProcessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "echo $TRACKER_SESSION_ID"],
                environment: ["TRACKER_SESSION_ID": "abc-123"]
            )
        )

        #expect(result.trimmedOutput == "abc-123")
    }

    @Test("a hung command is killed rather than blocking forever")
    func timesOut() async {
        let runner = SystemProcessRunner(timeout: .milliseconds(200))

        await #expect(throws: ProcessRunnerError.self) {
            try await runner.run(
                ProcessInvocation(executablePath: "/bin/sleep", arguments: ["30"])
            )
        }
    }

    @Test("a nonexistent executable reports a launch failure rather than crashing")
    func reportsLaunchFailure() async {
        await #expect(throws: ProcessRunnerError.self) {
            try await runner.run(
                ProcessInvocation(executablePath: "/definitely/not/here")
            )
        }
    }

    @Test("the locator resolves binaries that really exist on this machine")
    func locatesRealBinaries() {
        let locator = ExecutableLocator()

        #expect(locator.locate("sh") == "/bin/sh")
        #expect(locator.locate("nonexistent-tool-xyz") == nil)
        // /bin exists but is a directory, so it must not resolve as an executable.
        #expect(locator.locate("/bin") == nil)
    }
}
