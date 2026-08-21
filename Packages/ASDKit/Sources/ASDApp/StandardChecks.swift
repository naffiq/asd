import ASDAgent
import ASDCore
import ASDHost
import Foundation

/// The onboarding checklist, in the order it is shown.
///
/// Spec §10: "each item with a Fix button". The order goes from what the app cannot live without
/// to what merely makes life easier, so the first red row is also the most important one.
public enum StandardChecks {
    public static func all(
        locator: ExecutableLocator,
        runner: any ProcessRunning,
        claudeSettingsPath: String = defaultClaudeSettingsPath(),
        fileSystem: any FileSystemReading = SystemFileSystem()
    ) -> [any EnvironmentCheck] {
        [
            ClaudeCodeChecks.version(locator: locator, runner: runner),
            ClaudeCodeChecks.authentication(locator: locator, runner: runner),
            TmuxChecks.installed(locator: locator, runner: runner),
            git(locator: locator, runner: runner),
            claudeSettings(path: claudeSettingsPath, fileSystem: fileSystem),
            homebrew(locator: locator, runner: runner),
        ]
    }

    public static func doctor(
        locator: ExecutableLocator = ExecutableLocator(),
        runner: any ProcessRunning = SystemProcessRunner()
    ) -> EnvironmentDoctor {
        EnvironmentDoctor(checks: all(locator: locator, runner: runner))
    }

    public static func defaultClaudeSettingsPath(home: String = NSHomeDirectory()) -> String {
        "\(home)/.claude/settings.json"
    }

    /// Worktrees are how each session gets its own branch, so git is not optional.
    /// 2.5 is where `git worktree` stopped being a contrib script.
    static func git(locator: ExecutableLocator, runner: any ProcessRunning) -> ToolCheck {
        ToolCheck(
            id: "git.version",
            title: "git",
            executableName: "git",
            versionArguments: ["--version"],
            minimumVersion: SemanticVersion(2, 5),
            isRequired: true,
            missingRemedy: Remedy(
                title: "How to install git",
                action: .instructions("Install the Xcode Command Line Tools: `xcode-select --install`.")
            ),
            locator: locator,
            runner: runner
        )
    }

    /// Only ever used to offer one-click installs of the other tools, so its absence is a warning.
    static func homebrew(locator: ExecutableLocator, runner: any ProcessRunning) -> ToolCheck {
        ToolCheck(
            id: "brew.version",
            title: "Homebrew",
            executableName: "brew",
            versionArguments: ["--version"],
            isRequired: false,
            missingRemedy: Remedy(
                title: "Get Homebrew",
                action: .openURL(URL(string: "https://brew.sh")!)
            ),
            locator: locator,
            runner: runner
        )
    }

    /// The file the app merges its hook entries into. Checked here so a broken or read-only
    /// settings file surfaces during onboarding rather than when starting an agent.
    static func claudeSettings(
        path: String,
        fileSystem: any FileSystemReading
    ) -> JSONFileCheck {
        JSONFileCheck(
            id: "claude.settings",
            title: "Claude Code settings file",
            path: path,
            fileSystem: fileSystem
        )
    }
}
