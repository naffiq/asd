import ASDCore
import Foundation

/// Which of the flags the app relies on this installation actually accepts.
///
/// Spec §13.9 and §13.11: CLI flags change between versions, so the app asks rather than assumes,
/// and degrades instead of failing when something is missing.
public struct ClaudeCodeCapabilities: Codable, Sendable, Equatable {
    public var version: SemanticVersion?
    /// Lets the app choose the agent's session id, which is what makes hooks match without a
    /// lookup. An optimisation, never a requirement.
    public var supportsSessionID: Bool
    /// Undocumented in `--help`; only a direct probe can tell.
    public var supportsAppendSystemPromptFile: Bool
    public var supportsResume: Bool
    public var supportsPermissionMode: Bool
    public var supportsAddDirectory: Bool

    public init(
        version: SemanticVersion? = nil,
        supportsSessionID: Bool = true,
        supportsAppendSystemPromptFile: Bool = true,
        supportsResume: Bool = true,
        supportsPermissionMode: Bool = true,
        supportsAddDirectory: Bool = true
    ) {
        self.version = version
        self.supportsSessionID = supportsSessionID
        self.supportsAppendSystemPromptFile = supportsAppendSystemPromptFile
        self.supportsResume = supportsResume
        self.supportsPermissionMode = supportsPermissionMode
        self.supportsAddDirectory = supportsAddDirectory
    }

    /// What a current CLI supports. Used until a probe has run, and in tests.
    public static let current = ClaudeCodeCapabilities()

    /// Whether a cached result still describes the installed CLI.
    public func matches(version other: SemanticVersion?) -> Bool {
        version == other
    }

    /// Asks the installed CLI what it accepts.
    ///
    /// Two process launches, so callers cache the result against the CLI version rather than
    /// probing on every launch.
    public static func probe(
        executablePath: String,
        runner: any ProcessRunning
    ) async -> ClaudeCodeCapabilities {
        var capabilities = ClaudeCodeCapabilities()

        if let version = try? await runner.run(
            ProcessInvocation(
                executablePath: executablePath,
                arguments: ClaudeCodeCLI.versionArguments
            )
        ) {
            capabilities.version = ClaudeCodeCLI.parseVersion(version)
        }

        if let help = try? await runner.run(
            ProcessInvocation(executablePath: executablePath, arguments: ["--help"])
        ) {
            let text = help.standardOutput + help.standardError
            capabilities.supportsSessionID = text.contains(ClaudeCodeCLI.sessionIDFlag)
            capabilities.supportsResume = text.contains(ClaudeCodeCLI.resumeFlag)
            capabilities.supportsPermissionMode = text.contains(ClaudeCodeCLI.permissionModeFlag)
            capabilities.supportsAddDirectory = text.contains(ClaudeCodeCLI.addDirectoryFlag)
        }

        capabilities.supportsAppendSystemPromptFile = await probeContextFileFlag(
            executablePath: executablePath,
            runner: runner
        )

        return capabilities
    }

    /// `--append-system-prompt-file` is accepted but missing from the options list in `--help`,
    /// so reading the help text reports it absent while it works fine.
    ///
    /// Instead it is pointed at a file that does not exist: a complaint about the *file* proves
    /// the flag itself parsed, while an unknown-option complaint proves it did not. Nothing
    /// reaches the API — the CLI gives up before that.
    private static func probeContextFileFlag(
        executablePath: String,
        runner: any ProcessRunning
    ) async -> Bool {
        let probePath = "/nonexistent-asd-probe-\(UUID().uuidString).md"
        guard let result = try? await runner.run(
            ProcessInvocation(
                executablePath: executablePath,
                arguments: [
                    ClaudeCodeCLI.appendSystemPromptFileFlag, probePath,
                    "--print", "probe",
                ]
            )
        ) else { return false }

        let output = (result.standardOutput + result.standardError).lowercased()
        if output.contains("unknown option") { return false }
        return output.contains("not found")
    }
}
