import ASDCore
import ASDTestSupport
import Foundation
import Testing
@testable import ASDApp

/// Runs the real checklist against the real machine.
///
/// The hermetic tests prove the checklist reacts correctly to a described machine; this one proves
/// the description matches reality — that `claude --version` really does print what the parser
/// expects, and that the binaries really are where the locator looks.
@Suite("Standard checks against this machine", .tags(.contract))
struct StandardChecksContractTests {

    @Test("every check produces a result, and the outcome is printed for inspection")
    func realMachineReport() async throws {
        let report = await StandardChecks.doctor().report()

        #expect(report.entries.count == 6)

        var lines = ["", "Environment on this machine:"]
        for entry in report.entries {
            let mark = switch entry.result.status {
            case .ok: "ok  "
            case .warning: "warn"
            case .failed: "FAIL"
            }
            lines.append("  [\(mark)] \(entry.title): \(entry.result.summary)")
            if let remedy = entry.result.remedy {
                lines.append("           fix → \(remedy.title)")
            }
        }
        lines.append(report.isReady ? "  → ready" : "  → blocked on \(report.blocking.map(\.id))")
        print(lines.joined(separator: "\n"))
    }

    // The whole reason ExecutableLocator exists rather than shelling out to `which`.
    @Test("the CLI tools resolve to real absolute paths")
    func toolsResolve() throws {
        let locator = ExecutableLocator()

        let claude = try #require(locator.locate("claude"), "claude should be installed")
        #expect(claude.hasPrefix("/"))
        #expect(FileManager.default.isExecutableFile(atPath: claude))

        #expect(locator.locate("git") != nil)
    }

    @Test("`claude --version` still prints something the version parser understands")
    func claudeVersionStillParses() async throws {
        let locator = ExecutableLocator()
        let path = try #require(locator.locate("claude"))

        let result = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: path, arguments: ["--version"])
        )

        #expect(result.isSuccess)
        let version = try #require(
            SemanticVersion(parsing: result.trimmedOutput),
            "unparseable version banner: \(result.trimmedOutput)"
        )
        #expect(version >= SemanticVersion(2, 0, 0))
    }

    // Every flag the app relies on. If a future CLI drops one, this fails here rather than in a
    // terminal tab that silently refuses to start.
    @Test(
        "the documented flags the app depends on are still supported",
        arguments: ["--session-id", "--resume", "--permission-mode", "--add-dir"]
    )
    func documentedFlagsExist(flag: String) async throws {
        let locator = ExecutableLocator()
        let path = try #require(locator.locate("claude"))

        let help = try await SystemProcessRunner().run(
            ProcessInvocation(executablePath: path, arguments: ["--help"])
        )

        #expect(help.standardOutput.contains(flag), "`claude --help` no longer mentions \(flag)")
    }

    // `--append-system-prompt-file` is accepted but absent from the options list in `--help`
    // (it is only mentioned in passing, inside the `--bare` description). Asserting on `--help`
    // would therefore report it missing while it works fine, so it is probed directly: pointing
    // it at a file that does not exist makes the CLI reject the *file*, which proves it parsed
    // the flag. An unknown flag would be rejected as an unknown option instead.
    @Test("the undocumented context-file flag is still accepted")
    func contextFileFlagIsAccepted() async throws {
        let locator = ExecutableLocator()
        let path = try #require(locator.locate("claude"))

        let result = try await SystemProcessRunner().run(
            ProcessInvocation(
                executablePath: path,
                arguments: [
                    "--append-system-prompt-file",
                    "/nonexistent-\(UUID().uuidString).md",
                    "--print", "probe",
                ]
            )
        )

        let combined = result.standardOutput + result.standardError
        #expect(
            !combined.lowercased().contains("unknown option"),
            "the CLI no longer recognises --append-system-prompt-file: \(combined.prefix(200))"
        )
        #expect(
            combined.lowercased().contains("not found"),
            "expected a missing-file complaint, got: \(combined.prefix(200))"
        )
    }
}
