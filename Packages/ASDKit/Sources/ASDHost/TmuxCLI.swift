import ASDCore
import Foundation

/// Every fact about the `tmux` command line lives here, mirroring `ClaudeCodeCLI`.
///
/// The full `SessionHost` implementation arrives in M2; M0 needs only enough to tell the user
/// whether tmux is present, because the app cannot host background sessions without it.
public enum TmuxCLI {
    public static let executableName = "tmux"

    /// Prints `"tmux 3.5a"`.
    public static let versionArguments = ["-V"]

    /// Sessions live on a private server socket so the app never touches — or is disturbed by —
    /// the user's own tmux sessions.
    public static let socketName = "asd"

    /// 3.2 is where `new-session -e` arrived. The app passes `TRACKER_SESSION_ID` that way, and
    /// without it hooks from a session started before `--session-id` was honoured cannot be
    /// matched back to their session (spec §5).
    public static let minimumVersion = SemanticVersion(3, 2)
}

public enum TmuxChecks {
    /// tmux is what makes a session survive closing its tab, so its absence blocks the app.
    /// Homebrew is present on virtually every macOS dev machine, so the remedy is one click.
    public static func installed(
        locator: ExecutableLocator,
        runner: any ProcessRunning
    ) -> ToolCheck {
        ToolCheck(
            id: "tmux.version",
            title: "tmux",
            executableName: TmuxCLI.executableName,
            versionArguments: TmuxCLI.versionArguments,
            minimumVersion: TmuxCLI.minimumVersion,
            isRequired: true,
            missingRemedy: brewInstallRemedy(locator: locator),
            locator: locator,
            runner: runner
        )
    }

    /// `brew install tmux` if Homebrew is available, otherwise instructions.
    static func brewInstallRemedy(locator: ExecutableLocator) -> Remedy {
        guard let brew = locator.locate("brew") else {
            return Remedy(
                title: "How to install tmux",
                action: .instructions(
                    "Install Homebrew from https://brew.sh, then run `brew install tmux`."
                )
            )
        }
        return Remedy(
            title: "Install tmux",
            action: .run(
                ProcessInvocation(executablePath: brew, arguments: ["install", "tmux"])
            )
        )
    }
}
