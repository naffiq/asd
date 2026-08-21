import ASDCore
import Foundation

/// The one `AgentAdapter` implementation in v1.
///
/// Builds argv and nothing else: it never spawns anything, so what it produces can be asserted on
/// exactly. Running it is the `SessionHost`'s job (spec §2.1).
public struct ClaudeCodeAdapter: AgentAdapter {
    public let kind = "claude_code"

    private let locator: ExecutableLocator
    private let runner: any ProcessRunning
    private let capabilities: ClaudeCodeCapabilities
    private let fileSystem: any FileSystemReading

    public init(
        locator: ExecutableLocator = ExecutableLocator(),
        runner: any ProcessRunning = SystemProcessRunner(),
        capabilities: ClaudeCodeCapabilities = .current,
        fileSystem: any FileSystemReading = SystemFileSystem()
    ) {
        self.locator = locator
        self.runner = runner
        self.capabilities = capabilities
        self.fileSystem = fileSystem
    }

    public func isAvailable() async -> Bool {
        locator.locate(ClaudeCodeCLI.executableName) != nil
    }

    /// Asks the installed CLI what it accepts. Callers cache the answer against its version.
    public func probeCapabilities() async throws -> ClaudeCodeCapabilities {
        try await ClaudeCodeCapabilities.probe(executablePath: executablePath(), runner: runner)
    }

    public func withCapabilities(_ capabilities: ClaudeCodeCapabilities) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(
            locator: locator,
            runner: runner,
            capabilities: capabilities,
            fileSystem: fileSystem
        )
    }

    // MARK: - Launching

    public func launchCommand(_ request: AgentLaunchRequest) async throws -> AgentCommand {
        let path = try executablePath()
        var arguments: [String] = []

        // Spec §13.9: a deterministic id is an optimisation. Without it the session id arrives
        // with the first hook and is matched by TRACKER_SESSION_ID instead.
        if capabilities.supportsSessionID {
            arguments += [ClaudeCodeCLI.sessionIDFlag, request.sessionID]
        }

        arguments += contextArguments(for: request.contextFilePath)

        if let mode = request.permissionMode, capabilities.supportsPermissionMode {
            arguments += [ClaudeCodeCLI.permissionModeFlag, mode.rawValue]
        }

        if !request.allowedTools.isEmpty {
            arguments += [ClaudeCodeCLI.allowedToolsFlag] + request.allowedTools
        }

        if !request.additionalDirectories.isEmpty, capabilities.supportsAddDirectory {
            arguments += [ClaudeCodeCLI.addDirectoryFlag] + request.additionalDirectories
        }

        // The prompt is positional and must come last: `claude [options] [prompt]`. With it the
        // session still opens interactively, but the agent begins on that message straight away
        // instead of waiting.
        if let prompt = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prompt.isEmpty {
            arguments.append(prompt)
        }

        return AgentCommand(
            executablePath: path,
            arguments: arguments,
            environment: environment(sessionID: request.sessionID, taskID: request.taskID)
        )
    }

    /// Context goes in by file when the CLI takes one, and inline otherwise — dropping it would
    /// start an agent that knows nothing about the task it was launched for.
    private func contextArguments(for contextFilePath: String?) -> [String] {
        guard let contextFilePath else { return [] }

        if capabilities.supportsAppendSystemPromptFile {
            return [ClaudeCodeCLI.appendSystemPromptFileFlag, contextFilePath]
        }

        guard
            let data = fileSystem.contents(atPath: contextFilePath),
            let text = String(data: data, encoding: .utf8),
            !text.isEmpty
        else { return [] }

        return [ClaudeCodeCLI.appendSystemPromptFlag, text]
    }

    public func hasStoredConversation(sessionID: String, workingDirectory: String) async -> Bool {
        fileSystem.fileExists(
            atPath: ClaudeCodeCLI.transcriptPath(
                sessionID: sessionID,
                workingDirectory: workingDirectory
            )
        )
    }

    // MARK: - Resuming

    public func resumeCommand(_ request: AgentResumeRequest) async throws -> AgentCommand {
        let path = try executablePath()

        // Silently starting a fresh session instead would lose the conversation the user asked
        // to come back to, so this fails loudly.
        guard capabilities.supportsResume else {
            throw AgentAdapterError.notInstalled(
                "This version of Claude Code cannot resume a session by id."
            )
        }

        var arguments = [ClaudeCodeCLI.resumeFlag, request.sessionID]
        if let mode = request.permissionMode, capabilities.supportsPermissionMode {
            arguments += [ClaudeCodeCLI.permissionModeFlag, mode.rawValue]
        }

        return AgentCommand(
            executablePath: path,
            arguments: arguments,
            environment: environment(sessionID: request.sessionID, taskID: request.taskID)
        )
    }

    // MARK: - Internals

    private func executablePath() throws -> String {
        guard let path = locator.locate(ClaudeCodeCLI.executableName) else {
            throw AgentAdapterError.notInstalled(
                "The `claude` binary was not found. Onboarding can point you at the installer."
            )
        }
        return path
    }

    private func environment(sessionID: String, taskID: String?) -> [String: String] {
        var environment = [ClaudeCodeCLI.sessionIDVariable: sessionID]
        if let taskID {
            environment[ClaudeCodeCLI.taskIDVariable] = taskID
        }
        return environment
    }
}
