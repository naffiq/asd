import ASDCore
import Foundation

/// Every fact about the `claude` command line lives here.
///
/// Spec §13.10: CLI flags change between versions. When they do, this file is the only place that
/// should need editing — nothing in Core, the UI, or the schema may hard-code a Claude Code flag.
public enum ClaudeCodeCLI {
    public static let executableName = "claude"

    /// Prints `"2.1.238 (Claude Code)"`.
    public static let versionArguments = ["--version"]

    /// Prints a JSON object with a `loggedIn` boolean. Present since 2.x.
    public static let authStatusArguments = ["auth", "status"]

    // Every flag the app passes. Spec §13.10: when the CLI changes, this list is the only place
    // that needs editing.

    /// Makes the agent adopt an id we chose, so hooks match without a lookup.
    public static let sessionIDFlag = "--session-id"
    /// Undocumented in `--help`, but accepted. See `ClaudeCodeCapabilities.probe`.
    public static let appendSystemPromptFileFlag = "--append-system-prompt-file"
    /// The documented fallback when the file variant is unavailable.
    public static let appendSystemPromptFlag = "--append-system-prompt"
    public static let resumeFlag = "--resume"
    public static let permissionModeFlag = "--permission-mode"
    public static let allowedToolsFlag = "--allowedTools"
    public static let addDirectoryFlag = "--add-dir"

    /// Carries the app's own identifiers into the agent's environment, so a hook can be matched
    /// back to its session even when the CLI would not take our session id (spec §5).
    public static let sessionIDVariable = "TRACKER_SESSION_ID"
    public static let taskIDVariable = "TRACKER_TASK_ID"

    /// Below this the flags the app relies on (`--session-id` for interactive sessions,
    /// `--append-system-prompt-file`, HTTP hooks) are not all present.
    public static let minimumVersion = SemanticVersion(2, 0, 0)

    public static let releaseNotesURL = URL(string: "https://code.claude.com/docs/en/release-notes")!

    /// Where the CLI keeps a session's conversation.
    ///
    /// `~/.claude/projects/<slugged cwd>/<session-id>.jsonl`, where the slug replaces every
    /// character that is not a letter or digit with a dash, without collapsing runs — so
    /// `/Users/me/dev/a.b` becomes `-Users-me-dev-a-b`.
    ///
    /// A convention rather than a documented interface, so nothing may *depend* on it: it is used
    /// to answer "is this worth trying?" and the answer is always allowed to be "try anyway".
    public static func transcriptPath(
        sessionID: String,
        workingDirectory: String,
        home: String = NSHomeDirectory()
    ) -> String {
        "\(home)/.claude/projects/\(projectSlug(for: workingDirectory))/\(sessionID).jsonl"
    }

    static func projectSlug(for path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// `claude --version` prints the version first, then the product name in parentheses.
    public static func parseVersion(_ result: ProcessResult) -> SemanticVersion? {
        SemanticVersion(parsing: result.trimmedOutput)
    }
}

/// Whether the CLI is installed and new enough.
public enum ClaudeCodeChecks {
    public static func version(
        locator: ExecutableLocator,
        runner: any ProcessRunning
    ) -> ToolCheck {
        ToolCheck(
            id: "claude.version",
            title: "Claude Code CLI",
            executableName: ClaudeCodeCLI.executableName,
            versionArguments: ClaudeCodeCLI.versionArguments,
            minimumVersion: ClaudeCodeCLI.minimumVersion,
            isRequired: true,
            missingRemedy: Remedy(
                title: "Installation guide",
                action: .openURL(URL(string: "https://code.claude.com/docs/en/overview")!)
            ),
            locator: locator,
            runner: runner,
            parseVersion: ClaudeCodeCLI.parseVersion
        )
    }

    public static func authentication(
        locator: ExecutableLocator,
        runner: any ProcessRunning
    ) -> ClaudeAuthCheck {
        ClaudeAuthCheck(locator: locator, runner: runner)
    }
}

/// Whether the CLI is signed in.
///
/// A perfectly installed `claude` that is logged out fails at the first prompt, inside a terminal
/// tab, several clicks away from onboarding. Catching it here is much cheaper.
public struct ClaudeAuthCheck: EnvironmentCheck {
    public let id = "claude.auth"
    public let title = "Claude Code sign-in"

    private let locator: ExecutableLocator
    private let runner: any ProcessRunning

    public init(locator: ExecutableLocator, runner: any ProcessRunning) {
        self.locator = locator
        self.runner = runner
    }

    public func run() async -> CheckResult {
        guard let path = locator.locate(ClaudeCodeCLI.executableName) else {
            return CheckResult(
                status: .failed,
                summary: "cannot check",
                detail: "The `claude` binary was not found."
            )
        }

        let result: ProcessResult
        do {
            result = try await runner.run(
                ProcessInvocation(
                    executablePath: path,
                    arguments: ClaudeCodeCLI.authStatusArguments
                )
            )
        } catch {
            return CheckResult(status: .failed, summary: "cannot check", detail: "\(error)")
        }

        guard
            let data = result.standardOutput.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            // Older CLIs may not support `auth status` at all. Not being able to ask is not the
            // same as being signed out, so this warns rather than blocks.
            return CheckResult(
                status: .warning,
                summary: "unknown",
                detail: "`claude auth status` did not return JSON. "
                    + "Sign-in state could not be determined."
            )
        }

        guard json["loggedIn"] as? Bool == true else {
            return CheckResult(
                status: .failed,
                summary: "signed out",
                detail: "Claude Code is installed but not signed in.",
                remedy: Remedy(
                    title: "How to sign in",
                    action: .instructions("Run `claude auth login` and follow the browser prompt.")
                )
            )
        }

        let account = (json["email"] as? String) ?? "signed in"
        let plan = json["subscriptionType"] as? String
        return CheckResult(
            status: .ok,
            summary: plan.map { "\(account) (\($0))" } ?? account,
            detail: json["authMethod"] as? String
        )
    }
}
