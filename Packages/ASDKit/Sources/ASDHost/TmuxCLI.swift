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

    /// What the terminal view must report as `TERM`, and what the feature declaration below is
    /// keyed to. The view sets it explicitly instead of inheriting: started from a shell the app
    /// would otherwise pass on that shell's `TERM` — `tmux-256color` when the developer is
    /// already inside tmux — and describe a terminal that is not the one on screen.
    public static let clientTerminalType = "xterm-256color"

    /// tmux works out which escape sequences it is allowed to send from the client's `TERM`
    /// alone, and `xterm-256color`'s terminfo entry predates every one of these.
    ///
    /// Left undeclared, tmux repaints without synchronization, so the view paints each partial
    /// write on its way in — that is the flicker an agent redrawing its prompt dozens of times a
    /// second produces. It also drops the OSC 8 hyperlinks the agent emits, so a link the agent
    /// printed never reaches the screen as one, and quantises 24-bit colour down to 256.
    ///
    /// Everything listed here is implemented by the terminal view. Declaring a feature it does
    /// not have would corrupt the screen rather than improve it, so this list only grows
    /// alongside the view.
    public static let clientTerminalFeatures = [
        "sync",
        "RGB",
        "hyperlinks",
        "usstyle",
        "strikethrough",
    ]

    /// A fixed index is what makes re-attaching idempotent: `set -a` would append another copy of
    /// the entry on every attach. 99 stays clear of tmux's own defaults, which occupy the first
    /// few slots and carry the settings for `xterm*` that this entry adds to rather than
    /// replaces.
    static let clientTerminalFeatureIndex = 99

    /// `set -s terminal-features[99] xterm-256color:sync:…`, meant to run in the same tmux
    /// invocation as the attach — the client's features have to be known before it connects.
    public static var declareClientFeaturesArguments: [String] {
        [
            "set", "-s",
            "terminal-features[\(clientTerminalFeatureIndex)]",
            ([clientTerminalType] + clientTerminalFeatures).joined(separator: ":"),
        ]
    }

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
